/* SPDX-License-Identifier: MPL-2.0 */
// P10 Stage 3c: UHID transport (official Linux 6.12 UAPI).
//
// Sync model: write() is a control RPC (op:uhid_write) that returns the real
// error (EINVAL/EALREADY).  Async events (START/STOP) are pushed onto a
// per-session bounded queue drained by a dedicated delivery worker thread.
// The broker's global lock is never held across a blocking peer write.
//
// Overflow policy: the queue never silently drops events (that would corrupt
// request/response or lifecycle sequences such as future GET_REPORT/SET_REPORT).
// When the bound is exceeded the session is failed (queue closed); subsequent
// writes return ENOSPC and the worker drains then exits.  Only that session is
// affected.  Session teardown (close/reclaim) shuts the peer socket down so a
// worker blocked in write() is released, then joins the worker (RAII token).
#![allow(dead_code)]
use std::collections::{HashMap, VecDeque};
use std::os::unix::io::{AsRawFd, OwnedFd, RawFd};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};

pub const UHID_DESTROY: u32 = 1;
pub const UHID_START: u32 = 2;
pub const UHID_STOP: u32 = 3;
pub const UHID_OPEN: u32 = 4;
pub const UHID_CLOSE: u32 = 5;
pub const UHID_OUTPUT: u32 = 6;
pub const UHID_GET_REPORT: u32 = 9;
pub const UHID_GET_REPORT_REPLY: u32 = 10;
pub const UHID_CREATE2: u32 = 11;
pub const UHID_INPUT2: u32 = 12;
pub const UHID_SET_REPORT: u32 = 13;
pub const UHID_SET_REPORT_REPLY: u32 = 14;

pub const HID_MAX_DESCRIPTOR_SIZE: usize = 4096;
// struct uhid_create2_req { name[128]; phys[64]; uniq[64]; rd_size(u16);
//   bus(u16); vendor(u32); product(u32); version(u32); country(u32);
//   rd_data[]; } -> rd_data at offset 276 on every supported ABI.
pub const CREATE2_RD_DATA_OFFSET: usize = 276;
// START/STOP event is 4 (type) + 8 (dev_flags) = 12 bytes.
pub const START_EVENT_SIZE: usize = 12;
// struct uhid_input2_req { __u16 size; __u8 data[]; } -> size at offset 0.
pub const INPUT_REQ_SIZE_OFFSET: usize = 0;
// struct uhid_output_req { __u8 data[4096]; __u16 size; __u8 rtype; }
pub const UHID_OUTPUT_DATA_SIZE: usize = 4096;
pub const UHID_OUTPUT_SIZE_OFFSET: usize = 4 + UHID_OUTPUT_DATA_SIZE; // 4100
pub const UHID_OUTPUT_RTYPE_OFFSET: usize = UHID_OUTPUT_SIZE_OFFSET + 2; // 4102
pub const UHID_FEATURE_REPORT: u8 = 0; // enum uhid_report_type (uhid.h)
pub const UHID_OUTPUT_REPORT: u8 = 1; // enum uhid_report_type
pub const UHID_INPUT_REPORT: u8 = 2; // enum uhid_report_type
// Numbered report flags (descriptor uses report IDs) for START dev_flags.
pub const UHID_DEV_NUMBERED_INPUT_REPORTS: u64 = 1 << 2;
pub const UHID_DEV_NUMBERED_OUTPUT_REPORTS: u64 = 1 << 1;

pub const EBADF: i32 = 9;
pub const EINVAL: i32 = 22;
pub const ENOSPC: i32 = 28;
pub const EALREADY: i32 = 114;
pub const MAX_SESSIONS: usize = 64;
// Bound on queued async events per session.  On overflow the session is failed
// (no silent drop).
pub const MAX_PENDING_EVENTS: usize = 1024;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum State {
    Uncreated,
    Ready,
}

/// Bounded FIFO of serialized async UHID events for one session, drained by
/// that session's delivery worker.  Never drops silently: overflow closes the
/// queue (fails the session).
pub struct EventQueue {
    inner: Mutex<VecDeque<Vec<u8>>>,
    cv: Condvar,
    closed: AtomicBool,
}

impl EventQueue {
    fn new() -> Arc<EventQueue> {
        Arc::new(EventQueue {
            inner: Mutex::new(VecDeque::new()),
            cv: Condvar::new(),
            closed: AtomicBool::new(false),
        })
    }

    /// Enqueue one event.  Returns false if the queue is closed or the bound is
    /// exceeded (in which case the queue is closed and the session is failed).
    pub fn push(&self, bytes: &[u8]) -> bool {
        let mut g = self.inner.lock().unwrap();
        if self.closed.load(Ordering::SeqCst) {
            return false;
        }
        if g.len() >= MAX_PENDING_EVENTS {
            // Fail this session rather than drop events silently.
            self.closed.store(true, Ordering::SeqCst);
            self.cv.notify_all();
            return false;
        }
        g.push_back(bytes.to_vec());
        self.cv.notify_one();
        true
    }

    /// Block until an event is available, or return None once the queue is
    /// closed and drained (worker shutdown).  `closed` is read under the same
    /// mutex used by close()/push(), so no wakeup is lost.
    fn pop_blocking(&self) -> Option<Vec<u8>> {
        let mut g = self.inner.lock().unwrap();
        loop {
            if let Some(b) = g.pop_front() {
                return Some(b);
            }
            if self.closed.load(Ordering::SeqCst) {
                return None;
            }
            g = self.cv.wait(g).unwrap();
        }
    }

    fn close(&self) {
        let _g = self.inner.lock().unwrap();
        self.closed.store(true, Ordering::SeqCst);
        self.cv.notify_all();
    }

    /// Mark the queue failed (worker delivery error).  Subsequent pushes are
    /// rejected; the session is treated as failed.
    fn fail(&self) {
        let _g = self.inner.lock().unwrap();
        self.closed.store(true, Ordering::SeqCst);
        self.cv.notify_all();
    }
}

pub struct Session {
    pub state: State,
    pub owner: u64, // conn_id that owns this session
    token: Option<OwnedFd>,
    q: Arc<EventQueue>,
    worker: Option<std::thread::JoinHandle<()>>,
}

impl Session {
    /// Stop the delivery worker, release the peer FD (RAII) and wake the peer.
    fn shutdown(mut self) {
        if let Some(tok) = self.token.as_ref() {
            // Unblock a worker stuck in write() on the shared socket.
            unsafe {
                libc::shutdown(tok.as_raw_fd(), libc::SHUT_RDWR);
            }
        }
        self.q.close();
        if let Some(h) = self.worker.take() {
            let _ = h.join();
        }
        // self.token (OwnedFd) dropped here -> peer sees EOF if still open.
    }
}

#[derive(Default)]
pub struct Registry {
    pub next: u32,
    pub map: HashMap<u32, Session>,
}

// Serialize a UHID_OUTPUT event using the formal `struct uhid_output_req`
// layout: type(4) | data[4096] | size(u16) | rtype(u8).  Returns None if the
// report exceeds 4096 bytes (no silent truncation).
/// Serialize a UHID_GET_REPORT event (type | id | rnum | rtype), padded
/// to the same total size serialize_output uses.
pub fn serialize_get_report(id: u32, rnum: u8, rtype: u8) -> Vec<u8> {
    let mut v = vec![0u8; 4 + UHID_OUTPUT_DATA_SIZE + 2 + 1];
    v[0..4].copy_from_slice(&UHID_GET_REPORT.to_ne_bytes());
    v[4..8].copy_from_slice(&id.to_ne_bytes());
    v[8] = rnum;
    v[9] = rtype;
    v
}

/// Serialize a UHID_SET_REPORT event (type | id | rnum | rtype | size |
/// data[4096]). `data` excludes the report-number byte (kernel semantics).
pub fn serialize_set_report(id: u32, rnum: u8, rtype: u8, data: &[u8]) -> Option<Vec<u8>> {
    if data.len() > UHID_OUTPUT_DATA_SIZE {
        return None;
    }
    let mut v = vec![0u8; 4 + 4 + 1 + 1 + 2 + UHID_OUTPUT_DATA_SIZE];
    v[0..4].copy_from_slice(&UHID_SET_REPORT.to_ne_bytes());
    v[4..8].copy_from_slice(&id.to_ne_bytes());
    v[8] = rnum;
    v[9] = rtype;
    let size = data.len() as u16;
    v[10..12].copy_from_slice(&size.to_ne_bytes());
    v[12..12 + data.len()].copy_from_slice(data);
    Some(v)
}

pub fn serialize_output(report: &[u8]) -> Option<Vec<u8>> {
    if report.len() > UHID_OUTPUT_DATA_SIZE {
        return None;
    }
    let n = report.len();
    let mut v = vec![0u8; 4 + UHID_OUTPUT_DATA_SIZE + 2 + 1];
    v[0..4].copy_from_slice(&UHID_OUTPUT.to_ne_bytes());
    v[4..4 + n].copy_from_slice(report);
    let size = n as u16;
    v[UHID_OUTPUT_SIZE_OFFSET..UHID_OUTPUT_SIZE_OFFSET + 2].copy_from_slice(&size.to_ne_bytes());
    v[UHID_OUTPUT_RTYPE_OFFSET] = UHID_OUTPUT_REPORT;
    Some(v)
}

fn write_all(fd: RawFd, buf: &[u8]) -> bool {
    let mut off = 0usize;
    while off < buf.len() {
        let n = unsafe {
            libc::write(fd, buf[off..].as_ptr() as *const libc::c_void, buf.len() - off)
        };
        if n < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return false;
        }
        if n == 0 {
            return false;
        }
        off += n as usize;
    }
    true
}

fn worker_loop(fd: RawFd, q: Arc<EventQueue>) {
    loop {
        match q.pop_blocking() {
            Some(bytes) => {
                if !write_all(fd, &bytes) {
                    q.fail(); // delivery error: fail the queue, reject further
                    break;
                }
            }
            None => break, // closed and drained
        }
    }
    unsafe {
        libc::close(fd);
    }
}

impl Registry {
    pub fn open(&mut self, owner: u64, token: OwnedFd) -> Result<u32, i32> {
        if self.map.len() >= MAX_SESSIONS {
            return Err(ENOSPC);
        }
        let mut id = self.next;
        self.next = self.next.wrapping_add(1);
        while self.map.contains_key(&id) {
            id = self.next;
            self.next = self.next.wrapping_add(1);
        }
        self.map.insert(
            id,
            Session { state: State::Uncreated, owner, token: Some(token), q: EventQueue::new(), worker: None },
        );
        Ok(id)
    }

    /// Spawn the delivery worker for a session (dup the peer FD into it).
    /// Returns false if the session is gone or the peer FD cannot be duplicated
    /// (caller must fail the open, not report success).
    pub fn spawn_worker(&mut self, id: u32) -> bool {
        let (dup, q) = {
            let s = match self.map.get(&id) {
                Some(s) => s,
                None => return false,
            };
            let tok = match s.token.as_ref() {
                Some(t) => t,
                None => return false,
            };
            let d = unsafe { libc::dup(tok.as_raw_fd()) };
            if d < 0 {
                return false;
            }
            (d, Arc::clone(&s.q))
        };
        let h = std::thread::spawn(move || worker_loop(dup, q));
        if let Some(s) = self.map.get_mut(&id) {
            s.worker = Some(h);
        }
        true
    }

    /// Handle a synchronous uhid write.  `payload` excludes the 4-byte type.
    pub fn write(&mut self, owner: u64, id: u32, ty: u32, payload: &[u8]) -> i32 {
        let s = match self.map.get_mut(&id) {
            Some(s) => s,
            None => return EBADF,
        };
        if s.owner != owner {
            return EBADF; // not owned by this connection
        }
        match ty {
            UHID_CREATE2 => {
                if s.state != State::Uncreated {
                    return EALREADY;
                }
                if payload.len() < CREATE2_RD_DATA_OFFSET {
                    return EINVAL;
                }
                let rd_size =
                    u16::from_le_bytes([payload[256], payload[257]]) as usize;
                if rd_size == 0 || rd_size > HID_MAX_DESCRIPTOR_SIZE {
                    return EINVAL;
                }
                if payload.len() < CREATE2_RD_DATA_OFFSET + rd_size {
                    return EINVAL;
                }
                s.state = State::Ready;
                /* UHID_START: type + dev_flags(u64) -> 12 bytes, async.
                 * The Switch Pro descriptor uses numbered reports. */
                let mut ev = [0u8; START_EVENT_SIZE];
                ev[0..4].copy_from_slice(&UHID_START.to_ne_bytes());
                let flags = UHID_DEV_NUMBERED_INPUT_REPORTS | UHID_DEV_NUMBERED_OUTPUT_REPORTS;
                ev[4..12].copy_from_slice(&flags.to_ne_bytes());
                if !s.q.push(&ev) {
                    return ENOSPC;
                }
                0
            }
            UHID_INPUT2 => {
                if s.state != State::Ready {
                    return EINVAL;
                }
                /* struct uhid_input2_req { __u16 size; __u8 data[]; } */
                if payload.len() < 2 {
                    return EINVAL;
                }
                let size =
                    u16::from_le_bytes([payload[INPUT_REQ_SIZE_OFFSET], payload[1]]) as usize;
                if size == 0 || payload.len() < 2 + size {
                    return EINVAL;
                }
                /* Stage 3c: boundary-validated, not converted yet. */
                0
            }
            UHID_DESTROY => {
                if s.state == State::Uncreated {
                    return EINVAL;
                }
                s.state = State::Uncreated;
                if !s.q.push(&UHID_STOP.to_ne_bytes()) {
                    return ENOSPC;
                }
                0
            }
            _ => EINVAL,
        }
    }

    /// Push an async broker→producer event (e.g. UHID_OUTPUT 0x01/0x10) onto a
    /// session's delivery queue (broker-internal; no owner check).  Returns
    /// false if the session is gone/closed.
    pub fn push_output(&self, id: u32, bytes: &[u8]) -> bool {
        match self.map.get(&id) {
            Some(s) => s.q.push(bytes),
            None => false,
        }
    }

    pub fn close(&mut self, owner: u64, id: u32) -> i32 {
        match self.map.get(&id) {
            Some(s) if s.owner == owner => {}
            _ => return EBADF,
        }
        if let Some(s) = self.map.remove(&id) {
            s.shutdown();
        }
        0
    }

    /// Reclaim all sessions owned by a connection (remove_conn / disconnect).
    pub fn reclaim_conn(&mut self, owner: u64) {
        let ids: Vec<u32> = self
            .map
            .iter()
            .filter(|(_, s)| s.owner == owner)
            .map(|(id, _)| *id)
            .collect();
        for id in ids {
            if let Some(s) = self.map.remove(&id) {
                s.shutdown();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn abi_offsets_match_uapi() {
        assert_eq!(CREATE2_RD_DATA_OFFSET, 276);
        assert_eq!(START_EVENT_SIZE, 12);
        assert_eq!(INPUT_REQ_SIZE_OFFSET, 0);
        assert_eq!(HID_MAX_DESCRIPTOR_SIZE, 4096);
    }

    #[test]
    fn queue_never_silently_drops_on_overflow() {
        let q = EventQueue::new();
        for i in 0..MAX_PENDING_EVENTS {
            assert!(q.push(&[i as u8]));
        }
        // Next push overflows: fails (returns false) and closes the queue.
        assert!(!q.push(&[0xFF]));
        assert!(!q.push(&[0xFE]));
        // Drained events are the original ones (no silent drop of the tail).
        for i in 0..MAX_PENDING_EVENTS {
            assert_eq!(q.pop_blocking(), Some(vec![i as u8]));
        }
        assert_eq!(q.pop_blocking(), None);
    }

    #[test]
    fn queue_close_unblocks_worker() {
        let q = EventQueue::new();
        q.push(&[1, 2, 3]);
        q.close();
        assert_eq!(q.pop_blocking(), Some(vec![1, 2, 3]));
        assert_eq!(q.pop_blocking(), None);
    }

    #[test]
    fn queue_fail_rejects_push() {
        let q = EventQueue::new();
        assert!(q.push(&[1]));
        q.fail(); // worker delivery error
        assert!(!q.push(&[2])); // subsequent registration rejected
    }

    #[test]
    fn serialize_output_layout_and_values() {
        let report = [0x10u8, 0, 1, 2, 3, 4, 5, 6, 7, 8];
        let ev = serialize_output(&report).unwrap();
        assert_eq!(u32::from_ne_bytes([ev[0], ev[1], ev[2], ev[3]]), UHID_OUTPUT);
        assert_eq!(&ev[4..4 + report.len()], &report);
        assert_eq!(
            u16::from_ne_bytes([ev[UHID_OUTPUT_SIZE_OFFSET], ev[UHID_OUTPUT_SIZE_OFFSET + 1]]),
            report.len() as u16
        );
        assert_eq!(ev[UHID_OUTPUT_RTYPE_OFFSET], UHID_OUTPUT_REPORT);
        // Oversized report is rejected, not silently truncated.
        assert!(serialize_output(&vec![0u8; UHID_OUTPUT_DATA_SIZE + 1]).is_none());
    }
}