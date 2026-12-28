// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
mod playstation;
mod switch_pro;
mod uhid;
// vinputd — libvirtualinput session broker (P1).
//
// One instance per container / trust domain.  Owns the session registry,
// device lifetime, per-open event delivery and quotas.  The control channel
// is AF_UNIX/SOCK_SEQPACKET carrying one JSON object per packet; data
// channels are SOCK_SEQPACKET socketpairs carrying fixed-width 16-byte
// event records.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io::{self, Read, Write};
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use std::os::unix::io::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::net::UnixStream;
use std::sync::{Arc, Condvar, Mutex};
use std::sync::atomic::{AtomicBool, Ordering};

const _: () = assert!(std::mem::align_of::<libc::cmsghdr>() % std::mem::align_of::<RawFd>() == 0);
use std::collections::VecDeque;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[allow(dead_code)] // protocol version constant; reserved for hello negotiation
const PROTOCOL_VERSION: u32 = 1;
const MAX_PACKET: usize = 65536;
const MAX_DEVICES: usize = 32;
const MAX_CONNS: usize = 128;
const MAX_READERS_PER_DEVICE: usize = 16;
const MAX_EVENTS_PER_FRAME: usize = 64;
const MAX_CONTROL_MESSAGE: usize = 64 * 1024;
const MAX_DESCRIPTOR_BYTES: usize = 48 * 1024;
const PENDING_PER_READER: usize = 256;
const RATE_PER_SECOND: u32 = 10_000;
const RATE_BURST: u32 = 1024;

const EV_SYN: u16 = 0x00;
const SYN_REPORT: u16 = 0x00;
const SYN_DROPPED: u16 = 0x03;
const EV_KEY: u16 = 0x01;
const EV_REL: u16 = 0x02;
const EV_ABS: u16 = 0x03;
const EV_MSC: u16 = 0x04;

const JS_EVENT_BUTTON: u16 = 0x01;
const JS_EVENT_AXIS: u16 = 0x02;
const JS_EVENT_INIT: u16 = 0x80;

const ENOENT: i32 = 2;
const EIO: i32 = 5;
const EBADF: i32 = 9;
const EACCES: i32 = 13;
const EBUSY: i32 = 16;
const EEXIST: i32 = 17;
const ENOSPC: i32 = 28;
const EINVAL: i32 = 22;
const ENOTSUP: i32 = 95;
const EPROTO: i32 = 71;
const EAGAIN: i32 = 11;
const ENODEV: i32 = 19;

// Device kinds. 1 = gamepad (dynamic, P1-P4). 2..4 = persistent logical
// devices (P5 stage 1): keyboard, relative mouse, absolute mouse.
const KIND_GAMEPAD: u32 = 1;
const KIND_KEYBOARD: u32 = 2;
const KIND_MOUSE_REL: u32 = 3;
const KIND_MOUSE_ABS: u32 = 4;
const MAX_PERSISTENT: usize = 4;
// Persistent device ids live in a distinct high range so they never collide
// with dynamic device ids (which start at 1).  Consumers reference persistent
// devices by fixed path; the numeric id is an internal handle key.
const PERSIST_ID_BASE: u32 = 0x1_0000;
// Fixed evdev minor base for persistent devices (major 13).  All dynamic
// minors (1000 + 2*(id-1), id < PERSIST_ID_BASE) stay below this.
const PERSIST_MINOR_BASE: u64 = 200_000;

// Fixed paths for persistent logical devices (distinct per kind).
const PATH_KEYBOARD: &str = "/dev/input/vinput-keyboard";
const PATH_MOUSE_REL: &str = "/dev/input/vinput-mouse-rel";
const PATH_MOUSE_ABS: &str = "/dev/input/vinput-mouse-abs";
const PATH_GAMEPAD0: &str = "/dev/input/vinput-gamepad0";

const PROFILE_KEYBOARD: &str = "vinput-keyboard-v1";
const PROFILE_MOUSE_REL: &str = "vinput-mouse-rel-v1";
const PROFILE_MOUSE_ABS: &str = "vinput-mouse-abs-v1";
const PROFILE_GAMEPAD0: &str = "vinput-gamepad0-v1";

// ---------------------------------------------------------------------------
// Descriptor model
// ---------------------------------------------------------------------------

#[derive(Deserialize, Serialize, Clone, Debug)]
#[serde(deny_unknown_fields)]
struct AbsDescIn {
    code: u16,
    min: i32,
    max: i32,
    fuzz: i32,
    flat: i32,
    resolution: i32,
    initial: i32,
}

#[derive(Deserialize, Serialize, Clone, Debug)]
#[serde(deny_unknown_fields)]
struct DescIn {
    kind: u32,
    name: String,
    #[serde(default)]
    phys: Option<String>,
    #[serde(default)]
    uniq: Option<String>,
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
    keys: Vec<u16>,
    abs: Vec<AbsDescIn>,
    rel: Vec<u16>,
    msc: Vec<u16>,
    props: Vec<u16>,
    ff: Vec<u16>,
    joy_buttons: Vec<u16>,
    joy_axes: Vec<u16>,
    ff_effects_max: u32,
    #[serde(default)]
    uinput: bool,
}

#[derive(Serialize, Clone, Debug)]
struct DescOut {
    id: u32,
    epoch: String,
    generation: u32,
    kind: u32,
    name: String,
    phys: Option<String>,
    uniq: Option<String>,
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
    keys: Vec<u16>,
    abs: Vec<AbsDescIn>,
    rel: Vec<u16>,
    msc: Vec<u16>,
    props: Vec<u16>,
    ff: Vec<u16>,
    joy_buttons: Vec<u16>,
    joy_axes: Vec<u16>,
    ff_effects_max: u32,
    event_node: String,
    js_node: Option<String>,
    input_sysname: String,
    event_devnum: Devnum,
    js_devnum: Option<Devnum>,
    // P16b hidraw virtualization (present only on the UHID session's
    // primary device): synthesized /dev/hidraw node + HID parent sysname.
    #[serde(skip_serializing_if = "Option::is_none")]
    hidraw_node: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    hidraw_sysname: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    hid_sysname: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    hidraw_devnum: Option<Devnum>,
}

#[derive(Serialize, Clone, Debug)]
struct Devnum {
    major: u64,
    minor: u64,
}

impl DescIn {
    fn validate(&self) -> Result<(), i32> {
        self.validate_kinds(&[KIND_GAMEPAD])
    }
    fn validate_kinds(&self, allowed: &[u32]) -> Result<(), i32> {
        if !allowed.contains(&self.kind) {
            return Err(ENOTSUP);
        }
        if self.name.is_empty() || self.name.len() > 79 || self.name.as_bytes().contains(&0) {
            return Err(EINVAL);
        }
        if let Some(p) = &self.phys {
            if p.len() > 127 || p.as_bytes().contains(&0) {
                return Err(EINVAL);
            }
        }
        if let Some(u) = &self.uniq {
            if u.len() > 127 || u.as_bytes().contains(&0) {
                return Err(EINVAL);
            }
        }
        if self.ff_effects_max > 16 {
            return Err(EINVAL);
        }
        if self.ff_effects_max != 0 && self.ff.is_empty() {
            return Err(EINVAL);
        }
        let mut sorted = self.keys.clone();
        sorted.sort_unstable();
        sorted.dedup();
        if sorted.len() != self.keys.len() {
            return Err(EINVAL);
        }
        let mut codes: Vec<u16> = self.abs.iter().map(|a| a.code).collect();
        let mut sorted_codes = codes.clone();
        sorted_codes.sort_unstable();
        sorted_codes.dedup();
        if sorted_codes.len() != codes.len() {
            return Err(EINVAL);
        }
        codes.sort_unstable();
        if codes != sorted_codes {
            return Err(EINVAL);
        }
        for a in &self.abs {
            if a.min >= a.max || a.min > a.initial || a.initial > a.max {
                return Err(EINVAL);
            }
            if a.fuzz < 0 || a.flat < 0 || a.resolution < 0 {
                return Err(EINVAL);
            }
        }
        for list in [&self.rel, &self.msc, &self.props, &self.ff, &self.joy_buttons, &self.joy_axes] {
            let mut s = list.clone();
            s.sort_unstable();
            s.dedup();
            if s.len() != list.len() {
                return Err(EINVAL);
            }
        }
        Ok(())
    }
}

// ---------------------------------------------------------------------------
// Runtime state
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Role {
    Producer,
    Reader,
    Monitor,
    Admin,
}

impl Role {
    fn parse(s: &str) -> Option<Role> {
        match s {
            "producer" => Some(Role::Producer),
            "reader" => Some(Role::Reader),
            "monitor" => Some(Role::Monitor),
            "admin" => Some(Role::Admin),
            _ => None,
        }
    }
}

struct TokenBucket {
    tokens: f64,
    last: Instant,
}

impl TokenBucket {
    fn new() -> Self {
        TokenBucket { tokens: RATE_BURST as f64, last: Instant::now() }
    }
    fn take(&mut self, n: u32) -> bool {
        let now = Instant::now();
        let elapsed = now.duration_since(self.last).as_secs_f64();
        self.last = now;
        self.tokens = (self.tokens + elapsed * RATE_PER_SECOND as f64).min(RATE_BURST as f64);
        if self.tokens >= n as f64 {
            self.tokens -= n as f64;
            true
        } else {
            false
        }
    }
}

#[allow(dead_code)] // result is reserved for async completion
struct Pending {
    effect_id: u32,
    owner: u32,
    effect: Effect,
    erase: bool,
    done: Arc<(Mutex<Option<(i32, Option<Effect>)>>, Condvar)>,
    result: Option<i32>,
}

#[derive(Clone)]
#[allow(dead_code)] // request_id kept for diagnostics
struct Effect {
    owner: u32,
    request_id: u32,
    effect_id: u32,
    strong: u16,
    weak: u16,
    length_ms: u16,
    delay_ms: u16,
}

/// Per-effect playback state, mirroring Linux ff-memless `ml_effect_state`
/// (v6.12 drivers/input/ff-memless.c; hid-nintendo uses memless).  `play_at`
/// is when the current iteration becomes audible (delay before the first
/// iteration and between repeats); `stop_at` is when it ends (None = the
/// uploaded length was 0, which never expires by time); `remaining` counts
/// iterations including the current one; `started` means the current
/// iteration is due and was included in the last emission.
#[derive(Clone)]
struct FfPlayState {
    strong: u16,
    weak: u16,
    delay_ms: u16,
    length_ms: u16,
    remaining: i32,
    play_at: Instant,
    stop_at: Option<Instant>,
    /// FF_EFFECT_STARTED: playback has been requested (count not exhausted).
    started: bool,
    /// FF_EFFECT_PLAYING: the effect is currently in the synthesis (audible).
    playing: bool,
}

impl FfPlayState {
    /// ml_ff_upload: uploading over a started effect restarts its timing
    /// from now.  The kernel computes the FIRST iteration's play_at/stop_at
    /// from the OLD effect's delay/length (ff-core.c calls ff->upload before
    /// ff->effects[id] is updated, so state->effect still points at the old
    /// effect); subsequent iterations use the NEW delay/length (stored here).
    /// Magnitudes are the NEW ones (state->effect is updated after upload).
    fn restart(
        &mut self,
        strong: u16,
        weak: u16,
        new_length_ms: u16,
        new_delay_ms: u16,
        old_length_ms: u16,
        old_delay_ms: u16,
    ) {
        self.strong = strong;
        self.weak = weak;
        self.delay_ms = new_delay_ms;
        self.length_ms = new_length_ms;
        let now = Instant::now();
        self.play_at = now + Duration::from_millis(old_delay_ms as u64);
        // stop_at uses the OLD length (kernel: state->effect is still the old
        // effect).  But the expire condition uses the NEW length, so:
        //  - NEW length == 0 -> never expires by time: use None (a finite
        //    stop_at here would cause needless timer wakeups).
        //  - NEW length > 0, OLD length == 0 -> stop_at = play_at, so the
        //    effect expires immediately (no residual indefinite rumble).
        //  - otherwise -> play_at + OLD length (first iteration), then NEW.
        self.stop_at = if new_length_ms == 0 {
            None
        } else {
            Some(self.play_at + Duration::from_millis(old_length_ms as u64))
        };
        // PLAYING is cleared; STARTED remains set.
        self.started = true;
        self.playing = false;
    }
}

#[allow(dead_code)] // live kept for state diagnostics
struct Device {
    desc: DescOut,
    producer: u64,
    uinput: bool,
    uinput_chan: Option<OwnedFd>,
    next_request_id: u32,
    pending: BTreeMap<u32, Pending>,
    effects: BTreeMap<u32, Effect>,
    gain: u16,
    playing: BTreeMap<u32, FfPlayState>,
    live: bool,
    keys_down: BTreeSet<u16>,
    abs_values: BTreeMap<u16, i32>,
    frame_seq: u64,
    handles: Vec<u32>,
    bucket: TokenBucket,
    // Type-B multi-touch state (authoritative for EVIOCGMTSLOTS queries):
    // per-slot values for MT abs codes, current slot, slot count.
    mt_current: usize,
    mt_num_slots: usize,
    mt_values: BTreeMap<(usize, u16), i32>,
    // Last ABS_MT_SLOT actually delivered to readers (kernel stages slot
    // changes and flushes them with the next changed MT value).
    mt_emitted: i32,
}

/// One producer lease on a persistent device: the keys it currently
/// holds plus, for uinput producers, the token socketpair end the broker
/// writes synthesized FF events to (None for C ABI producers).
struct ProducerLease {
    keys: BTreeSet<u16>,
    token_fd: Option<OwnedFd>,
}

// P5 stage-1 persistent logical device.  Owned by the daemon; the producer
// only holds a lease (Option<u64>).  Capabilities (desc) are fixed at
// creation and never change, so consumers see a stable device id and
// capability set across producer reconnect.
struct PersistentDevice {
    desc: DescOut,
    profile: String,
    path: String,
    // Opt-in (INPUT-EXT-1): when false (default) at most one producer lease
    // exists and a second attach gets EBUSY, exactly as before. When true,
    // several producers may hold leases; each entry tracks the keys that
    // producer currently holds so disconnect releases only its exclusive
    // keys. keys_down is the union across producers.
    multi_producer: bool,
    producers: BTreeMap<u64, ProducerLease>,
    // FF state (INPUT-EXT-3): effects are broker-owned by consumer handle;
    // the upload/playback channel targets the current FF recipient
    // producer (earliest attached lease). Cleared when that producer goes.
    ff_effects: BTreeMap<u32, Effect>,
    ff_pending: BTreeMap<u32, Pending>,
    ff_playing: BTreeMap<u32, FfPlayState>,
    ff_next_request_id: u32,
    ff_gain: u16,
    keys_down: BTreeSet<u16>,
    abs_values: BTreeMap<u16, i32>,
    frame_seq: u64,
    handles: Vec<u32>,
    bucket: TokenBucket,
    mt_current: usize,
    mt_num_slots: usize,
    mt_values: BTreeMap<(usize, u16), i32>,
}

impl PersistentDevice {
    // Key transitions for one submitting producer. Global keys_down is the
    // union of per-producer held sets; an event is delivered only when the
    // global state actually changes (press of an already-held key by a
    // second producer, or its release while another producer holds it, is
    // accepted but not delivered).
    fn key_transition_mask(&mut self, conn_id: u64, parsed: &[(u16, u16, i32)]) -> Vec<bool> {
        let mut deliver = vec![true; parsed.len()];
        for (i, &(t, c, v)) in parsed.iter().enumerate() {
            if t != EV_KEY {
                continue;
            }
            deliver[i] = match v {
                1 => {
                    if let Some(mine) = self.producers.get_mut(&conn_id) {
                        mine.keys.insert(c);
                    }
                    self.keys_down.insert(c)
                }
                0 => {
                    if let Some(mine) = self.producers.get_mut(&conn_id) {
                        mine.keys.remove(&c);
                    }
                    let held = self.producers.values().any(|s| s.keys.contains(&c));
                    if held {
                        false
                    } else {
                        self.keys_down.remove(&c)
                    }
                }
                _ => false, // auto-repeat: accepted, never delivered (as before)
            };
        }
        deliver
    }
}

struct Queue {
    inner: Mutex<VecDeque<Vec<u8>>>,
    cv: Condvar,
    closed: AtomicBool,
}

impl Queue {
    fn new() -> Arc<Queue> {
        Arc::new(Queue {
            inner: Mutex::new(VecDeque::new()),
            cv: Condvar::new(),
            closed: AtomicBool::new(false),
        })
    }
    fn push(&self, packets: &[Vec<u8>]) -> bool {
        let mut g = self.inner.lock().unwrap();
        if self.closed.load(Ordering::SeqCst) {
            return false;
        }
        if g.len() + packets.len() > PENDING_PER_READER {
            g.clear();
            g.push_back(encode_event(monotonic_ns(), EV_SYN, SYN_DROPPED, 0));
            g.push_back(encode_event(monotonic_ns(), EV_SYN, SYN_REPORT, 0));
        } else {
            for p in packets {
                g.push_back(p.clone());
            }
        }
        self.cv.notify_one();
        true
    }
    fn len(&self) -> usize {
        self.inner.lock().unwrap().len()
    }
    // Kernel evdev_handle_get_val semantics (__evdev_flush_queue): drop
    // queued events of the given type for this client only, compacting the
    // rest and dropping SYN_REPORT groups that become empty (a leading
    // SYN_REPORT is retained). Packets already written to the reader
    // socketpair by the writer thread cannot be recalled; the broker-side
    // queue is the part the kernel client buffer corresponds to.
    fn prune_type(&self, evtype: u16) {
        let mut g = self.inner.lock().unwrap();
        let mut out: VecDeque<Vec<u8>> = VecDeque::with_capacity(g.len());
        let mut num: i32 = 1; // init to 1 so a leading SYN_REPORT is kept
        while let Some(pkt) = g.pop_front() {
            if pkt.len() < 16 {
                out.push_back(pkt);
                continue;
            }
            let t = u16::from_le_bytes([pkt[8], pkt[9]]);
            let c = u16::from_le_bytes([pkt[10], pkt[11]]);
            let is_report = t == EV_SYN && c == SYN_REPORT;
            if t == evtype {
                continue;
            }
            if is_report && num == 0 {
                continue;
            }
            num += 1;
            out.push_back(pkt);
            if is_report {
                num = 0;
            }
        }
        *g = out;
    }
    fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        self.cv.notify_one();
    }
}

#[allow(dead_code)] // id/conn_id kept for diagnostics
struct Handle {
    id: u32,
    device_id: u32,
    persistent: bool,
    conn_id: u64,
    joydev: bool,
    q: Arc<Queue>,
}

#[allow(dead_code)] // conn_id kept for diagnostics
struct Monitor {
    conn_id: u64,
    q: Arc<Queue>,
}

#[allow(dead_code)] // id/uid kept for auth diagnostics
struct Conn {
    id: u64,
    uid: u32,
    role: Role,
    owned: Vec<u32>,
    handles: Vec<u32>,
    feedback: Option<Arc<Queue>>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum UhidKind {
    SwitchPro,
    Ps(playstation::PsKind),
}

struct UhidSessionDevices {
    kind: UhidKind,
    devices: Vec<u32>,
}

/// P16b hidraw ledger entry: one per UHID session (kernel hidraw device).
struct HidrawLedger {
    minor: u32,
    sid: u32,
    device_id: u32,
    rd: Vec<u8>,
    bustype: u16,
    vendor: u16,
    product: u16,
    version: u16,
    name: String,
    phys: String,
    uniq: String,
}

/// Per-open hidraw input queue. Kernel hidraw semantics: ring of
/// HIDRAW_BUFFER_SIZE (64) entries with effective capacity 63;
/// when full, the newest report is dropped for that client and no
/// marker is queued (unlike the evdev SYN_DROPPED policy).
struct HidQueue {
    inner: Mutex<VecDeque<Vec<u8>>>,
    cv: Condvar,
    closed: AtomicBool,
}

const HIDRAW_QUEUE_CAP: usize = 63;

impl HidQueue {
    fn new() -> Arc<HidQueue> {
        Arc::new(HidQueue { inner: Mutex::new(VecDeque::new()), cv: Condvar::new(), closed: AtomicBool::new(false) })
    }
    fn push_raw(&self, report: &[u8]) {
        let mut g = self.inner.lock().unwrap();
        if self.closed.load(Ordering::SeqCst) {
            return;
        }
        if g.len() >= HIDRAW_QUEUE_CAP {
            return; // drop newest (kernel hidraw_report_event)
        }
        g.push_back(report.to_vec());
        self.cv.notify_one();
    }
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
}

struct HidHandle {
    id: u32,
    conn_id: u64,
    sid: u32,
    minor: u32,
    q: Arc<HidQueue>,
    writer_fd: Option<OwnedFd>,
    worker: Option<std::thread::JoinHandle<()>>,
}

/// One queued GET/SET_REPORT request awaiting the creator's reply.
struct PendingReport {
    id: u32,
    is_get: bool,
    rnum: u8,
    rtype: u8,
    data: Vec<u8>,
    waiter: Arc<(Mutex<Option<(i32, Vec<u8>)>>, Condvar)>,
}

/// Per-session serialized report requests (kernel UHID allows one
/// outstanding report transaction per session).
struct SessionReports {
    queue: VecDeque<PendingReport>,
    running: Option<u32>,
}

impl Default for SessionReports {
    fn default() -> Self {
        SessionReports { queue: VecDeque::new(), running: None }
    }
}

struct Broker {
    epoch: String,
    next_device_id: u32,
    devices: BTreeMap<u32, Device>,
    persistent: BTreeMap<u32, PersistentDevice>,
    next_persist_id: u32,
    handles: BTreeMap<u32, Handle>,
    next_handle_id: u32,
    revision: u64,
    conns: HashMap<u64, Conn>,
    next_conn_id: u64,
    monitors: BTreeMap<u64, Monitor>,
    descriptor_bytes: usize,
    uhid: uhid::Registry,
    // Internal devices per UHID session (gamepad first, then profile extras).
    uhid_devices: HashMap<u32, UhidSessionDevices>,
    // PlayStation per-session state (seq_tag, sensor timestamps).
    uhid_ps_sessions: HashMap<u32, playstation::PsSession>,
    // device_id -> session_id (for FF output routing).
    uhid_device_session: HashMap<u32, u32>,
    // Stage 3e: per-session pending init subcommands (subcmd id, deadline ms).
    uhid_init_pending: HashMap<u32, VecDeque<(u8, u64)>>,
    // Stage 3e: 0 = Initializing, 1 = Ready, 2 = Failed.
    uhid_init_state: HashMap<u32, u8>,
    // P16b hidraw virtualization: per-session ledger (minor -> entry),
    // session -> minor index, live hidraw handles, and serialized
    // GET/SET_REPORT pending queues per session.
    hidraw_ledgers: BTreeMap<u32, HidrawLedger>,
    hidraw_by_sid: HashMap<u32, u32>,
    hidraw_handles: BTreeMap<u32, HidHandle>,
    report_pending: HashMap<u32, SessionReports>,
    next_report_id: u32,
}

struct Reply {
    value: Value,
    fds: Vec<RawFd>,
    wait: Option<Arc<(Mutex<Option<(i32, Option<Effect>)>>, Condvar)>>,
    wait_rid: Option<u32>,
    wait_device: Option<u32>,
    // P16b feature-report wait: (errno, data) completed by the creator's
    // GET/SET_REPORT_REPLY, waited on outside the broker lock by the
    // connection thread (5s kernel-equivalent timeout handled there).
    wait_report: Option<Arc<(Mutex<Option<(i32, Vec<u8>)>>, Condvar)>>,
    wait_sid: Option<u32>,
    wait_report_id: u32,
}

impl Reply {
    fn ok(id: u32, result: Value) -> Reply {
        Reply { value: json!({"v": 1, "id": id, "ok": true, "result": result}), fds: Vec::new(), wait: None, wait_rid: None, wait_device: None, wait_report: None, wait_sid: None, wait_report_id: 0 }
    }
    fn err(id: u32, errno: i32, message: &str) -> Reply {
        Reply {
            value: json!({"v": 1, "id": id, "ok": false, "errno": errno, "message": message}),
            fds: Vec::new(),
            wait: None,
            wait_rid: None,
            wait_device: None, wait_report: None, wait_sid: None, wait_report_id: 0,
        }
    }
}

fn get<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    v.get(key)
}

fn as_u32(v: Option<&Value>) -> Option<u32> {
    v.and_then(|x| x.as_u64()).and_then(|x| u32::try_from(x).ok())
}

fn settle_timeout(
    broker: &Arc<Mutex<Broker>>,
    done: &Arc<(Mutex<Option<(i32, Option<Effect>)>>, Condvar)>,
    rid: Option<u32>,
    did: Option<u32>,
) -> Option<(i32, Option<Effect>)> {
    let mut b = broker.lock().unwrap();
    let (lock, cv) = &**done;
    let mut settled = lock.lock().unwrap();

    if settled.is_none() {
        if let (Some(rid), Some(did)) = (rid, did) {
            if let Some(d) = b.devices.get_mut(&did) {
                let same = d.pending.get(&rid)
                    .map(|p| Arc::ptr_eq(&p.done, done))
                    .unwrap_or(false);

                if same {
                    d.pending.remove(&rid);
                }
            }
        }

        *settled = Some((-EIO, None));
        cv.notify_one();
    }

    settled.clone()
}

/// Compute which parsed events to deliver, applying per-device EV_KEY state
/// transitions.  Only 0->1 (press) and 1->0 (release) transitions are
/// delivered.  A duplicate `value=1` (already down), a redundant `value=0`
/// (already up) and `value=2` (auto-repeat) are suppressed: the daemon never
/// synthesises auto-repeat, it leaves that to the consumer (Xorg).  Non-EV_KEY
/// events are always delivered.  `keys_down` is updated in place.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum InitStep {
    None,
    Ready,
    Failed,
}

// Correct init matching: never silently drop; Ready only when every required
// ACK is received in time.  A late ACK (deadline passed) fails the session.
fn init_on_reply(pending: &mut VecDeque<(u8, u64)>, sub: u8, ack: bool, now: u64) -> InitStep {
    if let Some(pos) = pending.iter().position(|(s, _)| *s == sub) {
        let (_, dl) = pending[pos];
        if dl <= now {
            return InitStep::Failed; // ACK arrived after the deadline
        }
        pending.remove(pos);
        if !ack {
            return InitStep::Failed; // NACK
        }
        if pending.is_empty() {
            return InitStep::Ready;
        }
    }
    InitStep::None // unknown / duplicate / partial
}

fn init_expired(pending: &VecDeque<(u8, u64)>, now: u64) -> bool {
    pending.iter().any(|(_, dl)| *dl <= now)
}


/// Kernel input_defuzz_abs_event (drivers/input/input.c), computed in i64
/// so the intermediate products cannot overflow i32 (the C original relies
/// on wrapping arithmetic; results agree for all in-range inputs).
fn defuzz_abs_event(value: i32, old_val: i32, fuzz: i32) -> i32 {
    if fuzz != 0 {
        let (v, o, f) = (value as i64, old_val as i64, fuzz as i64);
        if v > o - f / 2 && v < o + f / 2 {
            return old_val;
        }
        if v > o - f && v < o + f {
            return ((o * 3 + v) / 4) as i32;
        }
        if v > o - f * 2 && v < o + f * 2 {
            return ((o + v) / 2) as i32;
        }
    }
    value
}

/// Track Type-B multi-touch slot state from submitted events so state
/// queries (EVIOCGMTSLOTS / EVIOCGABS on MT codes) can be answered from
/// the broker, which is the single source of truth for device state.
fn track_mt_event(
    mt_current: &mut usize,
    mt_num_slots: &mut usize,
    mt_values: &mut BTreeMap<(usize, u16), i32>,
    t: u16,
    c: u16,
    v: i32,
) {
    const EV_ABS: u16 = 0x03;
    const ABS_MT_SLOT: u16 = 0x2F;
    if t != EV_ABS {
        return;
    }
    if c == ABS_MT_SLOT {
        if v >= 0 && v < 64 {
            *mt_current = v as usize;
            if *mt_num_slots < *mt_current + 1 {
                *mt_num_slots = *mt_current + 1;
            }
        }
    } else if (0x30..=0x3D).contains(&c) {
        mt_values.insert((*mt_current, c), v);
        if *mt_num_slots < *mt_current + 1 {
            *mt_num_slots = *mt_current + 1;
        }
    }
}

impl Broker {
    fn new() -> Broker {
        Broker {
            epoch: uuid_v4(),
            next_device_id: 1,
            devices: BTreeMap::new(),
            persistent: BTreeMap::new(),
            next_persist_id: PERSIST_ID_BASE,
            handles: BTreeMap::new(),
            next_handle_id: 1,
            revision: 0,
            conns: HashMap::new(),
            next_conn_id: 1,
            monitors: BTreeMap::new(),
            descriptor_bytes: 0,
            uhid: uhid::Registry::default(),
            uhid_devices: HashMap::new(),
            uhid_ps_sessions: HashMap::new(),
            uhid_device_session: HashMap::new(),
            uhid_init_pending: HashMap::new(),
            uhid_init_state: HashMap::new(),
            hidraw_ledgers: BTreeMap::new(),
            hidraw_by_sid: HashMap::new(),
            hidraw_handles: BTreeMap::new(),
            report_pending: HashMap::new(),
            next_report_id: 1,
        }
    }

    fn add_conn(&mut self, uid: u32, role: Role) -> Option<u64> {
        if self.conns.len() >= MAX_CONNS {
            return None;
        }
        let id = self.next_conn_id;
        self.next_conn_id += 1;
        self.conns.insert(id, Conn { id, uid, role, owned: Vec::new(), handles: Vec::new(), feedback: None });
        Some(id)
    }

    fn remove_conn(&mut self, conn_id: u64) {
        let conn = match self.conns.remove(&conn_id) {
            Some(c) => c,
            None => return,
        };
        // P10: reclaim UHID sessions owned by this connection.
        let owned_sids: Vec<u32> = self
            .uhid
            .map
            .iter()
            .filter(|(_, s)| s.owner == conn_id)
            .map(|(id, _)| *id)
            .collect();
        for sid in owned_sids {
            self.teardown_hidraw_session(sid);
            self.uhid_init_pending.remove(&sid);
            self.uhid_init_state.remove(&sid);
            if let Some(sess) = self.uhid_devices.remove(&sid) {
                for did in sess.devices {
                    self.destroy_device(did);
                    self.uhid_device_session.remove(&did);
                }
            }
            self.uhid_ps_sessions.remove(&sid);
        }
        {
            let orphan_hidraw: Vec<u32> = self.hidraw_handles.values().filter(|h| h.conn_id == conn_id).map(|h| h.id).collect();
            for hid in orphan_hidraw {
                self.close_hidraw_handle(hid);
            }
        }
        self.uhid.reclaim_conn(conn_id);
        if let Some(f) = &conn.feedback { f.close(); }
        for device_id in conn.owned {
            self.destroy_device(device_id);
        }
        // Persistent devices survive producer disconnect: drop the lease and
        // release any held keys/buttons so no stuck input remains.
        let released: Vec<u32> = self
            .persistent
            .iter()
            .filter(|(_, d)| d.producers.contains_key(&conn_id))
            .map(|(id, _)| *id)
            .collect();
        for pid in released {
            self.persistent_remove_producer(pid, conn_id);
        }
        for handle_id in conn.handles {
            self.close_handle(handle_id);
        }
        self.monitors.remove(&conn_id);
    }

    // Remove one producer lease from a persistent device and release the
    // keys it held exclusively (still-held-by-others keys stay down), so
    // consumers observe a clean release with no stuck input.
    fn persistent_remove_producer(&mut self, pid: u32, conn_id: u64) {
        // If the departing producer was the FF recipient, its pending
        // uploads fail and broker-side effects are dropped (they must be
        // re-uploaded after a producer re-attaches; see design doc).
        let was_recipient = self.ff_recipient(pid) == Some(conn_id);
        let (keys, handles) = {
            let pd = match self.persistent.get_mut(&pid) {
                Some(d) => d,
                None => return,
            };
            let Some(mine) = pd.producers.remove(&conn_id) else {
                return;
            };
            if was_recipient {
                let pending: Vec<Pending> = std::mem::take(&mut pd.ff_pending).into_values().collect();
                pd.ff_effects.clear();
                pd.ff_playing.clear();
                for p in pending {
                    let mut g = p.done.0.lock().unwrap();
                    *g = Some((-EIO, None));
                    p.done.1.notify_one();
                }
            }
            let remaining: BTreeSet<u16> =
                pd.producers.values().flat_map(|s| s.keys.iter().copied()).collect();
            let keys: Vec<u16> = mine.keys
                .difference(&remaining)
                .copied()
                .filter(|k| pd.keys_down.remove(k))
                .collect();
            (keys, pd.handles.clone())
        };
        if keys.is_empty() {
            return;
        }
        let ts = monotonic_ns();
        let mut packets: Vec<Vec<u8>> = Vec::new();
        for k in keys {
            packets.push(encode_event(ts, EV_KEY, k, 0));
        }
        packets.push(encode_event(ts, EV_SYN, SYN_REPORT, 0));
        for handle_id in handles {
            self.fanout(handle_id, &packets);
        }
    }

    fn revision_string(&self) -> String {
        self.revision.to_string()
    }

    fn descriptor_json(&self, id: u32) -> Option<Value> {
        self.devices.get(&id).map(|d| serde_json::to_value(&d.desc).unwrap())
    }

    fn dispatch(&mut self, conn_id: u64, packet: &[u8], fds: Vec<OwnedFd>) -> Reply {
        self.check_timers();
        let value: Value = match serde_json::from_slice(packet) {
            Ok(v) => v,
            Err(_) => return Reply::err(0, EPROTO, "invalid json"),
        };
        if value.get("v").and_then(|v| v.as_u64()) != Some(1) {
            return Reply::err(0, EPROTO, "unsupported version");
        }
        let id = as_u32(get(&value, "id")).unwrap_or(0);
        let op = match get(&value, "op").and_then(|v| v.as_str()) {
            Some(op) => op,
            None => return Reply::err(id, EPROTO, "missing op"),
        };
        let role = match self.conns.get(&conn_id) {
            Some(c) => c.role,
            None => return Reply::err(id, EBADF, "unknown connection"),
        };
        let allowed = matches!(
            (op, role),
            ("hello", _)
                | ("create", Role::Producer)
                | ("create_profile", Role::Producer)
                | ("submit", Role::Producer)
                | ("destroy", Role::Producer)
                | ("list", Role::Reader | Role::Monitor | Role::Admin)
                | ("describe", Role::Reader | Role::Monitor | Role::Admin)
                | ("open", Role::Reader)
                | ("state", Role::Reader)
                | ("close", Role::Reader)
                | ("watch", Role::Monitor)
                | ("feedback_subscribe", Role::Producer)
                | ("ff_upload", Role::Reader)
                | ("ff_erase", Role::Reader)
                | ("ff_play", Role::Reader | Role::Producer)
                | ("ff_gain", Role::Reader)
                | ("ff_begin_upload", Role::Producer)
                | ("ff_end_upload", Role::Producer)
                | ("ff_begin_erase", Role::Producer)
                | ("ff_end_erase", Role::Producer)
                | ("persist_create", Role::Admin)
                | ("persist_list", Role::Reader | Role::Monitor | Role::Admin)
                | ("persist_attach", Role::Producer)
                | ("persist_detach", Role::Producer)
                | ("uhid_open", Role::Producer)
                | ("uhid_write", Role::Producer)
                | ("uhid_close", Role::Producer)
                | ("hidraw_write", Role::Reader)
                | ("hidraw_rdesc", Role::Reader)
                | ("feature", Role::Reader)
        );
        if !allowed {
            return Reply::err(id, EACCES, "operation not permitted for role");
        }
        match op {
            "hello" => Reply::ok(
                id,
                json!({"epoch": self.epoch, "features": ["evdev", "joydev", "uinput", "watch"]}),
            ),
            "create" => self.op_create(conn_id, id, &value, fds),
            "create_profile" => self.op_create_profile(conn_id, id, &value),
            "submit" => self.op_submit(conn_id, id, &value),
            "destroy" => self.op_destroy(conn_id, id, &value),
            "list" => self.op_list(id),
            "describe" => self.op_describe(id, &value),
            "open" => self.op_open(conn_id, id, &value),
            "state" => self.op_state(id, conn_id, &value),
            "close" => self.op_close(conn_id, id, &value),
            "watch" => self.op_watch(conn_id, id),
            "feedback_subscribe" => self.op_feedback_subscribe(conn_id, id),
            "ff_upload" => self.op_ff_upload(conn_id, id, &value),
            "ff_erase" => self.op_ff_erase(conn_id, id, &value),
            "ff_play" => self.op_ff_play(conn_id, id, &value),
            "ff_gain" => self.op_ff_gain(conn_id, id, &value),
            "ff_begin_upload" => self.op_ff_begin_upload(conn_id, id, &value),
            "ff_end_upload" => self.op_ff_end_upload(conn_id, id, &value),
            "ff_begin_erase" => self.op_ff_begin_erase(conn_id, id, &value),
            "ff_end_erase" => self.op_ff_end_erase(conn_id, id, &value),
            "persist_create" => self.op_persist_create(conn_id, id, &value),
            "persist_list" => self.op_persist_list(id),
            "persist_attach" => self.op_persist_attach(conn_id, id, &value, fds),
            "persist_detach" => self.op_persist_detach(conn_id, id, &value),
            "uhid_open" => self.op_uhid_open(conn_id, id, fds),
            "uhid_write" => self.op_uhid_write(conn_id, id, &value),
            "uhid_close" => self.op_uhid_close(conn_id, id, &value),
            "hidraw_write" => self.op_hidraw_write(conn_id, id, &value),
            "hidraw_rdesc" => self.op_hidraw_rdesc(conn_id, id, &value),
            "feature" => self.op_feature(conn_id, id, &value),
            _ => Reply::err(id, ENOTSUP, "unknown op"),
        }
    }

    fn op_create(&mut self, conn_id: u64, id: u32, value: &Value, mut fds: Vec<OwnedFd>) -> Reply {
        let desc: DescIn = match get(value, "descriptor").cloned().map(serde_json::from_value).transpose() {
            Ok(Some(d)) => d,
            _ => return Reply::err(id, EPROTO, "missing or invalid descriptor"),
        };
        if let Err(e) = desc.validate() {
            return Reply::err(id, e, "invalid descriptor");
        }
        let encoded = match serde_json::to_vec(&desc) {
            Ok(v) => v,
            Err(_) => return Reply::err(id, EINVAL, "descriptor not serializable"),
        };
        if encoded.len() > MAX_CONTROL_MESSAGE || self.descriptor_bytes + encoded.len() > MAX_DESCRIPTOR_BYTES {
            return Reply::err(id, ENOSPC, "descriptor quota exceeded");
        }
        if self.devices.len() >= MAX_DEVICES {
            return Reply::err(id, ENOSPC, "device quota exceeded");
        }
        if (desc.uinput && fds.len() != 1) || (!desc.uinput && !fds.is_empty()) {
            return Reply::err(id, EPROTO, "unexpected fd count");
        }
        // Dynamic ids must stay below PERSIST_ID_BASE so their devnum never
        // collides with the fixed persistent range.
        if self.next_device_id >= PERSIST_ID_BASE {
            return Reply::err(id, ENOSPC, "device id space exhausted");
        }
        let device_id = self.next_device_id;
        let minor = dynamic_minor(device_id);
        if minor > (1u64 << 20) - 1 {
            return Reply::err(id, ENOSPC, "device number space exhausted");
        }
        self.next_device_id += 1;
        let node = 1000 + 2 * (device_id - 1);
        let out = DescOut {
            id: device_id,
            epoch: self.epoch.clone(),
            generation: 1,
            kind: desc.kind,
            name: desc.name,
            phys: desc.phys,
            uniq: desc.uniq,
            bustype: desc.bustype,
            vendor: desc.vendor,
            product: desc.product,
            version: desc.version,
            keys: desc.keys,
            abs: desc.abs,
            rel: desc.rel,
            msc: desc.msc,
            props: desc.props,
            ff: desc.ff,
            joy_buttons: desc.joy_buttons,
            joy_axes: desc.joy_axes,
            ff_effects_max: desc.ff_effects_max,
            event_node: format!("/dev/input/event{}", node),
            js_node: Some(format!("/dev/input/js{}", node)),
            input_sysname: format!("input{}", node),
            event_devnum: Devnum { major: 13, minor },
            js_devnum: Some(Devnum { major: 13, minor: minor + 1 }),
            hidraw_node: None,
            hidraw_sysname: None,
            hid_sysname: None,
            hidraw_devnum: None,
        };
        let mut abs_values = BTreeMap::new();
        for a in &out.abs {
            abs_values.insert(a.code, a.initial);
        }
        self.descriptor_bytes += encoded.len();
        self.revision += 1;
        let rev = self.revision;
        self.devices.insert(
            device_id,
            Device {
                desc: out.clone(),
                producer: conn_id,
                uinput: desc.uinput,
                uinput_chan: if desc.uinput { fds.drain(..).next() } else { None },
                next_request_id: 1,
                pending: BTreeMap::new(),
                effects: BTreeMap::new(),
                gain: 65535,
                playing: BTreeMap::new(),
                live: true,
                keys_down: BTreeSet::new(),
                abs_values,
                frame_seq: 0,
                handles: Vec::new(),
                bucket: TokenBucket::new(),
                mt_current: 0,
                mt_num_slots: 0,
                mt_values: BTreeMap::new(),
                mt_emitted: 0,
            },
        );
        if let Some(c) = self.conns.get_mut(&conn_id) {
            c.owned.push(device_id);
        }
        self.notify_add(device_id, rev);
        Reply::ok(
            id,
            json!({"device_id": device_id, "event_node": out.event_node, "js_node": out.js_node}),
        )
    }

    fn op_create_profile(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let profile = get(value, "profile").and_then(|v| v.as_str()).unwrap_or("");
        if profile != "xbox360-compatible-v1" {
            return Reply::err(id, ENOTSUP, "unknown profile");
        }
        let desc = xbox360_profile();
        let inner = json!({"descriptor": desc});
        self.op_create(conn_id, id, &inner, Vec::new())
    }

    // ---- P5 stage-1 persistent logical devices ----

    fn persist_descriptor_json(&self, id: u32) -> Option<Value> {
        self.persistent.get(&id).map(|d| serde_json::to_value(&d.desc).unwrap())
    }

    fn op_persist_create(&mut self, _conn_id: u64, id: u32, value: &Value) -> Reply {
        let profile = get(value, "profile").and_then(|v| v.as_str()).unwrap_or("");
        let desc = match persist_profile(profile) {
            Some(d) => d,
            None => return Reply::err(id, ENOTSUP, "unknown persistent profile"),
        };
        // One persistent device per kind (fixed path is unique per kind).
        if self.persistent.values().any(|d| d.profile == profile) {
            return Reply::err(id, EEXIST, "persistent device already exists");
        }
        if self.persistent.len() >= MAX_PERSISTENT {
            return Reply::err(id, ENOSPC, "persistent device quota exceeded");
        }
        let path = match profile {
            PROFILE_KEYBOARD => PATH_KEYBOARD,
            PROFILE_MOUSE_REL => PATH_MOUSE_REL,
            PROFILE_MOUSE_ABS => PATH_MOUSE_ABS,
            PROFILE_GAMEPAD0 => PATH_GAMEPAD0,
            _ => return Reply::err(id, ENOTSUP, "unknown persistent profile"),
        };
        let pid = self.next_persist_id;
        self.next_persist_id += 1;
        // Fixed devnum per kind (independent of creation order) so the fixed
        // path identity never changes.  Range is above all dynamic minors.
        let minor = persist_minor(profile);
        let out = DescOut {
            id: pid,
            epoch: self.epoch.clone(),
            generation: 1,
            kind: desc.kind,
            name: desc.name,
            phys: desc.phys,
            uniq: desc.uniq,
            bustype: desc.bustype,
            vendor: desc.vendor,
            product: desc.product,
            version: desc.version,
            keys: desc.keys,
            abs: desc.abs,
            rel: desc.rel,
            msc: desc.msc,
            props: desc.props,
            ff: desc.ff,
            joy_buttons: desc.joy_buttons,
            joy_axes: desc.joy_axes,
            ff_effects_max: desc.ff_effects_max,
            event_node: path.to_string(),
            js_node: None,
            input_sysname: format!("input{}", minor),
            event_devnum: Devnum { major: 13, minor },
            js_devnum: None,
            hidraw_node: None,
            hidraw_sysname: None,
            hid_sysname: None,
            hidraw_devnum: None,
        };
        let mut abs_values = BTreeMap::new();
        for a in &out.abs {
            abs_values.insert(a.code, a.initial);
        }
        self.revision += 1;
        self.persistent.insert(
            pid,
            PersistentDevice {
                desc: out.clone(),
                profile: profile.to_string(),
                path: path.to_string(),
                multi_producer: value.get("multi_producer").and_then(|v| v.as_bool()).unwrap_or(false),
                producers: BTreeMap::new(),
                ff_effects: BTreeMap::new(),
                ff_pending: BTreeMap::new(),
                ff_playing: BTreeMap::new(),
                ff_next_request_id: 0,
                ff_gain: 65535,
                keys_down: BTreeSet::new(),
                abs_values,
                frame_seq: 0,
                handles: Vec::new(),
                bucket: TokenBucket::new(),
                mt_current: 0,
                mt_num_slots: 0,
                mt_values: BTreeMap::new(),
            },
        );
        Reply::ok(
            id,
            json!({"device_id": pid, "path": path, "descriptor": serde_json::to_value(&out).unwrap()}),
        )
    }

    fn op_persist_list(&self, id: u32) -> Reply {
        let devices: Vec<Value> = self
            .persistent
            .values()
            .map(|d| serde_json::to_value(&d.desc).unwrap())
            .collect();
        Reply::ok(id, json!({"devices": devices, "revision": self.revision_string()}))
    }

    // Verify a producer-declared descriptor is compatible with the stored
    // persistent device.  This is a structural check on kind + capabilities
    // (NOT the name string): the declared set must be a subset of the stored
    // set, and every declared ABS axis must match the stored range exactly.
    // Any mismatch is rejected (no silent conversion).
    fn persist_capabilities_match(stored: &DescOut, declared: &DescIn) -> bool {
        if stored.kind != declared.kind {
            return false;
        }
        if declared.ff_effects_max > stored.ff_effects_max {
            return false;
        }
        let subset = |have: &[u16], want: &[u16]| want.iter().all(|w| have.contains(w));
        if !subset(&stored.keys, &declared.keys)
            || !subset(&stored.rel, &declared.rel)
            || !subset(&stored.msc, &declared.msc)
            || !subset(&stored.props, &declared.props)
            || !subset(&stored.ff, &declared.ff)
        {
            return false;
        }
        // Every declared ABS axis must exist with an identical range.
        for d in &declared.abs {
            match stored.abs.iter().find(|s| s.code == d.code) {
                Some(s) => {
                    if s.min != d.min
                        || s.max != d.max
                        || s.fuzz != d.fuzz
                        || s.flat != d.flat
                        || s.resolution != d.resolution
                    {
                        return false;
                    }
                }
                None => return false,
            }
        }
        true
    }

    fn op_persist_attach(&mut self, conn_id: u64, id: u32, value: &Value, mut fds: Vec<OwnedFd>) -> Reply {
        let profile = get(value, "profile").and_then(|v| v.as_str()).unwrap_or("");
        // Resolve the persistent device by its canonical profile.
        let pid = match self.persistent.values().find(|d| d.profile == profile) {
            Some(d) => d.desc.id,
            None => return Reply::err(id, ENOENT, "no such persistent device"),
        };
        // Verify the producer-declared capabilities against the stored device.
        let declared: DescIn = match get(value, "descriptor").cloned().map(serde_json::from_value).transpose() {
            Ok(Some(d)) => d,
            _ => return Reply::err(id, EPROTO, "missing or invalid descriptor"),
        };
        let stored_kind = self.persistent[&pid].desc.kind;
        let matches = Self::persist_capabilities_match(&self.persistent[&pid].desc, &declared);
        if !matches {
            // Kind mismatch is reported distinctly from other capability drift.
            if stored_kind != declared.kind {
                return Reply::err(id, ENOTSUP, "device kind mismatch");
            }
            return Reply::err(id, ENOTSUP, "capability mismatch");
        }
        let pd = self.persistent.get_mut(&pid).unwrap();
        if pd.producers.contains_key(&conn_id) {
            return Reply::err(id, EBUSY, "producer already attached");
        }
        if !pd.multi_producer && !pd.producers.is_empty() {
            return Reply::err(id, EBUSY, "producer already attached");
        }
        pd.producers.insert(conn_id, ProducerLease { keys: BTreeSet::new(), token_fd: fds.into_iter().next() });
        let path = pd.path.clone();
        Reply::ok(id, json!({"device_id": pid, "path": path}))
    }

    fn op_persist_detach(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let profile = get(value, "profile").and_then(|v| v.as_str()).unwrap_or("");
        let pid = match self.persistent.values().find(|d| d.profile == profile) {
            Some(d) => d.desc.id,
            None => return Reply::err(id, ENOENT, "no such persistent device"),
        };
        {
            let pd = self.persistent.get(&pid).unwrap();
            if !pd.producers.contains_key(&conn_id) {
                return Reply::err(id, EACCES, "producer not attached");
            }
        }
        self.persistent_remove_producer(pid, conn_id);
        Reply::ok(id, json!({}))
    }

    // Submit a frame to a persistent device.  Returns Some(Reply) when the
    // device_id refers to a persistent device, None for dynamic devices.
    fn op_submit_persistent(&mut self, conn_id: u64, id: u32, device_id: u32, parsed: Vec<(u16, u16, i32)>) -> Option<Reply> {
        let pd = self.persistent.get(&device_id)?;
        if !pd.producers.contains_key(&conn_id) {
            return Some(Reply::err(id, EACCES, "device not leased by connection"));
        }
        for (t, c, v) in &parsed {
            match *t {
                EV_KEY => {
                    if *v != 0 && *v != 1 && *v != 2 {
                        return Some(Reply::err(id, EINVAL, "EV_KEY value must be 0, 1 or 2"));
                    }
                    if !pd.desc.keys.contains(c) {
                        return Some(Reply::err(id, EINVAL, "key not advertised"));
                    }
                }
                EV_REL => {
                    if !pd.desc.rel.contains(c) {
                        return Some(Reply::err(id, EINVAL, "rel axis not advertised"));
                    }
                }
                EV_ABS => {
                    let abs = pd.desc.abs.iter().find(|a| a.code == *c);
                    match abs {
                        Some(a) if *v >= a.min && *v <= a.max => {}
                        _ => return Some(Reply::err(id, EINVAL, "abs out of range")),
                    }
                }
                EV_MSC => {
                    if !pd.desc.msc.contains(c) {
                        return Some(Reply::err(id, EINVAL, "msc code not advertised"));
                    }
                }
                _ => return Some(Reply::err(id, ENOTSUP, "event type not supported")),
            }
        }
        let pd = self.persistent.get_mut(&device_id).unwrap();
        if !pd.bucket.take(parsed.len() as u32) {
            return Some(Reply::err(id, EAGAIN, "rate limit exceeded"));
        }
        pd.frame_seq += 1;
        let ts = monotonic_ns();
        let deliver = pd.key_transition_mask(conn_id, &parsed);
        let mut packets: Vec<Vec<u8>> = Vec::new();
        for (i, &(t, c, v)) in parsed.iter().enumerate() {
            if t == EV_KEY && !deliver[i] {
                continue; // duplicate press / redundant release / auto-repeat
            }
            if t == EV_ABS {
                pd.abs_values.insert(c, v);
                track_mt_event(&mut pd.mt_current, &mut pd.mt_num_slots, &mut pd.mt_values, t, c, v);
            }
            packets.push(encode_event(ts, t, c, v));
        }
        if !packets.is_empty() {
            packets.push(encode_event(ts, EV_SYN, SYN_REPORT, 0));
            let handles = pd.handles.clone();
            for handle_id in handles {
                self.fanout(handle_id, &packets);
            }
        }
        Some(Reply::ok(id, json!({})))
    }

    fn op_submit(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = match as_u32(get(value, "device_id")) {
            Some(d) => d,
            None => return Reply::err(id, EPROTO, "missing device_id"),
        };
        let events = match get(value, "events").and_then(|v| v.as_array()) {
            Some(e) => e,
            None => return Reply::err(id, EPROTO, "missing events"),
        };
        if events.is_empty() || events.len() > MAX_EVENTS_PER_FRAME {
            return Reply::err(id, EINVAL, "event count out of range");
        }
        let mut parsed: Vec<(u16, u16, i32)> = Vec::with_capacity(events.len());
        for e in events {
            let arr = match e.as_array() {
                Some(a) if a.len() == 3 => a,
                _ => return Reply::err(id, EPROTO, "malformed event"),
            };
            let t = arr[0].as_u64().unwrap_or(0);
            let c = arr[1].as_u64().unwrap_or(0);
            let v = arr[2].as_i64().unwrap_or(0);
            if t > u16::MAX as u64 || c > u16::MAX as u64 || v < i32::MIN as i64 || v > i32::MAX as i64 {
                return Reply::err(id, EINVAL, "event field out of range");
            }
            parsed.push((t as u16, c as u16, v as i32));
        }
        // Persistent logical device (P5): lease-checked inside.  Persistent
        // ids are in a distinct high range, so dynamic ids fall through.
        if device_id >= PERSIST_ID_BASE {
            if let Some(reply) = self.op_submit_persistent(conn_id, id, device_id, parsed.clone()) {
                return reply;
            }
            return Reply::err(id, ENOENT, "device removed");
        }
        let owned = self.conns.get(&conn_id).map(|c| c.owned.contains(&device_id)).unwrap_or(false);
        if !owned {
            return Reply::err(id, EACCES, "device not owned by connection");
        }
        // Validate the whole frame before mutating state.
        let device = match self.devices.get(&device_id) {
            Some(d) => d,
            None => return Reply::err(id, ENOENT, "device removed"),
        };
        for (t, c, v) in &parsed {
            match *t {
                EV_KEY => {
                    if *v != 0 && *v != 1 {
                        return Reply::err(id, EINVAL, "EV_KEY value must be 0 or 1");
                    }
                    if !device.desc.keys.contains(c) {
                        return Reply::err(id, EINVAL, "key not advertised");
                    }
                }
                EV_REL => {
                    if !device.desc.rel.contains(c) {
                        return Reply::err(id, EINVAL, "rel axis not advertised");
                    }
                }
                EV_ABS => {
                    let abs = device.desc.abs.iter().find(|a| a.code == *c);
                    match abs {
                        Some(a) if *v >= a.min && *v <= a.max => {}
                        _ => return Reply::err(id, EINVAL, "abs out of range"),
                    }
                }
                EV_MSC => {
                    if !device.desc.msc.contains(c) {
                        return Reply::err(id, EINVAL, "msc code not advertised");
                    }
                }
                _ => return Reply::err(id, ENOTSUP, "event type not supported"),
            }
        }
        let device = self.devices.get_mut(&device_id).unwrap();
        if !device.bucket.take(parsed.len() as u32) {
            return Reply::err(id, EAGAIN, "rate limit exceeded");
        }
        device.frame_seq += 1;
        let ts = monotonic_ns();
        // Dynamic devices (gamepad/FF) keep P4 semantics for backward
        // compatibility: every EV_KEY value=0/1 is delivered and value=2 is
        // rejected.  The stage-4 transition logic (duplicate suppression,
        // value=2 auto-repeat) applies only to persistent logical devices.
        let mut packets: Vec<Vec<u8>> = Vec::new();
        for (t, c, v) in parsed {
            match t {
                EV_KEY => {
                    if v == 1 {
                        device.keys_down.insert(c);
                    } else {
                        device.keys_down.remove(&c);
                    }
                }
                EV_ABS => {
                    device.abs_values.insert(c, v);
                    track_mt_event(&mut device.mt_current, &mut device.mt_num_slots, &mut device.mt_values, t, c, v);
                }
                _ => {}
            }
            packets.push(encode_event(ts, t, c, v));
        }
        packets.push(encode_event(ts, EV_SYN, SYN_REPORT, 0));
        let handles = device.handles.clone();
        for handle_id in handles {
            self.fanout(handle_id, &packets);
        }
        Reply::ok(id, json!({}))
    }

    fn op_destroy(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = match as_u32(get(value, "device_id")) {
            Some(d) => d,
            None => return Reply::err(id, EPROTO, "missing device_id"),
        };
        let owned = self.conns.get(&conn_id).map(|c| c.owned.contains(&device_id)).unwrap_or(false);
        if !owned {
            return Reply::err(id, EACCES, "device not owned by connection");
        }
        if !self.devices.contains_key(&device_id) {
            return Reply::err(id, ENOENT, "device removed");
        }
        self.destroy_device(device_id);
        Reply::ok(id, json!({}))
    }

    fn destroy_device(&mut self, device_id: u32) {
        // Switch Pro: stop any active rumble before the device disappears.
        if self.uhid_device_session.contains_key(&device_id) {
            self.push_uhid_rumble(device_id, 0, 0);
        }
        if let Some(mut device) = self.devices.remove(&device_id) {
            let pending = std::mem::take(&mut device.pending);
            for (_, p) in pending {
                let mut g = p.done.0.lock().unwrap();
                *g = Some((-19, None));
                p.done.1.notify_one();
            }
            self.descriptor_bytes = self.descriptor_bytes.saturating_sub(serde_json::to_vec(&device.desc).map(|v| v.len()).unwrap_or(0));
            let rev = {
                self.revision += 1;
                self.revision
            };
            let handles = device.handles.clone();
            for handle_id in handles {
                self.close_handle(handle_id);
            }
            self.notify_remove(device_id, &device.desc, rev);
        }
    }

    fn op_list(&self, id: u32) -> Reply {
        let devices: Vec<Value> = self
            .devices
            .values()
            .map(|d| serde_json::to_value(&d.desc).unwrap())
            .collect();
        Reply::ok(id, json!({"devices": devices, "revision": self.revision_string()}))
    }

    fn op_describe(&self, id: u32, value: &Value) -> Reply {
        let device_id = match as_u32(get(value, "device_id")) {
            Some(d) => d,
            None => return Reply::err(id, EPROTO, "missing device_id"),
        };
        match self.descriptor_json(device_id) {
            Some(d) => Reply::ok(id, json!({"descriptor": d})),
            None => Reply::err(id, ENOENT, "device removed"),
        }
    }

    // Create a reader handle (socketpair + writer thread) for a device.
    fn open_handle(&mut self, conn_id: u64, device_id: u32, persistent: bool, joydev: bool) -> Option<(u32, RawFd)> {
        let (reader_fd, writer) = socketpair_seqpacket()?;
        let q = Queue::new();
        let sndbuf: libc::c_int = 4096;
        unsafe {
            libc::setsockopt(
                writer,
                libc::SOL_SOCKET,
                libc::SO_SNDBUF,
                &sndbuf as *const libc::c_int as *const libc::c_void,
                std::mem::size_of::<libc::c_int>() as libc::socklen_t,
            );
        }
        let handle_id = self.next_handle_id;
        self.next_handle_id += 1;
        let writer_stream = unsafe { UnixStream::from_raw_fd(writer) };
        let q2 = Arc::clone(&q);
        std::thread::spawn(move || {
            let mut s = writer_stream;
            loop {
                let packet = {
                    let mut g = q2.inner.lock().unwrap();
                    while g.is_empty() && !q2.closed.load(Ordering::SeqCst) {
                        g = q2.cv.wait(g).unwrap();
                    }
                    if g.is_empty() {
                        break;
                    }
                    g.pop_front()
                };
                if let Some(packet) = packet {
                    if s.write_all(&packet).is_err() {
                        q2.close();
                        break;
                    }
                }
            }
        });
        self.handles.insert(
            handle_id,
            Handle { id: handle_id, device_id, persistent, conn_id, joydev, q: Arc::clone(&q) },
        );
        if persistent {
            if let Some(d) = self.persistent.get_mut(&device_id) {
                d.handles.push(handle_id);
            }
        } else if let Some(d) = self.devices.get_mut(&device_id) {
            d.handles.push(handle_id);
        }
        if let Some(c) = self.conns.get_mut(&conn_id) {
            c.handles.push(handle_id);
        }
        if joydev {
            let init = joydev_init_burst(self.devices.get(&device_id).unwrap());
            let h = self.handles.get(&handle_id).unwrap();
            h.q.push(&init);
        }
        Some((handle_id, reader_fd))
    }

    fn op_uhid_open(&mut self, conn_id: u64, id: u32, mut fds: Vec<OwnedFd>) -> Reply {
        if fds.len() != 1 {
            return Reply::err(id, EINVAL, "expected exactly one uhid peer fd");
        }
        let peer = fds.swap_remove(0);
        let raw = peer.as_raw_fd();
        // Validate the received SCM_RIGHTS descriptor is a connected AF_UNIX
        // SOCK_SEQPACKET socket (the uhid event channel), not an arbitrary fd.
        let mut st: libc::stat = unsafe { std::mem::zeroed() };
        if unsafe { libc::fstat(raw, &mut st) } != 0 || (st.st_mode & libc::S_IFMT) != libc::S_IFSOCK {
            return Reply::err(id, EINVAL, "uhid peer fd is not a socket");
        }
        let mut ty: libc::c_int = 0;
        let mut tl = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
        if unsafe { libc::getsockopt(raw, libc::SOL_SOCKET, libc::SO_TYPE, &mut ty as *mut _ as *mut _, &mut tl) } != 0
            || ty != libc::SOCK_SEQPACKET
        {
            return Reply::err(id, EINVAL, "uhid peer is not SOCK_SEQPACKET");
        }
        let mut dom: libc::c_int = 0;
        let mut dl = std::mem::size_of::<libc::c_int>() as libc::socklen_t;
        if unsafe { libc::getsockopt(raw, libc::SOL_SOCKET, libc::SO_DOMAIN, &mut dom as *mut _ as *mut _, &mut dl) } != 0
            || dom != libc::AF_UNIX
        {
            return Reply::err(id, EINVAL, "uhid peer is not AF_UNIX");
        }
        let mut ss: libc::sockaddr_storage = unsafe { std::mem::zeroed() };
        let mut sl = std::mem::size_of::<libc::sockaddr_storage>() as libc::socklen_t;
        if unsafe { libc::getpeername(raw, &mut ss as *mut _ as *mut libc::sockaddr, &mut sl) } != 0 {
            return Reply::err(id, 107 /* ENOTCONN */, "uhid peer is not connected");
        }
        match self.uhid.open(conn_id, peer) {
            Ok(sid) => {
                if !self.uhid.spawn_worker(sid) {
                    self.uhid.close(conn_id, sid);
                    return Reply::err(id, EIO, "uhid worker spawn failed");
                }
                Reply::ok(id, json!({"session_id": sid}))
            }
            Err(e) => Reply::err(id, e, "uhid session limit"),
        }
    }

    fn op_uhid_write(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let sid = as_u32(get(value, "session_id")).unwrap_or(u32::MAX);
        let ty = as_u32(get(value, "type")).unwrap_or(u32::MAX);
        let hex = get(value, "payload").and_then(|v| v.as_str()).unwrap_or("");
        let mut payload = Vec::with_capacity(hex.len() / 2);
        let hb = hex.as_bytes();
        let mut i = 0;
        while i + 1 < hb.len() {
            let hi = (hb[i] as char).to_digit(16);
            let lo = (hb[i + 1] as char).to_digit(16);
            if hi.is_none() || lo.is_none() {
                return Reply::err(id, EINVAL, "bad hex payload");
            }
            payload.push(((hi.unwrap() << 4) | lo.unwrap()) as u8);
            i += 2;
        }
        if ty == uhid::UHID_GET_REPORT_REPLY || ty == uhid::UHID_SET_REPORT_REPLY {
            let owned = self.uhid.map.get(&sid).map(|x| x.owner == conn_id).unwrap_or(false);
            if !owned {
                return Reply::err(id, EBADF, "unknown session");
            }
            if payload.len() < 6 {
                return Reply::err(id, EINVAL, "short report reply");
            }
            let rid = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]);
            let rerr = u16::from_le_bytes([payload[4], payload[5]]);
            let mut data: Vec<u8> = Vec::new();
            if ty == uhid::UHID_GET_REPORT_REPLY && payload.len() >= 8 {
                let size = u16::from_le_bytes([payload[6], payload[7]]) as usize;
                let take = size.min(payload.len() - 8).min(4096);
                data = payload[8..8 + take].to_vec();
            }
            self.complete_report(sid, rid, ty == uhid::UHID_GET_REPORT_REPLY, rerr, data);
            return Reply::ok(id, json!({}));
        }
        let rc = self.uhid.write(conn_id, sid, ty, &payload);
        if rc != 0 {
            return Reply::err(id, rc as i32, "uhid write failed");
        }
        // P10 3d/3e: post-process Switch Pro traffic (no profile logic in C).
        match ty {
            uhid::UHID_CREATE2 => {
                if let Some((g, s)) = self.create_switch_pro_devices(sid, &payload) {
                    self.uhid_devices.insert(sid, UhidSessionDevices { kind: UhidKind::SwitchPro, devices: vec![g, s] });
                    self.register_hidraw(sid, g, &payload);
                    self.uhid_device_session.insert(g, sid);
                    self.uhid_device_session.insert(s, sid);
                    // Stage 3e: Initializing -> send 0x01 subcommands, record
                    // pending replies with a 2 s deadline (bounded).
                    let now = monotonic_ms();
                    let mut pend = VecDeque::new();
                    let mut queued = true;
                    for out in switch_pro_init_outputs() {
                        if let Some(ev) = uhid::serialize_output(&out) {
                            if !self.uhid.push_output(sid, &ev) {
                                queued = false; // init queue registration failed
                            }
                        } else {
                            queued = false;
                        }
                        pend.push_back((out[10], now + 2000));
                    }
                    if !queued {
                        // Could not queue the init sequence: fail this session.
                        self.uhid_init_pending.remove(&sid);
                        self.fail_switch_pro_session(sid);
                    } else {
                        self.uhid_init_pending.insert(sid, pend);
                        self.uhid_init_state.insert(sid, 0); // Initializing
                    }
                } else if let Some((kind, devices)) = self.create_ps_devices(sid, &payload) {
                    for &did in &devices {
                        self.uhid_device_session.insert(did, sid);
                    }
                    let primary = devices.first().copied();
                    self.uhid_devices.insert(sid, UhidSessionDevices { kind: UhidKind::Ps(kind), devices });
                    self.uhid_ps_sessions.insert(sid, playstation::PsSession::default());
                    if let Some(g) = primary {
                        self.register_hidraw(sid, g, &payload);
                    }
                }
            }
            uhid::UHID_INPUT2 => {
                if payload.len() >= 2 {
                    let size = u16::from_le_bytes([payload[0], payload[1]]) as usize;
                    if size > 0 && payload.len() >= 2 + size {
                        let report = &payload[2..2 + size];
                        self.hidraw_fanout_raw(sid, report);
                        if report[0] == 0x21 {
                            if report.len() >= 15 {
                                let sub = report[14];
                                let ack = report[13] & 0x80 != 0;
                                let now = monotonic_ms();
                                let step = match self.uhid_init_pending.get_mut(&sid) {
                                    Some(q) => init_on_reply(q, sub, ack, now),
                                    None => InitStep::None,
                                };
                                match step {
                                    InitStep::Failed => self.fail_switch_pro_session(sid),
                                    InitStep::Ready => {
                                        self.uhid_init_state.insert(sid, 1);
                                    }
                                    InitStep::None => {}
                                }
                            }
                        } else {
                            let ps_parsed = match self.uhid_devices.get(&sid).map(|sess| sess.kind) {
                                Some(UhidKind::Ps(ps_kind)) => {
                                    let state = self.uhid_ps_sessions.entry(sid).or_default();
                                    playstation::parse_input(report, ps_kind, state)
                                }
                                _ => None,
                            };
                            if let Some(parsed) = ps_parsed {
                                if let Some(sess) = self.uhid_devices.get(&sid) {
                                    let devs = sess.devices.clone();
                                    if !devs.is_empty() {
                                        self.submit_internal(devs[0], parsed.gamepad);
                                    }
                                    if devs.len() > 1 {
                                        self.submit_internal(devs[1], parsed.motion);
                                    }
                                    if devs.len() > 2 {
                                        self.submit_internal(devs[2], parsed.touchpad);
                                    }
                                }
                            } else if self.uhid_init_state.get(&sid) == Some(&1) {
                                // Only deliver normal input once initialization is Ready.
                                if let Some(sess) = self.uhid_devices.get(&sid) {
                                    if sess.kind == UhidKind::SwitchPro && sess.devices.len() >= 2 {
                                        let (g, s) = (sess.devices[0], sess.devices[1]);
                                        self.submit_switch_pro_report(g, s, report);
                                    }
                                }
                            }
                        }
                    }
                }
            }
            uhid::UHID_DESTROY => {
                self.fail_switch_pro_session(sid);
            }
            _ => {}
        }
        Reply::ok(id, json!({}))
    }

    /// Tear down a Switch Pro session's devices and init state (failure/DESTROY).
    /// P16b: register the hidraw ledger for a freshly created UHID session
    /// (from its CREATE2 payload) and annotate the primary device's
    /// descriptor with the synthesized hidraw node.
    fn register_hidraw(&mut self, sid: u32, gamepad_did: u32, payload: &[u8]) {
        if payload.len() < 276 || self.hidraw_by_sid.contains_key(&sid) {
            return;
        }
        let rd_size = u16::from_le_bytes([payload[256], payload[257]]) as usize;
        if rd_size == 0 || payload.len() < 276 + rd_size {
            return;
        }
        let cstr = |b: &[u8]| -> String {
            let end = b.iter().position(|&c| c == 0).unwrap_or(b.len());
            String::from_utf8_lossy(&b[..end]).to_string()
        };
        let bustype = u16::from_le_bytes([payload[258], payload[259]]);
        let vendor = u32::from_le_bytes([payload[260], payload[261], payload[262], payload[263]]) as u16;
        let product = u32::from_le_bytes([payload[264], payload[265], payload[266], payload[267]]) as u16;
        let version = u32::from_le_bytes([payload[268], payload[269], payload[270], payload[271]]) as u16;
        let mut minor = 1000u32;
        while self.hidraw_ledgers.contains_key(&minor) {
            minor += 1;
            if minor > 2000 {
                return;
            }
        }
        let hid_sysname = format!("{:04X}:{:04X}:{:04X}.{:04X}", bustype, vendor, product, sid);
        let ledger = HidrawLedger {
            minor,
            sid,
            device_id: gamepad_did,
            rd: payload[276..276 + rd_size].to_vec(),
            bustype,
            vendor,
            product,
            version,
            name: cstr(&payload[0..128]),
            phys: cstr(&payload[128..192]),
            uniq: cstr(&payload[192..256]),
        };
        self.hidraw_ledgers.insert(minor, ledger);
        self.hidraw_by_sid.insert(sid, minor);
        if let Some(dev) = self.devices.get_mut(&gamepad_did) {
            if dev.desc.phys.is_none() {
                if let Some(l) = self.hidraw_ledgers.get(&minor) {
                    if !l.phys.is_empty() {
                        dev.desc.phys = Some(l.phys.clone());
                    }
                }
            }
            dev.desc.hidraw_node = Some(format!("/dev/hidraw{}", minor));
            dev.desc.hidraw_sysname = Some(format!("hidraw{}", minor));
            dev.desc.hid_sysname = Some(hid_sysname);
            dev.desc.hidraw_devnum = Some(Devnum { major: 511, minor: minor as u64 });
        }
    }

    /// Fan one raw input report out to all hidraw handles of the session
    /// (kernel hidraw_report_event: per-open ring, drop newest when full).
    fn hidraw_fanout_raw(&self, sid: u32, report: &[u8]) {
        for h in self.hidraw_handles.values() {
            if h.sid == sid {
                h.q.push_raw(report);
            }
        }
    }

    /// Wake all pending feature waiters of a session with `errno` and drop
    /// the per-session queue (device gone / session teardown).
    fn wake_session_reports(&mut self, sid: u32, errno: i32) {
        if let Some(mut sr) = self.report_pending.remove(&sid) {
            while let Some(pr) = sr.queue.pop_front() {
                let mut g = pr.waiter.0.lock().unwrap();
                if g.is_none() {
                    *g = Some((errno, Vec::new()));
                }
                pr.waiter.1.notify_all();
            }
        }
    }

    /// Close all hidraw handles of a session and drop its ledger.
    fn teardown_hidraw_session(&mut self, sid: u32) {
        self.wake_session_reports(sid, ENODEV);
        let ids: Vec<u32> = self.hidraw_handles.values().filter(|h| h.sid == sid).map(|h| h.id).collect();
        for hid in ids {
            self.close_hidraw_handle(hid);
        }
        if let Some(minor) = self.hidraw_by_sid.remove(&sid) {
            self.hidraw_ledgers.remove(&minor);
        }
    }

    fn close_hidraw_handle(&mut self, handle_id: u32) {
        if let Some(mut h) = self.hidraw_handles.remove(&handle_id) {
            h.q.close();
            if let Some(wfd) = h.writer_fd.take() {
                unsafe { libc::shutdown(wfd.as_raw_fd(), libc::SHUT_RDWR) };
            }
            if let Some(t) = h.worker.take() {
                let _ = t.join();
            }
        }
    }

    fn fail_switch_pro_session(&mut self, sid: u32) {
        self.teardown_hidraw_session(sid);
        if let Some(sess) = self.uhid_devices.remove(&sid) {
            let was_switch = sess.kind == UhidKind::SwitchPro;
            // Stop delivery (UHID_OUTPUT) BEFORE removing the mapping,
            // so destroy_device can still route the stop to the session.
            for did in sess.devices {
                self.destroy_device(did);
                self.uhid_device_session.remove(&did);
            }
            if was_switch {
                self.uhid_init_state.insert(sid, 2); // Failed
            }
        }
        self.uhid_ps_sessions.remove(&sid);
        self.uhid_init_pending.remove(&sid);
    }

    fn op_hidraw_open(&mut self, conn_id: u64, id: u32, minor: u32) -> Reply {
        let (sid, device_id) = match self.hidraw_ledgers.get(&minor) {
            Some(l) => (l.sid, l.device_id),
            None => return Reply::err(id, ENOENT, "no such hidraw device"),
        };
        if self.handles.len() + self.hidraw_handles.len() >= MAX_CONNS * MAX_READERS_PER_DEVICE {
            return Reply::err(id, ENOSPC, "handle quota exceeded");
        }
        let (reader_fd, writer_fd) = match socketpair_seqpacket() {
            Some(v) => v,
            None => return Reply::err(id, ENOSPC, "fd exhaustion"),
        };
        let writer_stream = unsafe { UnixStream::from_raw_fd(writer_fd) };
        let shutdown_fd = writer_stream.try_clone().ok().map(|s| OwnedFd::from(s));
        let q = HidQueue::new();
        let q2 = Arc::clone(&q);
        let worker = std::thread::spawn(move || {
            let mut s = writer_stream;
            loop {
                let packet = {
                    let mut g = q2.inner.lock().unwrap();
                    while g.is_empty() && !q2.closed.load(Ordering::SeqCst) {
                        g = q2.cv.wait(g).unwrap();
                    }
                    if g.is_empty() {
                        break;
                    }
                    g.pop_front()
                };
                if let Some(packet) = packet {
                    if s.write_all(&packet).is_err() {
                        q2.close();
                        break;
                    }
                }
            }
        });
        let handle_id = self.next_handle_id;
        self.next_handle_id += 1;
        self.hidraw_handles.insert(handle_id, HidHandle {
            id: handle_id,
            conn_id,
            sid,
            minor,
            q,
            writer_fd: shutdown_fd,
            worker: Some(worker),
        });
        let desc = self.descriptor_json(device_id).unwrap_or_else(|| json!({}));
        let mut reply = Reply::ok(id, json!({"handle_id": handle_id, "descriptor": desc}));
        reply.fds.push(reader_fd);
        reply
    }

    fn hidraw_handle_owned(&self, conn_id: u64, value: &Value) -> Result<u32, i32> {
        let handle_id = as_u32(get(value, "handle_id")).ok_or(EPROTO)?;
        match self.hidraw_handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => Ok(handle_id),
            _ => Err(EBADF),
        }
    }

    fn op_hidraw_write(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = match self.hidraw_handle_owned(conn_id, value) {
            Ok(h) => h,
            Err(e) => return Reply::err(id, e, "unknown hidraw handle"),
        };
        let hex = get(value, "data_hex").and_then(|v| v.as_str()).unwrap_or("");
        let mut data = Vec::with_capacity(hex.len() / 2);
        let hb = hex.as_bytes();
        let mut i = 0;
        while i + 1 < hb.len() {
            match ((hb[i] as char).to_digit(16), (hb[i + 1] as char).to_digit(16)) {
                (Some(h), Some(l)) => data.push(((h << 4) | l) as u8),
                _ => return Reply::err(id, EINVAL, "bad hex data"),
            }
            i += 2;
        }
        let sid = self.hidraw_handles[&handle_id].sid;
        if !self.uhid.map.contains_key(&sid) {
            return Reply::err(id, ENODEV, "device removed");
        }
        if data.len() > 4096 {
            return Reply::err(id, EINVAL, "output report too large");
        }
        match uhid::serialize_output(&data) {
            Some(ev) if self.uhid.push_output(sid, &ev) => Reply::ok(id, json!({})),
            _ => Reply::err(id, ENODEV, "device removed"),
        }
    }

    fn op_hidraw_rdesc(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = match self.hidraw_handle_owned(conn_id, value) {
            Ok(h) => h,
            Err(e) => return Reply::err(id, e, "unknown hidraw handle"),
        };
        let minor = self.hidraw_handles[&handle_id].minor;
        match self.hidraw_ledgers.get(&minor) {
            Some(l) => {
                let hex: String = l.rd.iter().map(|b| format!("{:02x}", b)).collect();
                Reply::ok(id, json!({"size": l.rd.len(), "data_hex": hex}))
            }
            None => Reply::err(id, ENODEV, "device removed"),
        }
    }

    /// Send the head pending report of a session to the creator (if idle).
    fn pump_report_queue(&mut self, sid: u32) {
        let front = {
            let sr = match self.report_pending.get_mut(&sid) {
                Some(sr) => sr,
                None => return,
            };
            if sr.running.is_some() {
                return;
            }
            match sr.queue.front() {
                Some(pr) => (pr.id, pr.is_get, pr.rnum, pr.rtype, pr.data.clone()),
                None => return,
            }
        };
        let (rid, is_get, rnum, rtype, data) = front;
        let ev = if is_get {
            Some(uhid::serialize_get_report(rid, rnum, rtype))
        } else {
            uhid::serialize_set_report(rid, rnum, rtype, &data)
        };
        let sent = match ev {
            Some(ev) => self.uhid.push_output(sid, &ev),
            None => false,
        };
        if sent {
            if let Some(sr) = self.report_pending.get_mut(&sid) {
                sr.running = Some(rid);
            }
        } else {
            self.complete_report(sid, rid, is_get, 1, Vec::new());
        }
    }

    fn complete_report(&mut self, sid: u32, rid: u32, reply_is_get: bool, rerr: u16, data: Vec<u8>) {
        let waiter = {
            let sr = match self.report_pending.get_mut(&sid) {
                Some(sr) => sr,
                None => return,
            };
            if sr.running != Some(rid) {
                return; // stale or duplicate reply: reject
            }
            match sr.queue.front() {
                Some(pr) if pr.id == rid && pr.is_get == reply_is_get => pr.waiter.clone(),
                _ => return, // wrong kind / stale / duplicate reply: reject
            }
        };
        {
            let sr = self.report_pending.get_mut(&sid).unwrap();
            sr.queue.pop_front();
            sr.running = None;
        }
        {
            let mut g = waiter.0.lock().unwrap();
            if g.is_none() {
                *g = Some(if rerr != 0 { (EIO, Vec::new()) } else { (0, data) });
            }
        }
        waiter.1.notify_all();
        self.pump_report_queue(sid);
    }

    fn feature_expire(&mut self, sid: u32, rid: u32) {
        let mut removed_running = false;
        if let Some(sr) = self.report_pending.get_mut(&sid) {
            if sr.running == Some(rid) {
                removed_running = true;
                sr.running = None;
            }
            sr.queue.retain(|pr| pr.id != rid);
        }
        if removed_running {
            self.pump_report_queue(sid);
        }
    }

    fn op_feature(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = match self.hidraw_handle_owned(conn_id, value) {
            Ok(h) => h,
            Err(e) => return Reply::err(id, e, "unknown hidraw handle"),
        };
        let kind = get(value, "kind").and_then(|v| v.as_str()).unwrap_or("");
        let is_get = kind == "get";
        let is_set = kind == "set";
        if !is_get && !is_set {
            return Reply::err(id, EINVAL, "bad feature kind");
        }
        let rnum = as_u32(get(value, "rnum")).unwrap_or(u32::MAX);
        let rtype = as_u32(get(value, "rtype")).unwrap_or(u32::MAX);
        if rnum > 255 || rtype > 2 {
            return Reply::err(id, EINVAL, "bad report number/type");
        }
        // Translate HID report type (input=0, output=1, feature=2) to the
        // UHID wire enum (feature=0, output=1, input=2) per uhid.h/uhid.c
        // uhid_hid_raw_request(). Prior code passed hid values through,
        // which swaps FEATURE and INPUT on the wire.
        let rtype = match rtype {
            0 => uhid::UHID_INPUT_REPORT,
            1 => uhid::UHID_OUTPUT_REPORT,
            _ => uhid::UHID_FEATURE_REPORT,
        };
        let sid = self.hidraw_handles[&handle_id].sid;
        if !self.uhid.map.contains_key(&sid) || !self.hidraw_by_sid.contains_key(&sid) {
            return Reply::err(id, ENODEV, "device removed");
        }
        let mut data: Vec<u8> = Vec::new();
        if is_set {
            let hex = get(value, "data_hex").and_then(|v| v.as_str()).unwrap_or("");
            let hb = hex.as_bytes();
            let mut i = 0;
            while i + 1 < hb.len() {
                match ((hb[i] as char).to_digit(16), (hb[i + 1] as char).to_digit(16)) {
                    (Some(h), Some(l)) => data.push(((h << 4) | l) as u8),
                    _ => return Reply::err(id, EINVAL, "bad hex data"),
                }
                i += 2;
            }
            if data.len() > 4096 {
                return Reply::err(id, EINVAL, "feature data too large");
            }
        }
        let qlen = self.report_pending.entry(sid).or_default().queue.len();
        if qlen >= 16 {
            return Reply::err(id, ENOSPC, "feature queue full");
        }
        let mut rid = self.next_report_id;
        self.next_report_id = self.next_report_id.wrapping_add(1);
        if rid == 0 {
            rid = self.next_report_id;
            self.next_report_id = self.next_report_id.wrapping_add(1);
        }
        let waiter: Arc<(Mutex<Option<(i32, Vec<u8>)>>, Condvar)> = Arc::new((Mutex::new(None), Condvar::new()));
        self.report_pending.entry(sid).or_default().queue.push_back(PendingReport {
            id: rid, is_get, rnum: rnum as u8, rtype: rtype as u8, data, waiter: waiter.clone(),
        });
        self.pump_report_queue(sid);
        let mut reply = Reply::ok(id, json!({}));
        reply.wait_report = Some(waiter);
        reply.wait_sid = Some(sid);
        reply.wait_report_id = rid;
        reply
    }

    fn op_uhid_close(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let sid = as_u32(get(value, "session_id")).unwrap_or(u32::MAX);
        let rc = self.uhid.close(conn_id, sid);
        if rc != 0 {
            return Reply::err(id, rc, "uhid close failed");
        }
        if let Some(sess) = self.uhid_devices.remove(&sid) {
            for did in sess.devices {
                self.destroy_device(did);
                self.uhid_device_session.remove(&did);
            }
        }
        self.uhid_ps_sessions.remove(&sid);
        self.uhid_init_pending.remove(&sid);
        self.uhid_init_state.remove(&sid);
        self.teardown_hidraw_session(sid);
        Reply::ok(id, json!({}))
    }

    // ---- P10 3d: Switch Pro internal devices ----

    fn create_internal_device(&mut self, desc: DescIn) -> Option<u32> {
        if self.devices.len() >= MAX_DEVICES || self.next_device_id >= PERSIST_ID_BASE {
            return None;
        }
        let encoded_len = serde_json::to_vec(&desc).ok()?.len();
        if self.descriptor_bytes + encoded_len > MAX_DESCRIPTOR_BYTES {
            return None;
        }
        let device_id = self.next_device_id;
        let minor = dynamic_minor(device_id);
        if minor > (1u64 << 20) - 1 {
            return None;
        }
        self.next_device_id += 1;
        self.descriptor_bytes += encoded_len;
        let node = 1000 + 2 * (device_id - 1);
        let out = DescOut {
            id: device_id,
            epoch: self.epoch.clone(),
            generation: 1,
            kind: desc.kind,
            name: desc.name,
            phys: desc.phys,
            uniq: desc.uniq,
            bustype: desc.bustype,
            vendor: desc.vendor,
            product: desc.product,
            version: desc.version,
            keys: desc.keys,
            abs: desc.abs,
            rel: desc.rel,
            msc: desc.msc,
            props: desc.props,
            ff: desc.ff,
            joy_buttons: desc.joy_buttons,
            joy_axes: desc.joy_axes,
            ff_effects_max: desc.ff_effects_max,
            event_node: format!("/dev/input/event{}", node),
            js_node: Some(format!("/dev/input/js{}", node)),
            input_sysname: format!("input{}", node),
            event_devnum: Devnum { major: 13, minor },
            js_devnum: Some(Devnum { major: 13, minor: minor + 1 }),
            hidraw_node: None,
            hidraw_sysname: None,
            hid_sysname: None,
            hidraw_devnum: None,
        };
        let mut abs_values = BTreeMap::new();
        for a in &out.abs {
            abs_values.insert(a.code, a.initial);
        }
        self.revision += 1;
        let rev = self.revision;
        self.devices.insert(
            device_id,
            Device {
                desc: out,
                producer: u64::MAX, // daemon-owned
                uinput: false,
                uinput_chan: None,
                next_request_id: 1,
                pending: BTreeMap::new(),
                effects: BTreeMap::new(),
                gain: 65535,
                playing: BTreeMap::new(),
                live: true,
                keys_down: BTreeSet::new(),
                abs_values,
                frame_seq: 0,
                handles: Vec::new(),
                bucket: TokenBucket::new(),
                mt_current: 0,
                mt_num_slots: 0,
                mt_values: BTreeMap::new(),
                mt_emitted: 0,
            },
        );
        self.notify_add(device_id, rev);
        Some(device_id)
    }

    fn create_switch_pro_devices(&mut self, sid: u32, payload: &[u8]) -> Option<(u32, u32)> {
        if payload.len() < 276 {
            return None;
        }
        let vendor = u32::from_le_bytes([payload[260], payload[261], payload[262], payload[263]]);
        let product = u32::from_le_bytes([payload[264], payload[265], payload[266], payload[267]]);
        if !switch_pro::is_switch_pro_identity(vendor, product) {
            return None; // unknown identity: do not misidentify
        }
        // Validate the exact upstream report descriptor (distinguishes the real
        // product profile from transport-only synthetic descriptors).
        let rd_size = u16::from_le_bytes([payload[256], payload[257]]) as usize;
        if rd_size == 0 || payload.len() < 276 + rd_size {
            return None;
        }
        if !switch_pro::is_switch_pro_descriptor(&payload[276..276 + rd_size]) {
            return None; // unknown descriptor: do not misidentify
        }
        // Pre-check capacity for BOTH devices so a partial failure is unlikely;
        // create_internal_device still re-checks and we roll back on failure.
        if self.devices.len() + 2 > MAX_DEVICES
            || self.next_device_id + 2 >= PERSIST_ID_BASE
        {
            return None;
        }
        let uniq_raw = &payload[192..256];
        let uniq = String::from_utf8_lossy(uniq_raw)
            .split('\0')
            .next()
            .unwrap_or("")
            .to_string();
        let uniq = if uniq.is_empty() { format!("switchpro-{}", sid) } else { uniq };

        let gdesc = switch_pro_gamepad_desc(vendor, product, uniq.clone());
        let sdesc = switch_pro_sensor_desc(vendor, product, uniq);
        let g = self.create_internal_device(gdesc)?;
        let s = match self.create_internal_device(sdesc) {
            Some(s) => s,
            None => {
                self.destroy_device(g); // full rollback
                return None;
            }
        };
        Some((g, s))
    }

    /// Create the three hid-playstation virtual devices (gamepad, motion
    /// sensors, touchpad) for a recognized DualSense/DualShock4 profile.
    /// Unknown identities/descriptors are rejected (never guessed).
    fn create_ps_devices(&mut self, sid: u32, payload: &[u8]) -> Option<(playstation::PsKind, Vec<u32>)> {
        if payload.len() < 276 {
            return None;
        }
        let rd_size = u16::from_le_bytes([payload[256], payload[257]]) as usize;
        let bus = u16::from_le_bytes([payload[258], payload[259]]);
        let vendor = u32::from_le_bytes([payload[260], payload[261], payload[262], payload[263]]);
        let product = u32::from_le_bytes([payload[264], payload[265], payload[266], payload[267]]);
        if rd_size == 0 || payload.len() < 276 + rd_size {
            return None;
        }
        let kind = playstation::detect_ps_profile(vendor, product, bus, &payload[276..276 + rd_size])?;
        if self.devices.len() + 3 > MAX_DEVICES
            || self.next_device_id + 3 >= PERSIST_ID_BASE
        {
            return None;
        }
        let uniq_raw = &payload[192..256];
        let uniq = String::from_utf8_lossy(uniq_raw)
            .split('\0')
            .next()
            .unwrap_or("")
            .to_string();
        let uniq = if uniq.is_empty() { format!("playstation-{}", sid) } else { uniq };

        let descs = [
            playstation::gamepad_desc(kind, uniq.clone()),
            playstation::motion_desc(kind, uniq.clone()),
            playstation::touchpad_desc(kind, uniq),
        ];
        let mut created: Vec<u32> = Vec::new();
        for desc in descs {
            match self.create_internal_device(desc) {
                Some(id) => created.push(id),
                None => {
                    for did in created {
                        self.destroy_device(did);
                    }
                    return None;
                }
            }
        }
        Some((kind, created))
    }

    fn submit_switch_pro_report(&mut self, g: u32, s: u32, report: &[u8]) {
        let st = match switch_pro::parse_input_report(report) {
            Some(x) => x,
            None => return,
        };
        let ge = switch_pro::to_gamepad_events(&st);
        self.submit_internal(g, ge);
        // 3 IMU samples, each its own SYN_REPORT frame with a monotonically
        // increasing MSC_TIMESTAMP (base now, +5 ms per sample; wrapping i64).
        let ts_base = (monotonic_ns() / 1000) as i64;
        for (f, ts) in switch_pro::to_sensor_frames(&st, ts_base, 5000) {
            let mut ev = f;
            ev.push((EV_MSC, 4 /* MSC_TIMESTAMP */, ts as i32));
            self.submit_internal(s, ev);
        }
    }

    /// Submit events to an internal (daemon-owned) device and fan out to handles.
    fn submit_internal(&mut self, device_id: u32, parsed: Vec<(u16, u16, i32)>) {
        if parsed.is_empty() {
            return;
        }
        let (packets, handles) = {
            let device = match self.devices.get_mut(&device_id) {
                Some(d) => d,
                None => return,
            };
            if !device.bucket.take(parsed.len() as u32) {
                return;
            }
            device.frame_seq += 1;
            let ts = monotonic_ns();
            // Kernel input-core filtering (input_handle_abs_event and the
            // EV_KEY disposition in drivers/input/input.c): unchanged ABS
            // values (after fuzz) and non-transition key events are dropped;
            // ABS_MT_SLOT is staged and flushed with the next changed MT
            // value. Continuous identical producer reports therefore do not
            // flood readers, matching a real kernel UHID device.
            // Documented deviation: the Switch Pro sensor node (props
            // INPUT_PROP_ACCELEROMETER, version 0x8001) forwards every ABS
            // frame. SDL seeds sensor values from the first delivered ABS
            // events (not EVIOCGABS), so kernel-style dedup would starve it
            // for constant synthetic IMU streams (p10 regression asset).
            // Real IMU noise makes the difference unobservable on hardware;
            // PS motion/gamepad/touchpad devices keep kernel dedup.
            let exempt_abs_dedup = device.desc.props.contains(&6) && device.desc.version == 0x8001;
            let fuzz: Vec<(u16, i32)> = device.desc.abs.iter().map(|a| (a.code, a.fuzz)).collect();
            let fuzz_of = |code: u16| fuzz.iter().find(|(c, _)| *c == code).map(|(_, f)| *f).unwrap_or(0);
            let mut packets: Vec<Vec<u8>> = Vec::with_capacity(parsed.len() + 1);
            for (t, c, v) in parsed {
                match t {
                    EV_KEY => {
                        let deliver = if v == 1 {
                            device.keys_down.insert(c)
                        } else if v == 0 {
                            device.keys_down.remove(&c)
                        } else {
                            false // auto-repeat: accepted, never delivered
                        };
                        if deliver {
                            packets.push(encode_event(ts, t, c, v));
                        }
                    }
                    EV_ABS if c == 0x2F => {
                        // ABS_MT_SLOT: stage only; flushed below with the
                        // next changed MT value (kernel input-mt semantics).
                        device.abs_values.insert(c, v);
                        track_mt_event(&mut device.mt_current, &mut device.mt_num_slots, &mut device.mt_values, t, c, v);
                    }
                    EV_ABS if (0x30..=0x3D).contains(&c) => {
                        let slot = device.mt_current;
                        if device.mt_num_slots < slot + 1 {
                            device.mt_num_slots = slot + 1;
                        }
                        let fz = fuzz_of(c);
                        let old = device.mt_values.get(&(slot, c)).copied();
                        let val = match old {
                            Some(o) => defuzz_abs_event(v, o, fz),
                            None => v,
                        };
                        device.abs_values.insert(c, val);
                        if old != Some(val) {
                            if device.mt_current as i32 != device.mt_emitted {
                                packets.push(encode_event(ts, EV_ABS, 0x2F, device.mt_current as i32));
                                device.mt_emitted = device.mt_current as i32;
                            }
                            device.mt_values.insert((slot, c), val);
                            packets.push(encode_event(ts, t, c, val));
                        }
                    }
                    EV_ABS => {
                        let fz = fuzz_of(c);
                        let old = device.abs_values.get(&c).copied().unwrap_or(v);
                        let val = defuzz_abs_event(v, old, fz);
                        device.abs_values.insert(c, val);
                        if exempt_abs_dedup || val != old {
                            packets.push(encode_event(ts, t, c, val));
                        }
                    }
                    EV_SYN => {
                        // Producer SYN events are dropped; the broker adds
                        // its own SYN_REPORT below when delivering.
                    }
                    _ => {
                        packets.push(encode_event(ts, t, c, v));
                    }
                }
            }
            if packets.is_empty() {
                return;
            }
            packets.push(encode_event(ts, EV_SYN, SYN_REPORT, 0));
            (packets, device.handles.clone())
        };
        for h in handles {
            self.fanout(h, &packets);
        }
    }

    fn op_open(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let path = get(value, "path").and_then(|v| v.as_str()).unwrap_or("");
        let access = get(value, "access").and_then(|v| v.as_str()).unwrap_or("ro");
        if access != "ro" && access != "rw" {
            return Reply::err(id, EINVAL, "access must be ro or rw");
        }
        // P5 persistent logical device by fixed path (no producer required).
        if let Some(profile) = persist_path_profile(path) {
            let pid = match self.persistent.values().find(|d| d.profile == profile) {
                Some(d) => d.desc.id,
                None => return Reply::err(id, ENOENT, "device removed"),
            };
            if self.handles.len() >= MAX_CONNS * MAX_READERS_PER_DEVICE {
                return Reply::err(id, ENOSPC, "handle quota exceeded");
            }
            let device_handles = self.persistent.get(&pid).map(|d| d.handles.len()).unwrap_or(0);
            if device_handles >= MAX_READERS_PER_DEVICE {
                return Reply::err(id, ENOSPC, "reader quota exceeded");
            }
            let (handle_id, reader_fd) = match self.open_handle(conn_id, pid, true, false) {
                Some(v) => v,
                None => return Reply::err(id, ENOSPC, "fd exhaustion"),
            };
            let desc = self.persist_descriptor_json(pid).unwrap();
            let mut reply = Reply::ok(id, json!({"handle_id": handle_id, "descriptor": desc}));
            reply.fds.push(reader_fd);
            return reply;
        }
        if let Some(minor_str) = path.strip_prefix("/dev/hidraw") {
            return match minor_str.parse::<u32>() {
                Ok(minor) => self.op_hidraw_open(conn_id, id, minor),
                Err(_) => Reply::err(id, EINVAL, "bad hidraw path"),
            };
        }
        let (device_id, joydev) = match parse_virtual_path(path) {
            Some(v) => v,
            None => return Reply::err(id, ENOENT, "not a virtual node"),
        };
        if !self.devices.contains_key(&device_id) {
            return Reply::err(id, ENOENT, "device removed");
        }
        if self.handles.len() >= MAX_CONNS * MAX_READERS_PER_DEVICE {
            return Reply::err(id, ENOSPC, "handle quota exceeded");
        }
        let device_handles = self.devices.get(&device_id).map(|d| d.handles.len()).unwrap_or(0);
        if device_handles >= MAX_READERS_PER_DEVICE {
            return Reply::err(id, ENOSPC, "reader quota exceeded");
        }
        let (handle_id, reader_fd) = match self.open_handle(conn_id, device_id, false, joydev) {
            Some(v) => v,
            None => return Reply::err(id, ENOSPC, "fd exhaustion"),
        };
        let desc = self.descriptor_json(device_id).unwrap();
        let mut reply = Reply::ok(id, json!({"handle_id": handle_id, "descriptor": desc}));
        reply.fds.push(reader_fd);
        reply
    }

    fn mt_state_json(
        abs: &[AbsDescIn],
        tracked_num: usize,
        current: usize,
        emitted: i32,
        values: &BTreeMap<(usize, u16), i32>,
    ) -> Value {
        // Slot count: max of descriptor ABS_MT_SLOT range and tracked slots.
        let mut n = tracked_num;
        for a in abs {
            if a.code == 0x2F {
                n = n.max((a.max.max(0) as usize) + 1);
            }
        }
        if n > 64 {
            n = 64;
        }
        let slots: Vec<Value> = (0..n)
            .map(|slot| {
                let pairs: Vec<Value> = values
                    .iter()
                    .filter(|((s2, _), _)| *s2 == slot)
                    .map(|((_, c), v)| json!([c, v]))
                    .collect();
                Value::Array(pairs)
            })
            .collect();
        json!({"num_slots": n, "current": current, "emitted": emitted, "slots": slots})
    }

    fn op_state(&self, id: u32, conn_id: u64, value: &Value) -> Reply {
        let handle_id = match as_u32(get(value, "handle_id")) {
            Some(h) => h,
            None => return Reply::err(id, EPROTO, "missing handle_id"),
        };
        if let Some(hh) = self.hidraw_handles.get(&handle_id) {
            if hh.conn_id != conn_id {
                return Reply::err(id, EBADF, "unknown handle");
            }
            return match self.hidraw_ledgers.get(&hh.minor) {
                Some(_) => Reply::ok(id, json!({"keys_down": [], "abs_values": [], "frame_seq": "0", "generation": 1, "mt": {"num_slots": 0, "current": 0, "emitted": 0, "slots": []}})),
                None => Reply::err(id, ENODEV, "device removed"),
            };
        }
        let handle = match self.handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => h,
            _ => return Reply::err(id, EBADF, "unknown handle"),
        };
        // Optional kernel evdev_handle_get_val pruning: EVIOCGKEY drops this
        // client's queued EV_KEY events after snapshotting state.
        let prune_ev = as_u32(get(value, "prune_ev"));
        if handle.persistent {
            let pd = match self.persistent.get(&handle.device_id) {
                Some(d) => d,
                None => return Reply::err(id, ENODEV, "device removed"),
            };
            let keys: Vec<u16> = pd.keys_down.iter().copied().collect();
            let abs: Vec<(u16, i32)> = pd.abs_values.iter().map(|(k, v)| (*k, *v)).collect();
            let mt = Self::mt_state_json(&pd.desc.abs, pd.mt_num_slots, pd.mt_current, pd.mt_current as i32, &pd.mt_values);
            let reply = Reply::ok(
                id,
                json!({"keys_down": keys, "abs_values": abs, "frame_seq": pd.frame_seq.to_string(), "generation": pd.desc.generation, "mt": mt}),
            );
            if let Some(ev) = prune_ev {
                handle.q.prune_type(ev as u16);
            }
            return reply;
        }
        let device = match self.devices.get(&handle.device_id) {
            Some(d) => d,
            None => return Reply::err(id, ENODEV, "device removed"),
        };
        let keys: Vec<u16> = device.keys_down.iter().copied().collect();
        let abs: Vec<(u16, i32)> = device.abs_values.iter().map(|(k, v)| (*k, *v)).collect();
        let mt = Self::mt_state_json(&device.desc.abs, device.mt_num_slots, device.mt_current, device.mt_emitted, &device.mt_values);
        let reply = Reply::ok(
            id,
            json!({"keys_down": keys, "abs_values": abs, "frame_seq": device.frame_seq.to_string(), "generation": device.desc.generation, "mt": mt}),
        );
        if let Some(ev) = prune_ev {
            handle.q.prune_type(ev as u16);
        }
        reply
    }

    fn op_close(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = match as_u32(get(value, "handle_id")) {
            Some(h) => h,
            None => return Reply::err(id, EPROTO, "missing handle_id"),
        };
        if let Some(h) = self.hidraw_handles.get(&handle_id) {
            if h.conn_id != conn_id {
                return Reply::err(id, EBADF, "unknown handle");
            }
            self.close_hidraw_handle(handle_id);
            return Reply::ok(id, json!({}));
        }
        let owned = self.handles.get(&handle_id).map(|h| h.conn_id == conn_id).unwrap_or(false);
        if !owned {
            return Reply::err(id, EBADF, "unknown handle");
        }
        self.close_handle(handle_id);
        Reply::ok(id, json!({}))
    }

    fn op_watch(&mut self, conn_id: u64, id: u32) -> Reply {
        if self.monitors.contains_key(&conn_id) {
            return Reply::err(id, EEXIST, "connection already watching");
        }
        let (reader_fd, writer) = match socketpair_seqpacket() {
            Some(v) => v,
            None => return Reply::err(id, ENOSPC, "fd exhaustion"),
        };
        let q = Queue::new();
        let writer_stream = unsafe { UnixStream::from_raw_fd(writer) };
        let q2 = Arc::clone(&q);
        std::thread::spawn(move || {
            let mut s = writer_stream;
            loop {
                let packet = {
                    let mut g = q2.inner.lock().unwrap();
                    while g.is_empty() && !q2.closed.load(Ordering::SeqCst) {
                        g = q2.cv.wait(g).unwrap();
                    }
                    if g.is_empty() {
                        break;
                    }
                    g.pop_front()
                };
                if let Some(packet) = packet {
                    if s.write_all(&packet).is_err() {
                        q2.close();
                        break;
                    }
                }
            }
        });
        self.monitors.insert(conn_id, Monitor { conn_id, q: Arc::clone(&q) });
        let rev = self.revision;
        let devices: Vec<Value> = self
            .devices
            .values()
            .map(|d| serde_json::to_value(&d.desc).unwrap())
            .collect();
        for d in &devices {
            let packet = json!({"event": "add", "revision": rev.to_string(), "descriptor": d});
            q.push(&[packet.to_string().into_bytes()]);
        }
        let mut reply = Reply::ok(id, json!({"devices": devices, "revision": rev.to_string()}));
        reply.fds.push(reader_fd);
        reply
    }

    fn fanout(&mut self, handle_id: u32, packets: &[Vec<u8>]) {
        let handle = match self.handles.get(&handle_id) {
            Some(h) => h,
            None => return,
        };
        if handle.joydev {
            let device = match self.devices.get(&handle.device_id) {
                Some(d) => d,
                None => return,
            };
            let now = monotonic_ns() / 1_000_000;
            let mut converted = Vec::new();
            for p in packets {
                let etype = u16::from_le_bytes([p[8], p[9]]);
                if etype == EV_SYN {
                    continue;
                }
                let code = u16::from_le_bytes([p[10], p[11]]);
                let value = i32::from_le_bytes([p[12], p[13], p[14], p[15]]);
                let (jtype, jnum) = if etype == EV_KEY {
                    match device.desc.keys.iter().position(|k| *k == code) {
                        Some(i) => (JS_EVENT_BUTTON, i as u16),
                        None => continue,
                    }
                } else if etype == EV_ABS {
                    match device.desc.abs.iter().position(|a| a.code == code) {
                        Some(i) => (JS_EVENT_AXIS, i as u16),
                        None => continue,
                    }
                } else {
                    continue;
                };
                converted.push(encode_event(now, jtype, jnum, value));
            }
            if handle.q.len() + converted.len() > PENDING_PER_READER {
                self.close_handle(handle_id);
            } else {
                handle.q.push(&converted);
            }
        } else {
            handle.q.push(packets);
        }
    }

    fn op_feedback_subscribe(&mut self, conn_id: u64, id: u32) -> Reply {
        if self.conns.get(&conn_id).map(|c| c.feedback.is_some()).unwrap_or(false) {
            return Reply::err(id, EEXIST, "already subscribed");
        }
        let (reader_fd, writer) = match socketpair_seqpacket() {
            Some(v) => v,
            None => return Reply::err(id, ENOSPC, "fd exhaustion"),
        };
        let q = Queue::new();
        let writer_stream = unsafe { UnixStream::from_raw_fd(writer) };
        let q2 = Arc::clone(&q);
        std::thread::spawn(move || {
            let mut s = writer_stream;
            loop {
                let packet = {
                    let mut g = q2.inner.lock().unwrap();
                    while g.is_empty() && !q2.closed.load(Ordering::SeqCst) {
                        g = q2.cv.wait(g).unwrap();
                    }
                    if g.is_empty() { break; }
                    g.pop_front()
                };
                if let Some(packet) = packet {
                    if s.write_all(&packet).is_err() { q2.close(); break; }
                }
            }
        });
        if let Some(c) = self.conns.get_mut(&conn_id) {
            c.feedback = Some(Arc::clone(&q));
        }
        let mut reply = Reply::ok(id, json!({}));
        reply.fds.push(reader_fd);
        reply
    }

    fn ff_alloc_rid(&mut self, device_id: u32) -> u32 {
        if let Some(d) = self.devices.get_mut(&device_id) {
            let r = d.next_request_id; d.next_request_id += 1; r
        } else if let Some(pd) = self.persistent.get_mut(&device_id) {
            let r = pd.ff_next_request_id; pd.ff_next_request_id += 1; r
        } else { 0 }
    }
    fn ff_pending_insert(&mut self, device_id: u32, rid: u32, p: Pending) {
        if let Some(d) = self.devices.get_mut(&device_id) { d.pending.insert(rid, p); }
        else if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_pending.insert(rid, p); }
    }
    fn ff_pending_remove(&mut self, device_id: u32, rid: u32) -> Option<Pending> {
        if let Some(d) = self.devices.get_mut(&device_id) { d.pending.remove(&rid) }
        else if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_pending.remove(&rid) }
        else { None }
    }
    fn ff_pending_peek(&self, device_id: u32, rid: u32) -> Option<(u32, bool)> {
        let pend = if let Some(d) = self.devices.get(&device_id) { Some(&d.pending) }
        else if let Some(pd) = self.persistent.get(&device_id) { Some(&pd.ff_pending) } else { None }?;
        pend.get(&rid).map(|p| (p.effect_id, p.erase))
    }
    fn ff_pending_effect(&self, device_id: u32, rid: u32) -> Option<Effect> {
        let pend = if let Some(d) = self.devices.get(&device_id) { Some(&d.pending) }
        else if let Some(pd) = self.persistent.get(&device_id) { Some(&pd.ff_pending) } else { None }?;
        pend.get(&rid).map(|p| p.effect.clone())
    }
    fn ff_effect(&self, device_id: u32, eid: u32) -> Option<Effect> {
        if let Some(d) = self.devices.get(&device_id) { d.effects.get(&eid).cloned() }
        else if let Some(pd) = self.persistent.get(&device_id) { pd.ff_effects.get(&eid).cloned() }
        else { None }
    }
    fn ff_slot_free(&self, device_id: u32, eid: u32) -> bool {
        let (effects, pending): (&BTreeMap<u32, Effect>, &BTreeMap<u32, Pending>) =
            if let Some(d) = self.devices.get(&device_id) { (&d.effects, &d.pending) }
            else if let Some(pd) = self.persistent.get(&device_id) { (&pd.ff_effects, &pd.ff_pending) }
            else { return false; };
        !effects.contains_key(&eid) && !pending.values().any(|p| p.effect_id == eid)
    }
    fn ff_insert_effect(&mut self, device_id: u32, eid: u32, e: Effect) -> Option<(u16, u16)> {
        let (effects, playing) = if let Some(d) = self.devices.get_mut(&device_id) {
            (&mut d.effects, &mut d.playing)
        } else if let Some(pd) = self.persistent.get_mut(&device_id) {
            (&mut pd.ff_effects, &mut pd.ff_playing)
        } else { return None; };
        let old = effects.get(&eid).map(|o| (o.length_ms, o.delay_ms));
        effects.insert(eid, e.clone());
        if let Some(st) = playing.get_mut(&eid) {
            let (ol, od) = old.unwrap_or((e.length_ms, e.delay_ms));
            st.restart(e.strong, e.weak, e.length_ms, e.delay_ms, ol, od);
        }
        old
    }
    fn ff_remove_effect(&mut self, device_id: u32, eid: u32) {
        if let Some(d) = self.devices.get_mut(&device_id) { d.effects.remove(&eid); }
        else if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_effects.remove(&eid); }
    }
    fn ff_insert_playing(&mut self, device_id: u32, eid: u32, st: FfPlayState) {
        if let Some(d) = self.devices.get_mut(&device_id) { d.playing.insert(eid, st); }
        else if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_playing.insert(eid, st); }
    }
    fn ff_remove_playing(&mut self, device_id: u32, eid: u32) {
        if let Some(d) = self.devices.get_mut(&device_id) { d.playing.remove(&eid); }
        else if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_playing.remove(&eid); }
    }
    fn ff_set_gain(&mut self, device_id: u32, gain: u16) -> bool {
        if let Some(d) = self.devices.get_mut(&device_id) { d.gain = gain; return true; }
        if let Some(pd) = self.persistent.get_mut(&device_id) { pd.ff_gain = gain; return true; }
        false
    }

    /// Current FF recipient for a persistent device: the earliest attached
    /// producer lease (smallest conn id). FF is single-owner even in
    /// multi-producer mode; see docs/input-ext-multi-producer.md (INPUT-EXT-3).
    fn ff_recipient(&self, device_id: u32) -> Option<u64> {
        self.persistent.get(&device_id).and_then(|pd| pd.producers.keys().min().copied())
    }

    /// (ff_effects_max, producer_conn_for_feedback, is_uinput_like) for FF ops.
    fn ff_route(&self, device_id: u32) -> Option<(u32, Option<u64>, bool)> {
        if let Some(d) = self.devices.get(&device_id) {
            return Some((d.desc.ff_effects_max, Some(d.producer), d.uinput));
        }
        if let Some(pd) = self.persistent.get(&device_id) {
            return Some((pd.desc.ff_effects_max, self.ff_recipient(device_id), true));
        }
        None
    }

    fn send_feedback(&self, producer: u64, device_id: u32, strong: u16, weak: u16) -> bool {
        let q = match self.conns.get(&producer).and_then(|c| c.feedback.clone()) {
            Some(q) => q,
            None => return false,
        };
        let seq = self.revision.to_string();
        let packet = json!({
            "event": "rumble",
            "device_id": device_id,
            "strong": strong,
            "weak": weak,
            "seq": seq,
        });
        q.push(&[packet.to_string().into_bytes()])
    }

    /// Kernel ff-memless `ml_combine_effects` for FF_RUMBLE: every effect
    /// that is currently PLAYING contributes its magnitudes scaled by the
    /// device gain (once, per effect); components sum with saturation at
    /// 0xffff.  An effect that is still in its delay window (not yet PLAYING)
    /// or whose iteration elapsed (PLAYING cleared on the expire pass) is
    /// silent until the next pass re-enters it.  length == 0 never expires.
    fn ff_combined(&self, device_id: u32) -> (u16, u16) {
        let (playing, gain): (&BTreeMap<u32, FfPlayState>, u16) =
            if let Some(d) = self.devices.get(&device_id) {
                (&d.playing, d.gain)
            } else if let Some(pd) = self.persistent.get(&device_id) {
                (&pd.ff_playing, pd.ff_gain)
            } else {
                return (0, 0);
            };
        let (mut s, mut w) = (0u32, 0u32);
        for st in playing.values() {
            if !st.playing {
                continue; // not in the synthesis (delay window / expired)
            }
            s = s.saturating_add(apply_gain(st.strong, gain) as u32);
            w = w.saturating_add(apply_gain(st.weak, gain) as u32);
        }
        (s.min(65535) as u16, w.min(65535) as u16)
    }

    fn mark_ff_started(&mut self, device_id: u32) {
        let now = Instant::now();
        let playing: &mut BTreeMap<u32, FfPlayState> =
            if let Some(d) = self.devices.get_mut(&device_id) {
                &mut d.playing
            } else if let Some(pd) = self.persistent.get_mut(&device_id) {
                &mut pd.ff_playing
            } else {
                return;
            };
        for st in playing.values_mut() {
            if now >= st.play_at {
                st.started = true;
            }
        }
    }

    /// Emit the current combined magnitudes.  The authoritative channel
    /// depends on the device kind (responsibility split):
    /// - uinput: the producer's ff-memless engine is authoritative and is
    ///   driven by the EV_FF events the caller already forwarded; here we
    ///   only mirror into feedback (best-effort) and report success.
    /// - Switch Pro (UHID session): UHID_OUTPUT 0x10 is authoritative.
    /// - C ABI producer: the feedback queue is the delivery channel, so a
    ///   closed queue is a failure.
    fn emit_ff(&mut self, device_id: u32) -> bool {
        let (s, w) = self.ff_combined(device_id);
        let (_, route_producer, is_uinput) = self.ff_route(device_id).unwrap_or((0, None, false));
        let has_uhid = self.uhid_device_session.contains_key(&device_id);
        let pushed = if is_uinput {
            true // authoritative EV_FF delivery already done by the caller
        } else {
            self.push_uhid_rumble(device_id, s, w)
        };
        let fb_ok = match route_producer {
            Some(producer) => self.send_feedback(producer, device_id, s, w),
            None => true,
        };
        self.mark_ff_started(device_id);
        if is_uinput {
            pushed
        } else if has_uhid {
            pushed
        } else {
            fb_ok
        }
    }

    // Stop an effect. For a standard uinput producer the delivery channel is the
    // uinput socket (EV_FF value=0); a missing feedback subscription is NOT a
    // failure. For a C ABI producer the feedback queue is the delivery channel.
    // Returns true only if the applicable channel accepted the stop.
    fn stop_effect(&mut self, device_id: u32, effect_id: u32) -> bool {
        let (_, route_producer, is_uinput) = match self.ff_route(device_id) {
            Some(r) => r,
            None => return true,
        };
        let producer = route_producer.unwrap_or(0);
        if let Some(d) = self.devices.get_mut(&device_id) {
            d.playing.remove(&effect_id);
        } else if let Some(pd) = self.persistent.get_mut(&device_id) {
            pd.ff_playing.remove(&effect_id);
        }
        // Remaining audible effects recombine (ff-memless ml_play_effects).
        let rest = self.ff_combined(device_id);
        let ok = if is_uinput {
            // Strict EV_FF stop to the producer's uinput channel; feedback is
            // best-effort (standard uinput producers do not subscribe).
            let delivered = self.send_uinput(device_id, 0x15, effect_id as u16, 0);
            let _ = self.send_feedback(producer, device_id, rest.0, rest.1);
            delivered
        } else if self.uhid_device_session.contains_key(&device_id) {
            // Switch Pro: emit the stop rumble (remaining effect, if any) as
            // UHID_OUTPUT 0x10.  A delivery failure is not reported as success.
            self.push_uhid_rumble(device_id, rest.0, rest.1)
        } else {
            self.send_feedback(producer, device_id, rest.0, rest.1)
        };
        self.mark_ff_started(device_id);
        ok
    }

    fn check_timers(&mut self) {
        // ff-memless ml_get_combo_effect transitions.  On the pass where an
        // iteration expires (length && now >= stop_at) the effect is cleared
        // from PLAYING and NOT combined, so the emitted combination drops it
        // (a zero-amplitude output if it was the only effect) -- this is the
        // kernel's logical output, even for delay=0 repeats.  The next pass
        // (play_at) re-enters and re-emits the magnitudes.  When the repeat
        // count is exhausted the effect is removed.  Uinput producers run
        // their own memless engine from the forwarded EV_FF events, so timer
        // transitions only mirror into feedback/UHID and never synthesize
        // EV_FF stops (which would cut repeats short).
        let now = Instant::now();
        let mut device_ids: Vec<u32> = self.devices.keys().copied().collect();
        device_ids.extend(self.persistent.iter().filter(|(_, pd)| !pd.ff_playing.is_empty()).map(|(id, _)| *id));
        for device_id in device_ids {
            let mut changed = false;
            let mut finished: Vec<u32> = Vec::new();
            let playing = if let Some(d) = self.devices.get_mut(&device_id) {
                Some(&mut d.playing)
            } else if let Some(pd) = self.persistent.get_mut(&device_id) {
                Some(&mut pd.ff_playing)
            } else {
                None
            };
            if let Some(playing) = playing {
                for (eid, st) in playing.iter_mut() {
                    if now < st.play_at {
                        continue; // still in the delay window
                    }
                    let expired = st.length_ms != 0 && matches!(st.stop_at, Some(t) if now >= t);
                    if expired {
                        // Clear PLAYING; the effect is not combined this pass.
                        st.playing = false;
                        st.remaining -= 1;
                        if st.remaining <= 0 {
                            finished.push(*eid);
                        } else {
                            // Reschedule with the NEW delay/length (state->effect
                            // is updated after upload in the kernel).
                            st.play_at = now + Duration::from_millis(st.delay_ms as u64);
                            st.stop_at = if st.length_ms == 0 {
                                None
                            } else {
                                Some(st.play_at + Duration::from_millis(st.length_ms as u64))
                            };
                        }
                        // The audible set changed (effect dropped out).
                        changed = true;
                    } else if !st.playing {
                        st.playing = true;
                        changed = true;
                    }
                }
                for eid in finished {
                    playing.remove(&eid);
                }
            }
            if changed && !self.emit_ff(device_id) {
                eprintln!("ff timer output delivery failed did={}", device_id);
            }
        }
        // Stage 3e: expire unanswered init subcommands (2 s deadline).
        let now_ms = monotonic_ms();
        let init_expired: Vec<u32> = self
            .uhid_init_pending
            .iter()
            .filter(|(_, q)| q.iter().any(|(_, dl)| *dl <= now_ms))
            .map(|(sid, _)| *sid)
            .collect();
        for sid in init_expired {
            self.fail_switch_pro_session(sid);
        }
    }

    fn op_ff_upload(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = as_u32(get(value, "handle_id")).unwrap_or(0);
        let effect = get(value, "effect").cloned().unwrap_or(Value::Null);
        let device_id = match self.handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => h.device_id,
            _ => return Reply::err(id, EBADF, "unknown handle"),
        };
        let eid = as_u32(get(&effect, "id")).unwrap_or(u32::MAX);
        let strong = as_u32(get(&effect, "strong")).unwrap_or(0) as u16;
        let weak = as_u32(get(&effect, "weak")).unwrap_or(0) as u16;
        let length = as_u32(get(&effect, "length_ms")).unwrap_or(0) as u16;
        let delay = as_u32(get(&effect, "delay_ms")).unwrap_or(0) as u16;
        let kind = get(&effect, "type").and_then(|v| v.as_str()).unwrap_or("");
        if kind != "rumble" {
            return Reply::err(id, ENOTSUP, "effect type not supported");
        }
        // length_ms == 0 is valid: ff-memless never expires such an effect
        // by time; it plays until explicitly stopped.
        let (ff_max, route_producer, is_uinput) = match self.ff_route(device_id) {
            Some(r) => r,
            None => return Reply::err(id, ENOENT, "device removed"),
        };
        if ff_max == 0 {
            return Reply::err(id, ENOTSUP, "device does not advertise FF");
        }
        let new_id = if eid == u32::MAX {
            (0..ff_max).find(|i| self.ff_slot_free(device_id, *i))
        } else if eid < ff_max && self.ff_effect(device_id, eid).map(|e| e.owner == handle_id).unwrap_or(false) {
            Some(eid)
        } else {
            None
        };
        let new_id = match new_id {
            Some(i) => i,
            None => return Reply::err(id, ENOSPC, "no free effect slot"),
        };
        if is_uinput {
            if route_producer.is_none() {
                return Reply::err(id, ENODEV, "no producer attached");
            }
            let rid = self.ff_alloc_rid(device_id);
            let done = Arc::new((Mutex::new(None), Condvar::new()));
            self.ff_pending_insert(device_id, rid, Pending {
                effect_id: new_id,
                owner: handle_id,
                effect: Effect { owner: handle_id, request_id: rid, effect_id: new_id, strong, weak, length_ms: length, delay_ms: delay },
                erase: false,
                done: Arc::clone(&done),
                result: None,
            });
            if !self.send_uinput(device_id, 0x0101, 0x01, rid) {
                self.ff_pending_remove(device_id, rid);
                return Reply::err(id, EIO, "uinput channel failed");
            }
            let mut r = Reply::err(id, EIO, "uinput upload timed out");
            r.wait = Some(done);
            r.wait_rid = Some(rid);
            r.wait_device = Some(device_id);
            return r;
        }
        self.ff_insert_effect(device_id, new_id, Effect { owner: handle_id, request_id: new_id, effect_id: new_id, strong, weak, length_ms: length, delay_ms: delay });
        Reply::ok(id, json!({"effect_id": new_id}))
    }

    #[allow(dead_code)] // reserved for async FF completion
    fn finish_pending(&mut self, conn_id: u64, rid: Option<u32>, device_id: Option<u32>, result: Option<(i32, Option<Effect>)>) -> Option<Value> {
        let _ = (conn_id, rid);
        let (rc, effect) = result?;
        let device_id = device_id?;
        if rc != 0 { return None; }
        match effect {
            Some(e) => {
                let eid = e.effect_id;
                if let Some(d) = self.devices.get_mut(&device_id) { d.effects.insert(eid, e); }
                Some(json!({"effect_id": eid}))
            }
            None => Some(json!({})),
        }
    }

    fn op_ff_begin_upload(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = as_u32(get(value, "device_id")).unwrap_or(0);
        let rid = as_u32(get(value, "request_id")).unwrap_or(u32::MAX);
        let route_producer = self.ff_route(device_id).and_then(|r| r.1);
        if route_producer != Some(conn_id) {
            return Reply::err(id, EACCES, "device not owned");
        }
        let (effect, is_erase) = match self.ff_pending_peek(device_id, rid) {
            Some((_, erase)) => {
                let e = self.ff_pending_effect(device_id, rid).unwrap();
                (e, erase)
            }
            None => return Reply::err(id, ENOENT, "upload expired"),
        };
        if is_erase {
            return Reply::err(id, EINVAL, "request type mismatch");
        }
        let old = self.ff_effect(device_id, effect.effect_id);
        Reply::ok(id, json!({
            "effect_id": effect.effect_id,
            "effect": {
                "id": effect.effect_id,
                "type": "rumble",
                "strong": effect.strong,
                "weak": effect.weak,
                "length_ms": effect.length_ms,
                "delay_ms": effect.delay_ms,
            },
            "old": old.map(|o| json!({"id": o.effect_id, "strong": o.strong, "weak": o.weak, "length_ms": o.length_ms})).unwrap_or(json!({"id": 0, "strong": 0, "weak": 0, "length_ms": 0}))
        }))
    }

    fn op_ff_end_upload(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = as_u32(get(value, "device_id")).unwrap_or(0);
        let rid = as_u32(get(value, "request_id")).unwrap_or(u32::MAX);
        let route_producer = self.ff_route(device_id).and_then(|r| r.1);
        if self.ff_route(device_id).is_none() {
            return Reply::err(id, ENOENT, "device removed");
        }
        if route_producer != Some(conn_id) { return Reply::err(id, EACCES, "device not owned"); }
        let retval = get(value, "retval").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        match self.ff_pending_peek(device_id, rid) {
            Some((_, true)) => return Reply::err(id, EINVAL, "request type mismatch"),
            None => return Reply::err(id, ENOENT, "upload expired"),
            _ => {}
        }
        let pending = self.ff_pending_remove(device_id, rid);
        match pending {
            Some(p) => {
                let eid = p.effect_id;
                let effect = if retval == 0 {
                    self.ff_insert_effect(device_id, eid, p.effect.clone());
                    Some(p.effect.clone())
                } else { None };
                let mut g = p.done.0.lock().unwrap();
                *g = Some((retval, effect));
                p.done.1.notify_one();
                Reply::ok(id, json!({"effect_id": eid}))
            }
            None => Reply::err(id, ENOENT, "upload expired"),
        }
    }

    fn op_ff_begin_erase(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = as_u32(get(value, "device_id")).unwrap_or(0);
        let rid = as_u32(get(value, "request_id")).unwrap_or(u32::MAX);
        let route_producer = self.ff_route(device_id).and_then(|r| r.1);
        if route_producer != Some(conn_id) {
            return Reply::err(id, EACCES, "device not owned");
        }
        let eid = match self.ff_pending_peek(device_id, rid) {
            Some((eid, true)) => eid,
            Some(_) => return Reply::err(id, EINVAL, "request type mismatch"),
            None => return Reply::err(id, ENOENT, "erase not pending"),
        };
        if self.ff_effect(device_id, eid).is_none() {
            return Reply::err(id, EINVAL, "effect not found");
        }
        Reply::ok(id, json!({"effect_id": eid}))
    }

    fn op_ff_end_erase(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let device_id = as_u32(get(value, "device_id")).unwrap_or(0);
        let rid = as_u32(get(value, "request_id")).unwrap_or(u32::MAX);
        let retval = get(value, "retval").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
        let route_producer = self.ff_route(device_id).and_then(|r| r.1);
        if route_producer != Some(conn_id) { return Reply::err(id, EACCES, "device not owned"); }
        match self.ff_pending_peek(device_id, rid) {
            Some((_, false)) => return Reply::err(id, EINVAL, "request type mismatch"),
            None => return Reply::err(id, ENOENT, "erase not pending"),
            _ => {}
        }
        let p = match self.ff_pending_remove(device_id, rid) {
            Some(p) => p,
            None => return Reply::err(id, ENOENT, "erase not pending"),
        };
        let eid = p.effect_id;
        {
            let mut g = p.done.0.lock().unwrap();
            *g = Some((retval, None));
            p.done.1.notify_one();
        }
        if retval == 0 {
            self.ff_remove_effect(device_id, eid);
            // The waiting consumer was already completed above (p.done = retval),
            // so the producer response must stay OK for consistency; a stop
            // delivery failure is a separate cleanup issue and is only logged.
            if !self.stop_effect(device_id, eid) {
                eprintln!("ff erase-end stop delivery failed did={} eid={}", device_id, eid);
            }
        }
        Reply::ok(id, json!({}))
    }

    fn op_ff_erase(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = as_u32(get(value, "handle_id")).unwrap_or(0);
        let eid = as_u32(get(value, "effect_id")).unwrap_or(u32::MAX);
        let device_id = match self.handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => h.device_id,
            _ => return Reply::err(id, EBADF, "unknown handle"),
        };
        let (_, route_producer, uinput) = match self.ff_route(device_id) {
            Some(r) => r,
            None => return Reply::err(id, ENOENT, "device removed"),
        };
        let owned = self.ff_effect(device_id, eid).map(|e| e.owner == handle_id).unwrap_or(false);
        if !owned {
            return Reply::err(id, EINVAL, "effect not owned");
        }
        if !uinput {
            self.ff_remove_effect(device_id, eid);
            if !self.stop_effect(device_id, eid) {
                // Non-uinput erase: the stop could not be delivered to the producer.
                return Reply::err(id, EIO, "stop delivery failed");
            }
            return Reply::ok(id, json!({}));
        }
        if route_producer.is_none() {
            return Reply::err(id, ENODEV, "no producer attached");
        }
        let rid = self.ff_alloc_rid(device_id);
        let done = Arc::new((Mutex::new(None), Condvar::new()));
        self.ff_pending_insert(device_id, rid, Pending {
            effect_id: eid,
            owner: handle_id,
            effect: Effect { owner: handle_id, request_id: rid, effect_id: eid, strong: 0, weak: 0, length_ms: 0, delay_ms: 0 },
            erase: true,
            done: Arc::clone(&done),
            result: None,
        });
        let sent = self.send_uinput(device_id, 0x0101, 0x02, rid);
        if !sent {
            self.ff_pending_remove(device_id, rid);
            return Reply::err(id, EIO, "uinput channel failed");
        }
        let mut r = Reply::err(id, EIO, "uinput erase timed out");
        r.wait = Some(done);
        r.wait_rid = Some(rid);
        r.wait_device = Some(device_id);
        r
    }

    fn op_ff_play(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = as_u32(get(value, "handle_id")).unwrap_or(0);
        let eid = as_u32(get(value, "effect_id")).unwrap_or(u32::MAX);
        let count = as_u32(get(value, "count")).unwrap_or(0);
        let device_id = match self.handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => h.device_id,
            _ => return Reply::err(id, EBADF, "unknown handle"),
        };
        let (strong, weak, length, delay) = match self.ff_effect(device_id, eid) {
            Some(e) if e.owner == handle_id => (e.strong, e.weak, e.length_ms, e.delay_ms),
            _ => return Reply::err(id, EINVAL, "effect not owned"),
        };
        if count == 0 {
            if !self.stop_effect(device_id, eid) {
                // Explicit stop could not be delivered to the producer.
                return Reply::err(id, EIO, "stop delivery failed");
            }
            return Reply::ok(id, json!({}));
        }
        // ml_ff_playback: play_at = now + replay.delay (the effect is
        // inaudible until then), stop_at = play_at + length (None when
        // length == 0), count = repeat iterations.  Store RAW magnitudes;
        // gain is applied once per effect at combination time.
        let raw_s = (strong as u32).min(65535) as u16;
        let raw_w = (weak as u32).min(65535) as u16;
        let now = Instant::now();
        let play_at = now + Duration::from_millis(delay as u64);
        let stop_at = if length == 0 {
            None
        } else {
            Some(play_at + Duration::from_millis(length as u64))
        };
        let state = FfPlayState {
            strong: raw_s,
            weak: raw_w,
            delay_ms: delay,
            length_ms: length,
            remaining: count.min(i32::MAX as u32) as i32,
            play_at,
            stop_at,
            started: true,
            playing: delay == 0,
        };
        let is_uinput = self.ff_route(device_id).map(|r| r.2).unwrap_or(false);
        if is_uinput {
            if !self.send_uinput(device_id, 0x15, eid as u16, count) {
                return Reply::err(id, EIO, "uinput channel failed");
            }
            self.ff_insert_playing(device_id, eid, state);
            // Mirror the due combination into feedback (best-effort); the
            // producer's own engine handles delay/repeat/synthesis.
            self.emit_ff(device_id);
            return Reply::ok(id, json!({}));
        }
        self.ff_insert_playing(device_id, eid, state);
        if !self.emit_ff(device_id) {
            self.ff_remove_playing(device_id, eid);
            return Reply::err(id, EIO, "rumble delivery failed");
        }
        Reply::ok(id, json!({}))
    }

    /// Route an FF rumble to a UHID session using that profile's output
    /// report encoding (Switch Pro 0x10, or hid-playstation layouts).
    /// Returns false if the session is gone or the queue rejects the output.
    fn push_uhid_rumble(&mut self, device_id: u32, strong: u16, weak: u16) -> bool {
        if let Some(&sid) = self.uhid_device_session.get(&device_id) {
            let kind = match self.uhid_devices.get(&sid) {
                Some(sess) => sess.kind,
                None => return false,
            };
            let out = match kind {
                UhidKind::SwitchPro => switch_pro::encode_rumble_output(strong, weak).to_vec(),
                UhidKind::Ps(ps_kind) => {
                    let state = self.uhid_ps_sessions.entry(sid).or_default();
                    playstation::encode_rumble_output(ps_kind, strong, weak, state)
                }
            };
            match uhid::serialize_output(&out) {
                Some(ev) => self.uhid.push_output(sid, &ev),
                None => false,
            }
        } else {
            true
        }
    }

    fn send_uinput(&self, device_id: u32, etype: u16, code: u16, value: u32) -> bool {
        if let Some(d) = self.devices.get(&device_id) {
            if let Some(fd) = &d.uinput_chan {
                let pkt = encode_event(monotonic_ns(), etype, code, value as i32);
                let n = unsafe { libc::send(fd.as_raw_fd(), pkt.as_ptr() as *const _, pkt.len(), libc::MSG_DONTWAIT | libc::MSG_NOSIGNAL) };
                return n == pkt.len() as isize;
            }
            return false;
        }
        if let Some(recipient) = self.ff_recipient(device_id) {
            if let Some(pd) = self.persistent.get(&device_id) {
                if let Some(fd) = pd.producers.get(&recipient).and_then(|l| l.token_fd.as_ref()) {
                    let pkt = encode_event(monotonic_ns(), etype, code, value as i32);
                    let n = unsafe { libc::send(fd.as_raw_fd(), pkt.as_ptr() as *const _, pkt.len(), libc::MSG_DONTWAIT | libc::MSG_NOSIGNAL) };
                    return n == pkt.len() as isize;
                }
            }
        }
        false
    }

    #[allow(dead_code)] // reserved: uinput channel handoff
    fn op_set_uinput_chan(&mut self, conn_id: u64, id: u32, value: &Value, mut fds: Vec<OwnedFd>) -> Reply {
        let device_id = as_u32(get(value, "device_id")).unwrap_or(0);
        let owned = self.conns.get(&conn_id).map(|c| c.owned.contains(&device_id)).unwrap_or(false);
        if !owned { return Reply::err(id, EACCES, "device not owned"); }
        let fd = match fds.drain(..).next() { Some(fd) => fd, None => return Reply::err(id, EPROTO, "missing fd") };
        if let Some(d) = self.devices.get_mut(&device_id) {
            if d.uinput_chan.is_some() { return Reply::err(id, EEXIST, "channel already set"); }
            d.uinput_chan = Some(fd);
        }
        Reply::ok(id, json!({}))
    }

    fn op_ff_gain(&mut self, conn_id: u64, id: u32, value: &Value) -> Reply {
        let handle_id = as_u32(get(value, "handle_id")).unwrap_or(0);
        let gain = as_u32(get(value, "gain")).unwrap_or(0).min(65535) as u16;
        let device_id = match self.handles.get(&handle_id) {
            Some(h) if h.conn_id == conn_id => h.device_id,
            _ => return Reply::err(id, EBADF, "unknown handle"),
        };
        if !self.ff_set_gain(device_id, gain) {
            return Reply::err(id, ENOENT, "device removed");
        }
        // For a uinput device the producer's ff-memless engine is
        // authoritative: forward the new gain as EV_FF/FF_GAIN so it
        // replays the combination with the new gain (kernel ml_ff_set_gain).
        let is_uinput = self.ff_route(device_id).map(|r| r.2).unwrap_or(false);
        if is_uinput && !self.send_uinput(device_id, 0x15, 0x60 /* FF_GAIN */, gain as u32) {
            return Reply::err(id, EIO, "uinput channel failed");
        }
        // ml_ff_set_gain: clear PLAYING and replay the combination of all
        // due effects with the new gain applied once per effect.
        if !self.emit_ff(device_id) {
            return Reply::err(id, EIO, "rumble delivery failed");
        }
        Reply::ok(id, json!({}))
    }

    fn close_handle(&mut self, handle_id: u32) {
        if let Some(handle) = self.handles.remove(&handle_id) {
            if handle.persistent {
                if let Some(pd) = self.persistent.get_mut(&handle.device_id) {
                    pd.handles.retain(|h| *h != handle_id);
                }
                if let Some(conn) = self.conns.get_mut(&handle.conn_id) {
                    conn.handles.retain(|h| *h != handle_id);
                }
                handle.q.close();
                return;
            }
            let mut feedback: Option<(u64, u32, u16, u16)> = None;
            let mut uinput_stops: Vec<u32> = Vec::new();
            if let Some(device) = self.devices.get_mut(&handle.device_id) {
                device.handles.retain(|h| *h != handle_id);
                let is_uinput = device.uinput;
                let owned: Vec<u32> = device.effects.iter()
                    .filter(|(_, e)| e.owner == handle_id)
                    .map(|(id, _)| *id).collect();
                for id in owned {
                    if is_uinput { uinput_stops.push(id); }
                    device.effects.remove(&id);
                    device.playing.remove(&id);
                }
                // Remaining effects recombine (per-effect gain, saturating
                // sum); only PLAYING effects contribute, matching ff_combined
                // / ml_combine_effects.
                let (mut cs, mut cw) = (0u32, 0u32);
                for st in device.playing.values() {
                    if !st.playing {
                        continue;
                    }
                    cs = cs.saturating_add(apply_gain(st.strong, device.gain) as u32);
                    cw = cw.saturating_add(apply_gain(st.weak, device.gain) as u32);
                }
                let producer = device.producer;
                let did = device.desc.id;
                feedback = Some((producer, did, cs.min(65535) as u16, cw.min(65535) as u16));
            }
            // Consumer abnormal exit: strictly stop the effects it owned on the
            // uinput channel so the physical producer does not keep rumbling.
            for id in uinput_stops {
                if !self.send_uinput(handle.device_id, 0x15, id as u16, 0) {
                    eprintln!("ff consumer-close stop delivery failed did={} eid={}", handle.device_id, id);
                }
            }
            // Switch Pro: emit the remaining rumble (or zero) to the session.
            if let Some((_, did, s, w)) = feedback {
                if self.uhid_device_session.contains_key(&did) {
                    self.push_uhid_rumble(did, s, w);
                }
            }
            if let Some(conn) = self.conns.get_mut(&handle.conn_id) {
                conn.handles.retain(|h| *h != handle_id);
            }
            let rids: Vec<u32> = self.devices.get(&handle.device_id)
                .map(|d| d.pending.iter().filter(|(_, p)| p.owner == handle_id).map(|(r, _)| *r).collect())
                .unwrap_or_default();
            for rid in rids {
                if let Some(p) = self.devices.get_mut(&handle.device_id).and_then(|d| d.pending.remove(&rid)) {
                    eprintln!("reclaim did={} rid={} handle={}", handle.device_id, rid, handle_id);
                    let mut g = p.done.0.lock().unwrap();
                    *g = Some((-19, None));
                    p.done.1.notify_one();
                }
            }
            if let Some((producer, did, s, w)) = feedback {
                self.send_feedback(producer, did, s, w);
            }
            handle.q.close();
        }
    }

    fn notify_add(&self, device_id: u32, rev: u64) {
        let desc = match self.descriptor_json(device_id) {
            Some(d) => d,
            None => return,
        };
        let packet = json!({"event": "add", "revision": rev.to_string(), "descriptor": desc});
        self.broadcast(packet.to_string().into_bytes());
    }

    fn notify_remove(&self, device_id: u32, desc: &DescOut, rev: u64) {
        let _ = device_id;
        let packet = json!({
            "event": "remove",
            "revision": rev.to_string(),
            "descriptor": serde_json::to_value(desc).unwrap(),
        });
        self.broadcast(packet.to_string().into_bytes());
    }

    fn broadcast(&self, packet: Vec<u8>) {
        for monitor in self.monitors.values() {
            monitor.q.push(&[packet.clone()]);
        }
    }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn uuid_v4() -> String {
    // Random-ish epoch identifier; uniqueness only needs to hold per daemon.
    let mut buf = [0u8; 16];
    let mut f = std::fs::File::open("/dev/urandom").ok();
    if let Some(ref mut f) = f {
        let _ = f.read_exact(&mut buf);
    }
    if buf.iter().all(|b| *b == 0) {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        buf[..8].copy_from_slice(&now.as_nanos().to_le_bytes()[..8]);
    }
    buf[6] = (buf[6] & 0x0f) | 0x40;
    buf[8] = (buf[8] & 0x3f) | 0x80;
    format!(
        "{:02x}{:02x}{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
        buf[0], buf[1], buf[2], buf[3], buf[4], buf[5], buf[6], buf[7], buf[8], buf[9], buf[10],
        buf[11], buf[12], buf[13], buf[14], buf[15]
    )
}

fn monotonic_ms() -> u64 {
    monotonic_ns() / 1_000_000
}

/// Apply a gain (0..65535) to a raw rumble magnitude exactly once.
fn apply_gain(raw: u16, gain: u16) -> u16 {
    ((raw as u32 * gain as u32) / 65535).min(65535) as u16
}

fn monotonic_ns() -> u64 {
    let now = std::time::Instant::now();
    // CLOCK_MONOTONIC via libc for a stable epoch-independent value.
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    unsafe {
        libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts);
    }
    let _ = now;
    (ts.tv_sec as u64) * 1_000_000_000 + ts.tv_nsec as u64
}

fn encode_event(ts: u64, etype: u16, code: u16, value: i32) -> Vec<u8> {
    let mut buf = Vec::with_capacity(16);
    buf.extend_from_slice(&ts.to_le_bytes());
    buf.extend_from_slice(&etype.to_le_bytes());
    buf.extend_from_slice(&code.to_le_bytes());
    buf.extend_from_slice(&value.to_le_bytes());
    buf
}

fn parse_virtual_path(path: &str) -> Option<(u32, bool)> {
    let rest = path.strip_prefix("/dev/input/")?;
    if let Some(num) = rest.strip_prefix("event") {
        let n: u32 = num.parse().ok()?;
        if n < 1000 || (n - 1000) % 2 != 0 {
            return None;
        }
        return Some(((n - 1000) / 2 + 1, false));
    }
    if let Some(num) = rest.strip_prefix("js") {
        let n: u32 = num.parse().ok()?;
        if n < 1000 || (n - 1000) % 2 != 0 {
            return None;
        }
        return Some(((n - 1000) / 2 + 1, true));
    }
    None
}

fn socketpair_seqpacket() -> Option<(RawFd, RawFd)> {
    let mut fds = [0 as RawFd; 2];
    let rc = unsafe {
        libc::socketpair(
            libc::AF_UNIX,
            libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC,
            0,
            fds.as_mut_ptr(),
        )
    };
    if rc != 0 {
        None
    } else {
        Some((fds[0], fds[1]))
    }
}

fn recv_packet(fd: RawFd) -> (Vec<u8>, Vec<OwnedFd>) {
    let mut buf = vec![0u8; MAX_PACKET];
    let cmsg_bytes = unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32) as usize };
    let mut cmsg_slots: Vec<libc::cmsghdr> = vec![unsafe { std::mem::zeroed() }; (cmsg_bytes + std::mem::size_of::<libc::cmsghdr>() - 1) / std::mem::size_of::<libc::cmsghdr>()];
    let cmsg_len = cmsg_bytes;
    let mut iov = libc::iovec { iov_base: buf.as_mut_ptr() as *mut libc::c_void, iov_len: buf.len() };
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsg_slots.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = cmsg_len as _;
    let n = unsafe { libc::recvmsg(fd, &mut msg, libc::MSG_CMSG_CLOEXEC) };
    if n < 0 {
        return (Vec::new(), Vec::new());
    }
    let mut fds: Vec<OwnedFd> = Vec::new();
    if msg.msg_controllen > 0 {
        unsafe {
            let mut cmsgp = libc::CMSG_FIRSTHDR(&msg);
            while !cmsgp.is_null() {
                if (*cmsgp).cmsg_level == libc::SOL_SOCKET && (*cmsgp).cmsg_type == libc::SCM_RIGHTS {
                    let data = libc::CMSG_DATA(cmsgp) as *mut RawFd;
                    let count = ((*cmsgp).cmsg_len as usize - libc::CMSG_LEN(0) as usize)
                        / std::mem::size_of::<RawFd>();
                    for i in 0..count {
                        let fd = *data.add(i);
                        if fd >= 0 {
                            fds.push(OwnedFd::from_raw_fd(fd));
                        }
                    }
                }
                cmsgp = libc::CMSG_NXTHDR(&msg, cmsgp);
            }
        }
    }
    if n == 0 || (msg.msg_flags & (libc::MSG_CTRUNC | libc::MSG_TRUNC)) != 0 {
        drop(fds);
        return (Vec::new(), Vec::new());
    }
    buf.truncate(n as usize);
    (buf, fds)
}

fn send_reply(fd: RawFd, reply: Reply) {
    let data = reply.value.to_string().into_bytes();
    if reply.fds.is_empty() {
        let mut off = 0;
        while off < data.len() {
            let n = unsafe {
                libc::send(fd, data[off..].as_ptr() as *const libc::c_void, data.len() - off, 0)
            };
            if n <= 0 {
                return;
            }
            off += n as usize;
        }
        return;
    }
    let mut iov = libc::iovec { iov_base: data.as_ptr() as *mut libc::c_void, iov_len: data.len() };
    let cmsg_bytes = unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32 * reply.fds.len() as u32) as usize };
    let mut cmsg_slots: Vec<libc::cmsghdr> = vec![unsafe { std::mem::zeroed() }; (cmsg_bytes + std::mem::size_of::<libc::cmsghdr>() - 1) / std::mem::size_of::<libc::cmsghdr>()];
    let cmsg_len = cmsg_bytes;
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsg_slots.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = cmsg_len as _;
    let header = unsafe { libc::CMSG_FIRSTHDR(&msg) };
    if !header.is_null() {
        unsafe {
            (*header).cmsg_level = libc::SOL_SOCKET;
            (*header).cmsg_type = libc::SCM_RIGHTS;
            (*header).cmsg_len = libc::CMSG_LEN(reply.fds.len() as u32 * std::mem::size_of::<RawFd>() as u32) as _;
            let data = libc::CMSG_DATA(header) as *mut RawFd;
            for (i, fd) in reply.fds.iter().enumerate() {
                *data.add(i) = *fd;
            }
        }
    }
    let n = unsafe { libc::sendmsg(fd, &msg, 0) };
    for fd in reply.fds {
        unsafe { libc::close(fd) };
    }
    let _ = n;
}

// Named KEY_* code ranges from the kernel input-event-codes.h (1..KEY_MAX-1),
// Matching what libvirtualhid's Linux backend actually advertises for a
// keyboard: every key code in 1..766 (KEY_MAX = 0x2ff).  This range includes
// the BTN_* and unnamed codes; libvirtualhid sets UI_SET_KEYBIT for all of
// them.  The persistent keyboard therefore advertises the same full range so a
// real producer's declared set is a subset of (in practice equal to) it.
const KEY_RANGES: &[(u16, u16)] = &[(1, 766)];

fn keyboard_profile() -> DescIn {
    // Advertise the full 1..766 key range that libvirtualhid advertises.
    let mut keys: Vec<u16> = Vec::new();
    for &(lo, hi) in KEY_RANGES {
        for c in lo..=hi {
            keys.push(c);
        }
    }
    DescIn {
        kind: KIND_KEYBOARD,
        name: "Virtual Keyboard".to_string(),
        phys: None,
        uniq: None,
        bustype: 0x03,
        vendor: 0x1234,
        product: 0x5678,
        version: 1,
        keys,
        abs: Vec::new(),
        rel: Vec::new(),
        msc: Vec::new(),
        props: Vec::new(),
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

// Mouse capability reference (libvirtualhid Linux backend):
//   buttons: BTN_LEFT..BTN_EXTRA (272..276)
//   relative: REL_X, REL_Y, REL_WHEEL, REL_HWHEEL + hi-res variants
//   absolute: ABS_X, ABS_Y range 0..65535
fn mouse_rel_profile() -> DescIn {
    DescIn {
        kind: KIND_MOUSE_REL,
        name: "Virtual Relative Mouse".to_string(),
        phys: None,
        uniq: None,
        bustype: 0x03,
        vendor: 0x1234,
        product: 0x5679,
        version: 1,
        keys: vec![272, 273, 274, 275, 276],
        abs: Vec::new(),
        rel: vec![0, 1, 6, 8, 11, 12],
        msc: Vec::new(),
        props: vec![0x00], // INPUT_PROP_POINTER
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

fn mouse_abs_profile() -> DescIn {
    let abs = vec![
        AbsDescIn { code: 0, min: 0, max: 65535, fuzz: 0, flat: 0, resolution: 0, initial: 0 },
        AbsDescIn { code: 1, min: 0, max: 65535, fuzz: 0, flat: 0, resolution: 0, initial: 0 },
    ];
    DescIn {
        kind: KIND_MOUSE_ABS,
        name: "Virtual Absolute Mouse".to_string(),
        phys: None,
        uniq: None,
        bustype: 0x03,
        vendor: 0x1234,
        product: 0x567a,
        version: 1,
        keys: vec![272, 273, 274, 275, 276],
        abs,
        rel: vec![6, 8, 11, 12], // wheel only (no REL_X/Y for absolute)
        msc: Vec::new(),
        props: vec![0x01], // INPUT_PROP_DIRECT
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

// Canonical profile lookup by name.  Returns the built-in descriptor whose
// kind + capability set is the source of truth for attach verification.
fn persist_profile(name: &str) -> Option<DescIn> {
    match name {
        PROFILE_KEYBOARD => Some(keyboard_profile()),
        PROFILE_MOUSE_REL => Some(mouse_rel_profile()),
        PROFILE_MOUSE_ABS => Some(mouse_abs_profile()),
        PROFILE_GAMEPAD0 => {
            let mut d = xbox360_profile();
            d.name = "Virtual Gamepad 0".to_string();
            Some(d)
        }
        _ => None,
    }
}

// Fixed path -> canonical profile name.
fn persist_path_profile(path: &str) -> Option<&'static str> {
    // SDL evdev discovery only scans /dev/input/event<N>; the gamepad slot0
    // is also reachable under its evdev minor alias (200006 = persist
    // minor base + 2*slot3) so SDL enumeration can find it.
    if path == "/dev/input/event200006" {
        return Some(PROFILE_GAMEPAD0);
    }
    match path {
        PATH_KEYBOARD => Some(PROFILE_KEYBOARD),
        PATH_MOUSE_REL => Some(PROFILE_MOUSE_REL),
        PATH_MOUSE_ABS => Some(PROFILE_MOUSE_ABS),
        PATH_GAMEPAD0 => Some(PROFILE_GAMEPAD0),
        _ => None,
    }
}

// Fixed evdev minor for a persistent profile (creation-order independent).
fn persist_minor(profile: &str) -> u64 {
    let slot = match profile {
        PROFILE_KEYBOARD => 0u64,
        PROFILE_MOUSE_REL => 1,
        PROFILE_MOUSE_ABS => 2,
        PROFILE_GAMEPAD0 => 3,
        _ => 0,
    };
    PERSIST_MINOR_BASE + 2 * slot
}

// Dynamic evdev minor for a dynamic device id.
fn dynamic_minor(device_id: u32) -> u64 {
    1000 + 2 * (device_id as u64 - 1)
}

// P10 3d: Switch Pro internal device descriptors (BUS_BLUETOOTH, native id).
fn switch_pro_init_outputs() -> Vec<Vec<u8>> {
    // The Stage 3e init subcommands as raw 0x01 HID reports (the caller wraps
    // them in the formal uhid_output_req via uhid::serialize_output):
    // device info (0x02), report mode 0x30 (0x03), IMU enable (0x40),
    // vibration enable (0x48).  Layout: 0x01 packet_num rumble[8] subcmd data[].
    let subs: [(u8, &[u8]); 4] = [(0x02, &[]), (0x03, &[0x30]), (0x40, &[0x01]), (0x48, &[0x01])];
    let mut out = Vec::with_capacity(subs.len());
    for (sub, data) in subs {
        let mut o = vec![0u8; 11 + data.len()];
        o[0] = 0x01;
        o[10] = sub;
        if !data.is_empty() {
            o[11..].copy_from_slice(data);
        }
        out.push(o);
    }
    out
}

fn switch_pro_gamepad_desc(vendor: u32, product: u32, uniq: String) -> DescIn {
    let keys: Vec<u16> = vec![
        0x130, 0x131, 0x133, 0x134, 0x135, 0x136, 0x137, 0x138, 0x139, 0x13a, 0x13b, 0x13c,
        0x13d, 0x13e,
    ];
    let abs: Vec<AbsDescIn> = [
        (0x00, -32768, 32767, 0),
        (0x01, -32768, 32767, 0),
        (0x03, -32768, 32767, 0),
        (0x04, -32768, 32767, 0),
        (0x10, -1, 1, 0),
        (0x11, -1, 1, 0),
    ]
    .iter()
    .map(|(code, min, max, res)| AbsDescIn {
        code: *code,
        min: *min,
        max: *max,
        fuzz: 0,
        flat: 0,
        resolution: *res,
        initial: 0,
    })
    .collect();
    DescIn {
        kind: KIND_GAMEPAD,
        name: "Nintendo Switch Pro Controller".to_string(),
        phys: None,
        uniq: Some(uniq),
        bustype: 0x05, // BUS_BLUETOOTH
        vendor: vendor as u16,
        product: product as u16,
        version: 0x8001,
        keys,
        abs,
        rel: Vec::new(),
        msc: Vec::new(),
        props: Vec::new(),
        // FF_RUMBLE + FF_GAIN: both are implemented (op_ff_play / op_ff_gain)
        // and the kernel's input_ff_create_memless advertises FF_GAIN.
        ff: vec![0x50, 0x60], // FF_RUMBLE, FF_GAIN
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        // Match kernel ff-memless FF_MEMLESS_EFFECTS (16).
        ff_effects_max: 16,
        uinput: false,
    }
}

fn switch_pro_sensor_desc(vendor: u32, product: u32, uniq: String) -> DescIn {
    let abs: Vec<AbsDescIn> = [
        (0x00, -32768, 32767, 4096),
        (0x01, -32768, 32767, 4096),
        (0x02, -32768, 32767, 4096),
        (0x03, -33_000_000, 33_000_000, 14247),
        (0x04, -33_000_000, 33_000_000, 14247),
        (0x05, -33_000_000, 33_000_000, 14247),
    ]
    .iter()
    .map(|(code, min, max, res)| AbsDescIn {
        code: *code,
        min: *min,
        max: *max,
        fuzz: 0,
        flat: 0,
        resolution: *res,
        initial: 0,
    })
    .collect();
    DescIn {
        kind: KIND_GAMEPAD,
        name: "Motion Sensor".to_string(),
        phys: None,
        uniq: Some(uniq),
        bustype: 0x05,
        vendor: vendor as u16,
        product: product as u16,
        version: 0x8001,
        keys: Vec::new(),
        abs,
        rel: Vec::new(),
        msc: vec![4],  // MSC_TIMESTAMP
        props: vec![6], // INPUT_PROP_ACCELEROMETER (0x06)
        ff: Vec::new(),
        joy_buttons: Vec::new(),
        joy_axes: Vec::new(),
        ff_effects_max: 0,
        uinput: false,
    }
}

fn xbox360_profile() -> DescIn {
    let buttons: Vec<u16> = (0x130..=0x13A).collect();
    let axes = [
        (0x00, -32768, 32767),
        (0x01, -32768, 32767),
        (0x03, -32768, 32767),
        (0x04, -32768, 32767),
        (0x02, 0, 255),
        (0x05, 0, 255),
        (0x10, -1, 1),
        (0x11, -1, 1),
    ];
    let abs: Vec<AbsDescIn> = axes
        .iter()
        .map(|(code, min, max)| AbsDescIn {
            code: *code,
            min: *min,
            max: *max,
            fuzz: 0,
            flat: 0,
            resolution: 0,
            initial: 0,
        })
        .collect();
    DescIn {
        kind: 1,
        name: "Virtual Xbox 360 compatible gamepad".to_string(),
        phys: None,
        uniq: None,
        bustype: 0x03,
        vendor: 0x045e,
        product: 0x028e,
        version: 0x0114,
        keys: buttons,
        abs,
        rel: Vec::new(),
        msc: Vec::new(),
        props: Vec::new(),
        ff: vec![0x50],
        joy_buttons: (0..11).collect(),
        joy_axes: (0..8).collect(),
        ff_effects_max: 16,
        uinput: false,
    }
}

fn joydev_init_burst(device: &Device) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    for (index, _code) in device.desc.joy_buttons.iter().enumerate() {
        let value = if device.keys_down.contains(&device.desc.joy_buttons[index]) { 1 } else { 0 };
        out.push(encode_event(0, JS_EVENT_BUTTON | JS_EVENT_INIT, index as u16, value));
    }
    for (index, code) in device.desc.joy_axes.iter().enumerate() {
        let value = device.abs_values.get(code).copied().unwrap_or(0);
        out.push(encode_event(0, JS_EVENT_AXIS | JS_EVENT_INIT, index as u16, value));
    }
    out
}

// ---------------------------------------------------------------------------
// Server
// ---------------------------------------------------------------------------

fn peer_uid(fd: RawFd) -> Option<u32> {
    let mut cred = libc::ucred { pid: 0, uid: 0, gid: 0 };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let rc = unsafe {
        libc::getsockopt(
            fd,
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            &mut cred as *mut _ as *mut libc::c_void,
            &mut len,
        )
    };
    if rc == 0 {
        Some(cred.uid)
    } else {
        None
    }
}

fn serve(socket_path: &str) -> io::Result<()> {
    // Never overwrite a socket or file we do not own (§5.1).
    if let Ok(meta) = std::fs::symlink_metadata(socket_path) {
        let owned = meta.file_type().is_socket()
            && meta.uid() == unsafe { libc::getuid() }
            && meta.permissions().mode() & 0o777 == 0o600;
        if !owned {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "refusing to replace an existing socket we do not own",
            ));
        }
        let _ = std::fs::remove_file(socket_path);
    }
    let fd = unsafe { libc::socket(libc::AF_UNIX, libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let mut addr: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    addr.sun_family = libc::AF_UNIX as u16;
    let bytes = socket_path.as_bytes();
    if bytes.len() >= addr.sun_path.len() {
        unsafe { libc::close(fd) };
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "socket path too long"));
    }
    for (i, b) in bytes.iter().enumerate() {
        addr.sun_path[i] = *b as libc::c_char;
    }
    let rc = unsafe {
        libc::bind(
            fd,
            &addr as *const _ as *const libc::sockaddr,
            std::mem::size_of::<libc::sockaddr_un>() as libc::socklen_t,
        )
    };
    if rc != 0 {
        unsafe { libc::close(fd) };
        return Err(io::Error::last_os_error());
    }
    unsafe {
        libc::chmod(socket_path.as_ptr() as *const libc::c_char, 0o600);
    }
    if unsafe { libc::listen(fd, 64) } != 0 {
        unsafe { libc::close(fd) };
        return Err(io::Error::last_os_error());
    }
    let broker = Arc::new(Mutex::new(Broker::new()));
    let timer_cv = Arc::new(Condvar::new());
    let timer_broker = Arc::clone(&broker);
    let timer_wake = Arc::clone(&timer_cv);
    std::thread::spawn(move || loop {
        let b = timer_broker.lock().unwrap();
        let next_deadline = b.devices.values()
            .flat_map(|d| d.playing.values().filter_map(|st| {
                if st.playing { st.stop_at } else { Some(st.play_at) }
            }))
            .min();
        let now = Instant::now();
        let wait_dur = match next_deadline {
            Some(t) if t > now => (t - now).min(Duration::from_millis(100)),
            Some(_) => Duration::from_millis(1),
            None => Duration::from_millis(100),
        };
        // Early wake-up: ff_play/stop notify timer_wake so a new, earlier
        // deadline is recomputed immediately instead of after the full sleep.
        let (mut b, _) = timer_wake.wait_timeout(b, wait_dur).unwrap();
        b.check_timers();
    });
    let daemon_uid = unsafe { libc::getuid() };
    loop {
        let client = unsafe { libc::accept4(fd, std::ptr::null_mut(), std::ptr::null_mut(), libc::SOCK_CLOEXEC) };
        if client < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(io::Error::last_os_error());
        }
        let uid = peer_uid(client).unwrap_or(u32::MAX);
        if uid != daemon_uid {
            unsafe { libc::close(client) };
            continue;
        }
        let stream = unsafe { UnixStream::from_raw_fd(client) };
        let broker = Arc::clone(&broker);
        let timer_cv = Arc::clone(&timer_cv);
        std::thread::spawn(move || handle_connection(broker, stream, timer_cv));
    }
}

fn handle_connection(broker: Arc<Mutex<Broker>>, stream: UnixStream, timer_cv: Arc<Condvar>) {
    let fd = stream.as_raw_fd();
    let conn_id = {
        let mut b = broker.lock().unwrap();
        match b.add_conn(0, Role::Producer) {
            Some(id) => id,
            None => return,
        }
    };
    // The first packet must be hello; until then the role is provisional.
    let mut established = false;
    loop {
        let (packet, fds) = recv_packet(fd);
        if fds.len() > 4 {
            drop(fds);
            let reply = Reply::err(0, EPROTO, "too many fds");
            send_reply(fd, reply);
            break;
        }
        if packet.is_empty() {
            drop(fds);
            break;
        }
        if packet.len() > MAX_CONTROL_MESSAGE {
            let reply = Reply::err(0, EPROTO, "packet too large");
            send_reply(fd, reply);
            break;
        }
        let reply = {
            let mut b = broker.lock().unwrap();
            if !established {
                let value: Value = match serde_json::from_slice(&packet) {
                    Ok(v) => v,
                    Err(_) => {
                        let r = Reply::err(0, EPROTO, "invalid json");
                        drop(b);
                        send_reply(fd, r);
                        break;
                    }
                };
                let role = get(&value, "role").and_then(|v| v.as_str()).and_then(Role::parse);
                match role {
                    Some(role) => {
                        if let Some(c) = b.conns.get_mut(&conn_id) {
                            c.role = role;
                        }
                        established = true;
                    }
                    None => {
                        let r = Reply::err(0, EPROTO, "first packet must be hello");
                        drop(b);
                        send_reply(fd, r);
                        break;
                    }
                }
            }
            let r = b.dispatch(conn_id, &packet, fds);
            // Wake the timer thread early so a newly scheduled/earlier FF
            // deadline is recomputed without waiting out the current sleep.
            timer_cv.notify_one();
            r
        };
        if let Some(done) = reply.wait {
            let (lock, cv) = &*done;
            let mut g = lock.lock().unwrap();
            let deadline = Instant::now() + Duration::from_secs(2);
            let mut aborted = false;
            while g.is_none() {
                let now = Instant::now();
                if now >= deadline { break; }
                let remaining = deadline - now;
                let wait = remaining.min(Duration::from_millis(50));
                let (ng, _) = cv.wait_timeout(g, wait).unwrap();
                g = ng;
                if g.is_some() { break; }
                let mut pfd = libc::pollfd { fd, events: libc::POLLIN | libc::POLLRDHUP, revents: 0 };
                let prc = unsafe { libc::poll(&mut pfd, 1, 0) };
                if prc > 0 && (pfd.revents & (libc::POLLHUP | libc::POLLERR | libc::POLLRDHUP)) != 0 {
                    aborted = true;
                    break;
                }
            }
            if aborted {
                eprintln!("abort conn={} did={} rid={}", conn_id, reply.wait_device.unwrap_or(0), reply.wait_rid.unwrap_or(0));
                break;
            }
            let mut result = g.clone();
            drop(g);

            if result.is_none() {
                result = settle_timeout(
                    &broker,
                    &done,
                    reply.wait_rid,
                    reply.wait_device,
                );
            }
            let rid_out = serde_json::from_slice::<Value>(&packet).ok().and_then(|v| as_u32(get(&v, "id"))).unwrap_or(0);
            match result {
                Some((0, Some(e))) => {
                    let eid = e.effect_id;
                    send_reply(fd, Reply::ok(rid_out, json!({"effect_id": eid})));
                }
                Some((0, None)) => send_reply(fd, Reply::ok(rid_out, json!({}))),
                Some((rc, None)) => send_reply(fd, Reply::err(rid_out, -rc, "uinput upload rejected")),
                _ => send_reply(fd, Reply::err(rid_out, EIO, "uinput upload failed")),
            }
            continue;
        }
        if let Some(done) = reply.wait_report {
            // Feature report: wait outside the broker lock (the lock was
            // dropped when the dispatch scope ended). Kernel-equivalent
            // 5s timeout; consumer disconnect aborts via poll HUP.
            let (lock, cv) = &*done;
            let mut g = lock.lock().unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            let mut aborted = false;
            while g.is_none() {
                let now = Instant::now();
                if now >= deadline { break; }
                let remaining = deadline - now;
                let wait = remaining.min(Duration::from_millis(50));
                let (ng, _) = cv.wait_timeout(g, wait).unwrap();
                g = ng;
                if g.is_some() { break; }
                let mut pfd = libc::pollfd { fd, events: libc::POLLIN | libc::POLLRDHUP, revents: 0 };
                let prc = unsafe { libc::poll(&mut pfd, 1, 0) };
                if prc > 0 && (pfd.revents & (libc::POLLHUP | libc::POLLERR | libc::POLLRDHUP)) != 0 {
                    aborted = true;
                    break;
                }
            }
            let result = g.clone();
            drop(g);
            if aborted {
                break;
            }
            let rid_out = serde_json::from_slice::<Value>(&packet).ok().and_then(|v| as_u32(get(&v, "id"))).unwrap_or(0);
            match result {
                Some((0, data)) => {
                    let hex: String = data.iter().map(|b| format!("{:02x}", b)).collect();
                    send_reply(fd, Reply::ok(rid_out, json!({"size": data.len(), "data_hex": hex})));
                }
                Some((errno, _)) => {
                    send_reply(fd, Reply::err(rid_out, errno, "feature report failed"));
                }
                None => {
                    if let (Some(sid), rid2) = (reply.wait_sid, reply.wait_report_id) {
                        broker.lock().unwrap().feature_expire(sid, rid2);
                    }
                    send_reply(fd, Reply::err(rid_out, EIO, "feature report timed out"));
                }
            }
            continue;
        }
        send_reply(fd, reply);
    }
    broker.lock().unwrap().remove_conn(conn_id);
}

fn main() {
    let mut socket_path = std::env::var("VINPUT_SOCKET").unwrap_or_else(|_| {
        let runtime = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".to_string());
        format!("{}/libvirtualinput/control.sock", runtime)
    });
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "--socket" {
            if let Some(p) = args.next() {
                socket_path = p;
            }
        }
    }
    if let Some(parent) = std::path::Path::new(&socket_path).parent() {
        let _ = std::fs::create_dir_all(parent);
        let _ = std::fs::set_permissions(
            parent,
            std::fs::Permissions::from_mode(0o700),
        );
    }
    let sock = socket_path.clone();
    let handle = std::thread::spawn(move || {
        if let Err(e) = serve(&sock) {
            eprintln!("vinputd: {e}");
            std::process::exit(1);
        }
    });
    let _ = handle.join();
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn init_late_ack_is_failed_not_ready() {
        let mut q = VecDeque::new();
        q.push_back((1, 100));
        // ACK arrives after the deadline (now=200) but before the timer runs.
        assert_eq!(init_on_reply(&mut q, 1, true, 200), InitStep::Failed);
    }

    #[test]
    fn init_all_ack_ready() {
        let mut q = VecDeque::new();
        q.push_back((1, 1000));
        q.push_back((2, 1000));
        assert_eq!(init_on_reply(&mut q, 1, true, 500), InitStep::None);
        assert_eq!(init_on_reply(&mut q, 2, true, 500), InitStep::Ready);
    }

    #[test]
    fn init_nack_failed() {
        let mut q = VecDeque::new();
        q.push_back((1, 1000));
        assert_eq!(init_on_reply(&mut q, 1, false, 500), InitStep::Failed);
    }

    #[test]
    fn init_unknown_and_duplicate_none() {
        let mut q = VecDeque::new();
        q.push_back((1, 1000));
        assert_eq!(init_on_reply(&mut q, 9, true, 500), InitStep::None); // unknown
        assert_eq!(init_on_reply(&mut q, 1, true, 500), InitStep::Ready); // only required
        assert_eq!(init_on_reply(&mut q, 1, true, 500), InitStep::None); // duplicate
    }

    #[test]
    fn init_expired_detected() {
        let mut q = VecDeque::new();
        q.push_back((1, 100));
        assert!(init_expired(&q, 200));
        assert!(!init_expired(&q, 50));
    }

    #[test]
    fn gain_sequence_single_application() {
        let raw = 24576u16;
        // 100% -> 50% -> 0% -> 100%, applied exactly once each time.
        assert_eq!(apply_gain(raw, 65535), 24576);
        assert_eq!(apply_gain(raw, 32768), 12288);
        assert_eq!(apply_gain(raw, 0), 0);
        assert_eq!(apply_gain(raw, 65535), 24576);
        // Double application must differ from single (no double scaling).
        assert_ne!(
            apply_gain(apply_gain(raw, 32768), 32768),
            apply_gain(raw, 32768)
        );
    }

    #[test]
    fn golden_event_packet() {
        let p = encode_event(1, EV_KEY, 304, 1);
        assert_eq!(p.len(), 16);
        assert_eq!(hex(&p), "01000000000000000100300101000000");
    }

    fn hex(b: &[u8]) -> String {
        b.iter().map(|x| format!("{:02x}", x)).collect()
    }

    #[test]
    fn virtual_path_parsing() {
        assert_eq!(parse_virtual_path("/dev/input/event1000"), Some((1, false)));
        assert_eq!(parse_virtual_path("/dev/input/event1002"), Some((2, false)));
        assert_eq!(parse_virtual_path("/dev/input/event1001"), None);
        assert_eq!(parse_virtual_path("/dev/input/event999"), None);
        assert_eq!(parse_virtual_path("/dev/input/event1000.bak"), None);
        assert_eq!(parse_virtual_path("/dev/input/js1000"), Some((1, true)));
        assert_eq!(parse_virtual_path("/dev/input/js1001"), None);
    }

    #[test]
    fn xbox360_profile_is_valid() {
        let d = xbox360_profile();
        assert!(d.validate().is_ok());
        assert_eq!(d.keys.len(), 11);
        assert_eq!(d.abs.len(), 8);
        assert_eq!(d.joy_buttons.len(), 11);
        assert_eq!(d.joy_axes.len(), 8);
        assert_eq!(d.vendor, 0x045e);
        assert_eq!(d.product, 0x028e);
    }

    fn xorshift(state: &mut u64) -> u64 {
        let mut x = *state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        *state = x;
        x
    }

    #[test]
    fn dispatch_never_panics_on_garbage() {
        let mut b = Broker::new();
        let id = b.add_conn(0, Role::Admin).unwrap();
        let mut state = 0x1234_5678_9abc_def0u64;
        for len in 0..96usize {
            for _ in 0..40 {
                let mut buf = vec![0u8; len];
                for byte in buf.iter_mut() {
                    *byte = (xorshift(&mut state) & 0xff) as u8;
                }
                let _ = b.dispatch(id, &buf, Vec::new());
            }
        }
        // Truncations of a valid request must be rejected, not panic.
        let valid = br#"{"v":1,"id":1,"op":"create_profile","profile":"xbox360-compatible-v1"}"#;
        for end in 0..valid.len() {
            let _ = b.dispatch(id, &valid[..end], Vec::new());
        }
        // Unknown fields and wrong types.
        let extras: &[&[u8]] = &[
            br#"{"v":1,"id":1,"op":"list","x":1}"#,
            br#"{"v":1,"id":1,"op":"submit","device_id":"x","events":[]}"#,
            br#"{"v":1,"id":1,"op":"create","descriptor":{"kind":1}}"#,
            br#"{"v":2,"id":1,"op":"list"}"#,
        ];
        for extra in extras {
            let _ = b.dispatch(id, extra, Vec::new());
        }
    }

    fn open_null() -> RawFd {
        let c = std::ffi::CString::new("/dev/null").unwrap();
        unsafe { libc::open(c.as_ptr(), libc::O_RDONLY) }
    }

    fn fd_count() -> usize {
        std::fs::read_dir("/proc/self/fd").expect("fd_count").count()
    }

    fn thread_count() -> usize {
        let s = std::fs::read_to_string("/proc/self/status").expect("status");
        for line in s.lines() {
            if let Some(rest) = line.strip_prefix("Threads:") {
                return rest.trim().parse().unwrap_or(0);
            }
        }
        0
    }

    // Read the next EV_FF (0x15) event from a uinput channel, skipping control
    // (0x0101) upload/erase messages. Returns None on timeout.
    fn recv_ff(fd: RawFd, timeout_ms: u64) -> Option<(u16, i32)> {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() { return None; }
            let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
            let prc = unsafe { libc::poll(&mut pfd, 1, remaining.as_millis() as i32) };
            if prc <= 0 { return None; }
            let (pkt, _) = recv_packet(fd);
            if pkt.len() < 16 { continue; }
            let etype = u16::from_le_bytes([pkt[8], pkt[9]]);
            if etype != 0x15 { continue; }
            let code = u16::from_le_bytes([pkt[10], pkt[11]]);
            let value = i32::from_le_bytes([pkt[12], pkt[13], pkt[14], pkt[15]]);
            return Some((code, value));
        }
    }

    /// Read the next input_event (type, code, value) from a uinput channel.
    /// Returns None on timeout.
    fn recv_event(fd: RawFd, timeout_ms: u64) -> Option<(u16, u16, i32)> {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() { return None; }
            let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
            let prc = unsafe { libc::poll(&mut pfd, 1, remaining.as_millis() as i32) };
            if prc <= 0 { return None; }
            let (pkt, _) = recv_packet(fd);
            if pkt.len() < 16 { continue; }
            let etype = u16::from_le_bytes([pkt[8], pkt[9]]);
            let code = u16::from_le_bytes([pkt[10], pkt[11]]);
            let value = i32::from_le_bytes([pkt[12], pkt[13], pkt[14], pkt[15]]);
            return Some((etype, code, value));
        }
    }

    /// Drain all currently-queued input_events from a uinput channel.
    fn drain_events(fd: RawFd) -> Vec<(u16, u16, i32)> {
        let mut out = Vec::new();
        loop {
            let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
            let prc = unsafe { libc::poll(&mut pfd, 1, 0) };
            if prc <= 0 { break; }
            let (pkt, _) = recv_packet(fd);
            if pkt.len() < 16 { continue; }
            let etype = u16::from_le_bytes([pkt[8], pkt[9]]);
            let code = u16::from_le_bytes([pkt[10], pkt[11]]);
            let value = i32::from_le_bytes([pkt[12], pkt[13], pkt[14], pkt[15]]);
            out.push((etype, code, value));
        }
        out
    }

    fn send_fds(sock: RawFd, fds: &[RawFd]) {
        let mut iov = libc::iovec { iov_base: b"x".as_ptr() as *mut _, iov_len: 1 };
        let cmsg_bytes = unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32 * fds.len() as u32) as usize };
        let mut cmsg_slots: Vec<libc::cmsghdr> = vec![unsafe { std::mem::zeroed() }; (cmsg_bytes + std::mem::size_of::<libc::cmsghdr>() - 1) / std::mem::size_of::<libc::cmsghdr>()];
        let cmsg_len = cmsg_bytes;
        let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
        msg.msg_iov = &mut iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsg_slots.as_mut_ptr() as *mut _;
        msg.msg_controllen = cmsg_len as _;
        let h = unsafe { libc::CMSG_FIRSTHDR(&msg) };
        unsafe {
            (*h).cmsg_level = libc::SOL_SOCKET;
            (*h).cmsg_type = libc::SCM_RIGHTS;
            (*h).cmsg_len = libc::CMSG_LEN(fds.len() as u32 * std::mem::size_of::<RawFd>() as u32) as _;
            let data = libc::CMSG_DATA(h) as *mut RawFd;
            for (i, fd) in fds.iter().enumerate() { *data.add(i) = *fd; }
        }
        unsafe { libc::sendmsg(sock, &msg, 0) };
    }

    #[test]
    fn scm_rights_normal_and_ctrunc() {
        let mut sv = [0 as RawFd; 2];
        assert!(unsafe { libc::socketpair(libc::AF_UNIX, libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC, 0, sv.as_mut_ptr()) } == 0);
        let a = unsafe { UnixStream::from_raw_fd(sv[0]) };
        let b = unsafe { UnixStream::from_raw_fd(sv[1]) };
        let fds: Vec<RawFd> = (0..2).map(|_| open_null()).collect();
        send_fds(b.as_raw_fd(), &fds);
        let (data, got) = recv_packet(a.as_raw_fd());
        assert_eq!(data, b"x");
        assert_eq!(got.len(), 2);
        drop(got);
        for fd in fds { unsafe { libc::close(fd) }; }
        // Overflow the cmsg buffer: recv_packet must drop the received fds.
        let many: Vec<RawFd> = (0..4).map(|_| open_null()).collect();
        send_fds(b.as_raw_fd(), &many);
        let (data, got) = recv_packet(a.as_raw_fd());
        assert!(data.is_empty());
        assert!(got.is_empty());
        for fd in many { unsafe { libc::close(fd) }; }
    }

    // FD/thread leak checks measure process-global counts, so they must
    // run in a dedicated child process: under the default parallel test
    // harness, sibling tests' fds/threads appear as false leaks. The
    // child re-executes this single test with VINPUT_FDLEAK_CHILD set,
    // runs the scenario once, and prints FDLEAK_RESULT for the parent
    // to assert on. Assertions are unchanged (no relaxed slack).
    fn run_fdleak_child(test_name: &str, marker: &str) -> (usize, usize, usize, usize) {
        let exe = std::env::current_exe().expect("current_exe");
        let out = std::process::Command::new(exe)
            .args(["--exact", test_name, "--nocapture"])
            .env("VINPUT_FDLEAK_CHILD", marker)
            .output()
            .expect("spawn fdleak child");
        assert!(out.status.success(), "fdleak child failed: {}", String::from_utf8_lossy(&out.stderr));
        let text = String::from_utf8_lossy(&out.stdout);
        for line in text.lines() {
            if let Some(rest) = line.strip_prefix("FDLEAK_RESULT ") {
                let get = |k: &str| -> usize {
                    rest.split_whitespace()
                        .find_map(|kv| kv.strip_prefix(k))
                        .and_then(|v| v.parse().ok())
                        .expect("FDLEAK_RESULT field")
                };
                return (get("fd_before="), get("fd_after="), get("thr_before="), get("thr_after="));
            }
        }
        panic!("no FDLEAK_RESULT in child output: {text}");
    }

    fn scm_leak_scenario() {
        let mut sv = [0 as RawFd; 2];
        assert!(unsafe { libc::socketpair(libc::AF_UNIX, libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC, 0, sv.as_mut_ptr()) } == 0);
        let a = unsafe { UnixStream::from_raw_fd(sv[0]) };
        let b = unsafe { UnixStream::from_raw_fd(sv[1]) };
        let before = fd_count();
        for _ in 0..1000 {
            let fd = open_null();
            send_fds(b.as_raw_fd(), &[fd]);
            let (_, got) = recv_packet(a.as_raw_fd());
            drop(got);
            unsafe { libc::close(fd) };
        }
        let after = fd_count();
        println!("FDLEAK_RESULT fd_before={before} fd_after={after} thr_before=0 thr_after=0");
        assert!(after <= before + 2, "fd_count={after} before={before}");
    }

    #[test]
    fn scm_rights_no_fd_leak_on_garbage() {
        if std::env::var("VINPUT_FDLEAK_CHILD").as_deref() == Ok("scm") {
            scm_leak_scenario();
            return;
        }
        let (before, after, _, _) = run_fdleak_child("tests::scm_rights_no_fd_leak_on_garbage", "scm");
        assert!(after <= before + 2, "fd_count={after} before={before}");
    }

    fn setup_pending(erase: bool, existing: bool) -> (Arc<Mutex<Broker>>, u32, u32, Arc<(Mutex<Option<(i32, Option<Effect>)>>, Condvar)>) {
        let mut b = Broker::new();
        let conn = b.add_conn(0, Role::Producer).unwrap();
        let r = b.op_create_profile(conn, 1, &json!({"profile": "xbox360-compatible-v1"}));
        let did = r.value["result"]["device_id"].as_u64().unwrap() as u32;
        let eid = 0;
        if existing {
            let e = Effect { owner: 1, request_id: 99, effect_id: eid, strong: 1, weak: 2, length_ms: 10, delay_ms: 0 };
            b.devices.get_mut(&did).unwrap().effects.insert(eid, e);
        }
        let rid = 7;
        let done = Arc::new((Mutex::new(None), Condvar::new()));
        let e = Effect { owner: 1, request_id: rid, effect_id: eid, strong: 3, weak: 4, length_ms: 20, delay_ms: 0 };
        b.devices.get_mut(&did).unwrap().pending.insert(rid, Pending {
            effect_id: eid, owner: 1, effect: e, erase, done: Arc::clone(&done), result: None,
        });
        (Arc::new(Mutex::new(b)), did, rid, done)
    }

    fn end_upload(broker: &Arc<Mutex<Broker>>, did: u32, rid: u32, retval: i64) -> i32 {
        let mut b = broker.lock().unwrap();
        let conn = *b.conns.keys().next().unwrap();
        let v = json!({"device_id": did, "request_id": rid, "retval": retval});
        let r = b.op_ff_end_upload(conn, 1, &v);
        if r.value.get("ok").and_then(|x| x.as_bool()) == Some(true) { 0 } else { r.value["errno"].as_i64().unwrap_or(-1) as i32 }
    }

    fn end_erase(broker: &Arc<Mutex<Broker>>, did: u32, rid: u32, retval: i64) -> i32 {
        let mut b = broker.lock().unwrap();
        let conn = *b.conns.keys().next().unwrap();
        let v = json!({"device_id": did, "request_id": rid, "retval": retval});
        let r = b.op_ff_end_erase(conn, 1, &v);
        if r.value.get("ok").and_then(|x| x.as_bool()) == Some(true) { 0 } else { r.value["errno"].as_i64().unwrap_or(-1) as i32 }
    }

    #[test]
    fn settle_timeout_upload_end_first() {
        let (broker, did, rid, done) = setup_pending(false, false);
        assert!(done.0.lock().unwrap().is_none());
        assert_eq!(end_upload(&broker, did, rid, 0), 0);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, 0);
        assert!(broker.lock().unwrap().devices[&did].pending.is_empty());
        let e = &broker.lock().unwrap().devices[&did].effects[&0];
        assert_eq!((e.strong, e.weak, e.length_ms), (3, 4, 20));
    }

    #[test]
    fn settle_timeout_upload_timeout_first() {
        let (broker, did, rid, done) = setup_pending(false, false);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, -EIO);
        assert!(broker.lock().unwrap().devices[&did].pending.is_empty());
        assert_eq!(end_upload(&broker, did, rid, 0), 2);
        assert!(broker.lock().unwrap().devices[&did].effects.is_empty());
    }

    #[test]
    fn settle_timeout_update_end_first() {
        let (broker, did, rid, done) = setup_pending(false, true);
        assert!(done.0.lock().unwrap().is_none());
        assert_eq!(end_upload(&broker, did, rid, 0), 0);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, 0);
        let e = &broker.lock().unwrap().devices[&did].effects[&0];
        assert_eq!((e.strong, e.weak, e.length_ms), (3, 4, 20));
    }

    #[test]
    fn settle_timeout_update_timeout_first() {
        let (broker, did, rid, done) = setup_pending(false, true);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, -EIO);
        assert_eq!(end_upload(&broker, did, rid, 0), 2);
        let e = &broker.lock().unwrap().devices[&did].effects[&0];
        assert_eq!((e.strong, e.weak, e.length_ms), (1, 2, 10));
    }

    #[test]
    fn settle_timeout_erase_end_first() {
        let (broker, did, rid, done) = setup_pending(true, true);
        assert!(done.0.lock().unwrap().is_none());
        assert_eq!(end_erase(&broker, did, rid, 0), 0);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, 0);
        assert!(broker.lock().unwrap().devices[&did].pending.is_empty());
        assert!(!broker.lock().unwrap().devices[&did].effects.contains_key(&0));
    }

    #[test]
    fn settle_timeout_erase_timeout_first() {
        let (broker, did, rid, done) = setup_pending(true, true);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, -EIO);
        assert!(broker.lock().unwrap().devices[&did].pending.is_empty());
        assert_eq!(end_erase(&broker, did, rid, 0), 2);
        assert!(broker.lock().unwrap().devices[&did].effects.contains_key(&0));
    }

    #[test]
    fn settle_timeout_preserves_einval() {
        let (broker, did, rid, done) = setup_pending(false, false);
        assert_eq!(end_upload(&broker, did, rid, -22), 0);
        let r = settle_timeout(&broker, &done, Some(rid), Some(did));
        assert_eq!(r.unwrap().0, -22);
        assert!(broker.lock().unwrap().devices[&did].effects.is_empty());
    }

    fn send_fds_strict(sock: RawFd, fds: &[RawFd], payload: &[u8]) -> bool {
        let mut iov = libc::iovec { iov_base: payload.as_ptr() as *mut _, iov_len: payload.len() };
        let cmsg_bytes = unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32 * fds.len() as u32) as usize };
        let mut cmsg_slots: Vec<libc::cmsghdr> = vec![unsafe { std::mem::zeroed() }; (cmsg_bytes + std::mem::size_of::<libc::cmsghdr>() - 1) / std::mem::size_of::<libc::cmsghdr>()];
        let cmsg_len = cmsg_bytes;
        let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
        msg.msg_iov = &mut iov;
        msg.msg_iovlen = 1;
        msg.msg_control = cmsg_slots.as_mut_ptr() as *mut _;
        msg.msg_controllen = cmsg_len as _;
        let h = unsafe { libc::CMSG_FIRSTHDR(&msg) };
        unsafe {
            (*h).cmsg_level = libc::SOL_SOCKET;
            (*h).cmsg_type = libc::SCM_RIGHTS;
            (*h).cmsg_len = libc::CMSG_LEN(fds.len() as u32 * std::mem::size_of::<RawFd>() as u32) as _;
            assert_eq!((*h).cmsg_len as usize % std::mem::size_of::<RawFd>(), 0);
            let data = libc::CMSG_DATA(h) as *mut RawFd;
            assert_eq!((data as usize) % std::mem::align_of::<RawFd>(), 0);
            for (i, fd) in fds.iter().enumerate() { *data.add(i) = *fd; }
        }
        let n = unsafe { libc::sendmsg(sock, &msg, 0) };
        n == payload.len() as isize
    }

    #[test]
    #[ignore = "run with --exact scm_rights_strict --test-threads=1"]
    fn scm_rights_strict() {
        let mut sv = [0 as RawFd; 2];
        assert!(unsafe { libc::socketpair(libc::AF_UNIX, libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC, 0, sv.as_mut_ptr()) } == 0);
        let a = unsafe { UnixStream::from_raw_fd(sv[0]) };
        let b = unsafe { UnixStream::from_raw_fd(sv[1]) };
        let unrelated = open_null();
        let one = [0u8; 1];
        // 0-byte SCM_RIGHTS x1000.
        let before = fd_count();
        for _ in 0..1000 {
            let fd = open_null();
            assert!(send_fds_strict(b.as_raw_fd(), &[fd], &[]));
            let (d, f) = recv_packet(a.as_raw_fd());
            assert!(d.is_empty() && f.is_empty());
            unsafe { libc::close(fd) };
        }
        assert_eq!(fd_count(), before);
        // MSG_CTRUNC: 4 FDs into a one-FD CMSG buffer.
        let before = fd_count();
        for _ in 0..1000 {
            let fds: Vec<RawFd> = (0..4).map(|_| open_null()).collect();
            assert!(send_fds_strict(b.as_raw_fd(), &fds, &one));
            let (d, f) = recv_packet(a.as_raw_fd());
            assert!(d.is_empty() && f.is_empty());
            for fd in fds { unsafe { libc::close(fd) }; }
        }
        assert_eq!(fd_count(), before);
        // MSG_TRUNC: MAX_PACKET+1 payload with one FD in the same sendmsg.
        let big = vec![0u8; MAX_PACKET + 1];
        let before = fd_count();
        for _ in 0..1000 {
            let fd = open_null();
            assert!(send_fds_strict(b.as_raw_fd(), &[fd], &big));
            let (d, f) = recv_packet(a.as_raw_fd());
            assert!(d.is_empty() && f.is_empty());
            unsafe { libc::close(fd) };
        }
        assert_eq!(fd_count(), before);
        assert!(unsafe { libc::fcntl(unrelated, libc::F_GETFD) } >= 0);
        unsafe { libc::close(unrelated) };
    }

    #[test]
    fn descriptor_rejects_bad_input() {
        let mut d = xbox360_profile();
        d.name = String::new();
        assert!(d.validate().is_err());
        let mut d = xbox360_profile();
        d.keys.push(d.keys[0]);
        assert!(d.validate().is_err());
        let mut d = xbox360_profile();
        d.abs[0].min = 10;
        d.abs[0].max = 0;
        assert!(d.validate().is_err());
        let mut d = xbox360_profile();
        d.kind = 2;
        assert!(d.validate().is_err());
    }

    fn setup_two_uinput_devices() -> (Arc<Mutex<Broker>>, u64, u64, u64, u64, u32, u32, u32, u32, Vec<OwnedFd>) {
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let p2 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let r2 = b.add_conn(0, Role::Reader).unwrap();

        let (u1, _) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;

        let (u2, _) = socketpair_seqpacket().unwrap();
        let d2 = b.op_create(p2, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 2", "bustype": 3, "vendor": 1, "product": 2, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u2) }]);
        let did2 = d2.value["result"]["device_id"].as_u64().unwrap() as u32;

        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let o2 = b.op_open(r2, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did2 - 1)), "access": "rw"}));
        let h2 = o2.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let fb_reply = b.op_feedback_subscribe(p1, 1);

        let mut keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        keep.extend(o2.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }));
        keep.extend(fb_reply.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }));
        (Arc::new(Mutex::new(b)), p1, p2, r1, r2, did1, did2, h1, h2, keep)
    }

    fn setup_one_uinput_device() -> (Arc<Mutex<Broker>>, u64, u64, u32, u32, Vec<OwnedFd>) {
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();

        let (u1, _) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;

        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;

        let keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        (Arc::new(Mutex::new(b)), p1, r1, did1, h1, keep)
    }

    #[test]
    fn ff_play_producer_isolated_to_owned_device() {
        let (broker, p1, p2, r1, r2, did1, did2, h1, h2, _keep) = setup_two_uinput_devices();
        {
            let mut b = broker.lock().unwrap();
            let _ = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
            assert!(b.devices[&did1].pending.contains_key(&1));
            let _ = b.op_ff_upload(r2, 1, &json!({"handle_id": h2, "effect": {"id": -1, "type": "rumble", "strong": 300, "weak": 400, "length_ms": 100, "delay_ms": 0}}));
            assert!(b.devices[&did2].pending.contains_key(&1));
            assert_eq!(b.op_ff_end_upload(p1, 2, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
            assert_eq!(b.op_ff_end_upload(p2, 2, &json!({"device_id": did2, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));

            // Producer 1 cannot play effect on device 2
            let bad1 = b.op_ff_play(p1, 1, &json!({"device_id": did2, "effect_id": 0, "count": 1}));
            assert_eq!(bad1.value["ok"].as_bool(), Some(false));
            assert_eq!(bad1.value["errno"].as_i64(), Some(EBADF as i64));

            // Producer 1 cannot use Reader's handle_id (h2 on device 2 or h1 on device 1)
            let bad2 = b.op_ff_play(p1, 1, &json!({"handle_id": h2, "effect_id": 0, "count": 1}));
            assert_eq!(bad2.value["ok"].as_bool(), Some(false));
            assert_eq!(bad2.value["errno"].as_i64(), Some(EBADF as i64));

            let bad3 = b.op_ff_play(p1, 1, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
            assert_eq!(bad3.value["ok"].as_bool(), Some(false));
            assert_eq!(bad3.value["errno"].as_i64(), Some(EBADF as i64));

            // Reader 1 CAN play effect on its own device 1
            let ok1 = b.op_ff_play(r1, 1, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
            assert_eq!(ok1.value["ok"].as_bool(), Some(true));
            let stop1 = b.op_ff_play(r1, 2, &json!({"handle_id": h1, "effect_id": 0, "count": 0}));
            assert_eq!(stop1.value["ok"].as_bool(), Some(true));
        }
    }

    #[test]
    fn producer_crash_cleans_pending_effect_and_fds() {
        let (broker, p1, r1, did1, h1, keep) = setup_one_uinput_device();
        {
            let mut b = broker.lock().unwrap();
            let _ = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
            assert!(b.devices[&did1].pending.contains_key(&1));
            let _ = b.op_ff_end_upload(p1, 2, &json!({"device_id": did1, "request_id": 1, "retval": 0}));
            let _ = b.op_ff_play(r1, 2, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
            assert!(b.devices[&did1].playing.contains_key(&0));
            let _ = b.op_ff_upload(r1, 3, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
            let p2_done = b.devices[&did1].pending[&2].done.clone();
            assert!(p2_done.0.lock().unwrap().is_none());

            // Simulate producer crash / disconnect
            b.remove_conn(p1);
            assert!(!b.devices.contains_key(&did1));
            assert_eq!(p2_done.0.lock().unwrap().as_ref().map(|(rc, _)| *rc), Some(-19));
            assert!(b.conns.get(&r1).is_some());
        }
        drop(keep);
        drop(broker);
    }

    #[test]
    fn ff_play_stale_timer_does_not_cancel_active_play() {
        let (broker, p1, r1, did1, h1, keep) = setup_one_uinput_device();
        {
            let mut b = broker.lock().unwrap();
            let _ = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 1000, "weak": 2000, "length_ms": 20, "delay_ms": 0}}));
            assert_eq!(b.op_ff_end_upload(p1, 2, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
            let play1 = b.op_ff_play(r1, 1, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
            assert_eq!(play1.value["ok"].as_bool(), Some(true));
            let stop_at1 = b.devices[&did1].playing[&0].stop_at.expect("finite length");

            let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": 0, "type": "rumble", "strong": 3000, "weak": 4000, "length_ms": 60, "delay_ms": 0}}));
            assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 2, "retval": 0})).value["ok"].as_bool(), Some(true));
            let play2 = b.op_ff_play(r1, 2, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
            assert_eq!(play2.value["ok"].as_bool(), Some(true));
            let stop_at2 = b.devices[&did1].playing[&0].stop_at.expect("finite length");
            assert!(stop_at2 > stop_at1);

            // Simulate stale timer thread T1 waking up after stop_at1 while stop_at2 is still active
            b.devices.get_mut(&did1).unwrap().playing.get_mut(&0).unwrap().stop_at = Some(stop_at1);
            b.check_timers();
            let st = &b.devices[&did1].playing[&0];
            assert_eq!((st.strong, st.weak), (3000, 4000));
            assert_eq!(st.stop_at, Some(stop_at1));
        }
        drop(keep);
        drop(broker);
    }

    fn ff_leak_scenario() {
        let (broker, p1, r1, did1, h1, keep) = setup_one_uinput_device();
        drop(keep);
        let fd_before = fd_count();
        let thr_before = thread_count();
        {
            let mut b = broker.lock().unwrap();
            let _ = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 10, "delay_ms": 0}}));
            assert_eq!(b.op_ff_end_upload(p1, 2, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
            for i in 0..200 {
                let r = b.op_ff_play(r1, i + 3, &json!({"handle_id": h1, "effect_id": 0, "count": 1}));
                assert_eq!(r.value["ok"].as_bool(), Some(true));
            }
            let stop0 = b.op_ff_play(r1, 999, &json!({"handle_id": h1, "effect_id": 0, "count": 0}));
            assert_eq!(stop0.value["ok"].as_bool(), Some(true));
            assert!(!b.devices[&did1].playing.contains_key(&0));
        }
        let fd_after = fd_count();
        let thr_after = thread_count();
        println!("FDLEAK_RESULT fd_before={fd_before} fd_after={fd_after} thr_before={thr_before} thr_after={thr_after}");
        assert!(fd_after <= fd_before + 2, "fd_count={fd_after} fd_before={fd_before}");
        assert!(thr_after <= thr_before, "thread_count={thr_after} thr_before={thr_before}");
    }

    #[test]
    fn ff_play_high_frequency_no_thread_or_fd_leak() {
        if std::env::var("VINPUT_FDLEAK_CHILD").as_deref() == Ok("ff") {
            ff_leak_scenario();
            return;
        }
        let (fd_before, fd_after, thr_before, thr_after) =
            run_fdleak_child("tests::ff_play_high_frequency_no_thread_or_fd_leak", "ff");
        assert!(fd_after <= fd_before + 2, "fd_count={fd_after} fd_before={fd_before}");
        assert!(thr_after <= thr_before, "thread_count={thr_after} thr_before={thr_before}");
    }

    #[test]
    fn submit_rel_and_msc_events() {
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, _) = socketpair_seqpacket().unwrap();
        // rel codes: REL_X(0), REL_Y(1), REL_WHEEL(8); msc code: MSC_SCAN(4)
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Mouse 1", "bustype": 3, "vendor": 1, "product": 2, "version": 1, "keys": [272], "abs": [], "rel": [0, 1, 8], "msc": [4], "props": [], "ff": [], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 0, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();

        // EV_REL REL_X=25 must be accepted for an advertised rel device.
        let rel = b.op_submit(p1, 2, &json!({"device_id": did1, "events": [[2, 0, 25]]}));
        assert_eq!(rel.value["ok"].as_bool(), Some(true), "EV_REL rejected: {:?}", rel.value);
        // EV_MSC MSC_SCAN must be accepted for an advertised msc device.
        let msc = b.op_submit(p1, 3, &json!({"device_id": did1, "events": [[4, 4, 90001]]}));
        assert_eq!(msc.value["ok"].as_bool(), Some(true), "EV_MSC rejected: {:?}", msc.value);
        // Unadvertised rel code is rejected with EINVAL.
        let bad = b.op_submit(p1, 4, &json!({"device_id": did1, "events": [[2, 5, 1]]}));
        assert_eq!(bad.value["ok"].as_bool(), Some(false));
        assert_eq!(bad.value["errno"].as_i64(), Some(EINVAL as i64));
    }

    #[test]
    fn ff_consumer_close_sends_uinput_stop() {
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 2, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        // Play: producer channel receives EV_FF code=0 value=count(1).
        assert_eq!(b.op_ff_play(r1, 3, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        assert_eq!(recv_ff(u2, 1000), Some((0, 1)));
        // Consumer abnormal exit: producer channel must receive EV_FF value=0.
        b.close_handle(h1);
        assert_eq!(recv_ff(u2, 1000), Some((0, 0)));
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
    }

    #[test]
    fn stop_effect_uinput_no_feedback_ok() {
        // Standard uinput producer with a working channel but no feedback
        // subscription: the missing subscription must NOT be a delivery failure.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        // No feedback subscription exists; stop must still succeed via uinput.
        assert_eq!(b.stop_effect(did1, 0), true);
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
    }

    #[test]
    fn ff_explicit_stop_sends_uinput_stop() {
        // Explicit ff_play count=0 must deliver EV_FF value=0 to the producer.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        assert_eq!(recv_ff(u2, 1000), Some((0, 1)));
        // Explicit stop returns OK and the producer receives EV_FF value=0.
        assert_eq!(b.op_ff_play(r1, 5, &json!({"handle_id": h1, "effect_id": 0, "count": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(recv_ff(u2, 1000), Some((0, 0)));
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
    }

    #[test]
    fn ff_explicit_stop_eio_on_channel_failure() {
        // If the uinput channel is broken, an explicit stop must report EIO to
        // the consumer via the RPC response (not silently return OK).
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        // Break the channel (drop the peer end), then an explicit stop must fail.
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
        let r = b.op_ff_play(r1, 5, &json!({"handle_id": h1, "effect_id": 0, "count": 0}));
        assert_eq!(r.value["ok"].as_bool(), Some(false));
        assert_eq!(r.value["errno"].as_i64(), Some(EIO as i64));
    }

    #[test]
    fn stop_effect_non_uinput_feedback_failure() {
        // C ABI (non-uinput) producer: the feedback queue is the delivery
        // channel, so a closed queue must report failure.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": false}}), Vec::new());
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let fb = b.op_feedback_subscribe(p1, 2);
        drop(fb.fds);
        let up = b.op_ff_upload(r1, 3, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(up.value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        let q = b.conns.get(&p1).unwrap().feedback.clone().unwrap();
        q.close();
        assert_eq!(b.stop_effect(did1, 0), false);
    }

    // ---- FF kernel timing/synthesis RED tests (ff-memless semantics) ----
    // Linux v6.12 ff-memless.c is the reference (hid-nintendo registers
    // input_ff_create_memless): replay.delay defers the start, replay.length
    // is one iteration (0 = until stopped), EV_FF value is the repeat count
    // with delay between iterations, simultaneous effects sum with
    // saturation at 0xffff after per-effect gain, updating a started effect
    // restarts its timing (count preserved), stop cancels a pending start.
    // These tests observe the broker through the C ABI feedback channel.

    fn setup_ff_feedback_device() -> (Arc<Mutex<Broker>>, u64, u64, u32, u32, RawFd, Vec<OwnedFd>) {
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": false}}), Vec::new());
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let mut keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let fb = b.op_feedback_subscribe(p1, 2);
        let fb_fd = fb.fds[0];
        keep.extend(fb.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }));
        (Arc::new(Mutex::new(b)), p1, r1, did1, h1, fb_fd, keep)
    }

    fn recv_feedback_pair(fd: RawFd, timeout_ms: i32) -> Option<(u16, u16)> {
        let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
        let rc = unsafe { libc::poll(&mut pfd, 1, timeout_ms) };
        if rc <= 0 || pfd.revents & libc::POLLIN == 0 {
            return None;
        }
        let mut buf = [0u8; 4096];
        let n = unsafe { libc::recv(fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len(), 0) };
        if n <= 0 {
            return None;
        }
        let v: Value = serde_json::from_slice(&buf[..n as usize]).ok()?;
        Some((
            v["strong"].as_u64().unwrap_or(0) as u16,
            v["weak"].as_u64().unwrap_or(0) as u16,
        ))
    }

    fn ff_upload_fb(b: &mut Broker, r1: u64, h1: u32, id: i64, strong: u16, weak: u16, length_ms: u16, delay_ms: u16) -> u32 {
        let r = b.op_ff_upload(r1, 1, &json!({"handle_id": h1, "effect": {"id": id, "type": "rumble", "strong": strong, "weak": weak, "length_ms": length_ms, "delay_ms": delay_ms}}));
        assert_eq!(r.value["ok"].as_bool(), Some(true), "upload failed: {:?}", r.value);
        r.value["result"]["effect_id"].as_u64().unwrap() as u32
    }

    fn ff_play_fb(b: &mut Broker, r1: u64, h1: u32, eid: u32, count: u32) {
        let r = b.op_ff_play(r1, 1, &json!({"handle_id": h1, "effect_id": eid, "count": count}));
        assert_eq!(r.value["ok"].as_bool(), Some(true), "play failed: {:?}", r.value);
    }

    #[test]
    fn ff_delay_defers_then_starts_and_expires() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 10000, 20000, 100, 80);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        // Kernel: play_at = now + delay; nothing audible before that.
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "output must be silent during delay");
        std::thread::sleep(Duration::from_millis(130));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((10000, 20000)), "effect must start after delay");
        std::thread::sleep(Duration::from_millis(130));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "effect must expire after length");
    }

    #[test]
    fn ff_repeat_replays_with_delay_gap() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 5000, 40, 30);
        ff_play_fb(&mut b, r1, h1, eid, 2);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
        std::thread::sleep(Duration::from_millis(55));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 5000)), "first iteration");
        std::thread::sleep(Duration::from_millis(55));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "silent gap between repeats");
        std::thread::sleep(Duration::from_millis(50));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 5000)), "second iteration");
        std::thread::sleep(Duration::from_millis(60));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "repeat count exhausted");
    }

    #[test]
    fn ff_multiple_effects_sum_saturating_and_stop_restores_remaining() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let a = ff_upload_fb(&mut b, r1, h1, -1, 40000, 10000, 1000, 0);
        let c = ff_upload_fb(&mut b, r1, h1, -1, 40000, 60000, 1000, 0);
        ff_play_fb(&mut b, r1, h1, a, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((40000, 10000)));
        ff_play_fb(&mut b, r1, h1, c, 1);
        // ml_combine_effects: per-component saturating sum (min(sum, 0xffff)).
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((65535, 65535)), "combined must be saturating sum");
        ff_play_fb(&mut b, r1, h1, c, 0);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((40000, 10000)), "remaining effect must be restored");
        ff_play_fb(&mut b, r1, h1, a, 0);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
    }

    #[test]
    fn ff_update_while_playing_restarts_and_preserves_repeat_count() {
        // item 1 (OLD delay/length for first iteration) + item 6 (count=2).
        // Kernel ml_ff_upload computes the first iteration's play_at/stop_at
        // from the OLD effect (delay=0, length=100) even though the NEW
        // delay=60 is stored for later iterations; count is preserved (2).
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 1000, 1000, 100, 0);
        ff_play_fb(&mut b, r1, h1, eid, 2);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((1000, 1000)), "iteration 1");
        // Update the started effect: NEW magnitudes, NEW delay=60 (for later
        // iterations), OLD delay=0/length=100 (first iteration).  No
        // synchronous emit (kernel schedules the timer at play_at=now).
        let eid2 = ff_upload_fb(&mut b, r1, h1, eid as i64, 2000, 3000, 100, 60);
        assert_eq!(eid2, eid);
        assert_eq!(b.devices[&did1].playing[&eid].remaining, 2, "count preserved (2)");
        assert_eq!(recv_feedback_pair(fb_fd, 30), None, "no synchronous emit on update");
        // OLD delay=0 -> first iteration due immediately.
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((2000, 3000)), "iteration 1 uses OLD delay (immediate)");
        // OLD length=100 -> expire after ~100 ms; NEW delay=60 -> next at +60.
        std::thread::sleep(Duration::from_millis(130));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "expire pass: zero output");
        std::thread::sleep(Duration::from_millis(90));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((2000, 3000)), "iteration 2 (preserved count)");
        std::thread::sleep(Duration::from_millis(130));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "count exhausted after update");
        assert!(!b.devices[&did1].playing.contains_key(&eid));
    }

    #[test]
    fn ff_length_zero_plays_until_explicit_stop() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        // Kernel ff-memless: replay.length == 0 never expires by time.
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 7000, 0, 0, 0);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((7000, 0)));
        std::thread::sleep(Duration::from_millis(150));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 80), None, "length-0 effect must not expire");
        ff_play_fb(&mut b, r1, h1, eid, 0);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
    }

    #[test]
    fn ff_stop_during_delay_cancels_pending_start() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 9000, 9000, 200, 100);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
        ff_play_fb(&mut b, r1, h1, eid, 0);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
        std::thread::sleep(Duration::from_millis(160));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 80), None, "cancelled delayed start must never fire");
    }

    #[test]
    fn ff_gain_recomputes_combined_sum() {
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let a = ff_upload_fb(&mut b, r1, h1, -1, 10000, 0, 1000, 0);
        let c = ff_upload_fb(&mut b, r1, h1, -1, 20000, 10000, 1000, 0);
        ff_play_fb(&mut b, r1, h1, a, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((10000, 0)));
        ff_play_fb(&mut b, r1, h1, c, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((30000, 10000)), "combined before gain");
        let g = b.op_ff_gain(r1, 9, &json!({"handle_id": h1, "gain": 32768}));
        assert_eq!(g.value["ok"].as_bool(), Some(true));
        // Per-effect gain (x*32768/65535: 10000->5000, 20000->10000) then sum.
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((15000, 5000)), "gain applies to the combined sum");
    }

    #[test]
    fn ff_combined_excludes_expired_effect() {
        // Kernel ml_get_combo_effect: on the pass where replay.length elapsed
        // (stop_at reached) the effect's PLAYING is cleared and it is not
        // combined.  After the timer pass, ff_combined must not include it.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 6000, 20, 0);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 6000)));
        std::thread::sleep(Duration::from_millis(40));
        b.check_timers(); // expire pass: clears PLAYING, emits (0,0)
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)));
        assert_eq!(b.ff_combined(did1), (0, 0), "expired effect must not contribute");
        assert!(!b.devices[&did1].playing.contains_key(&eid));
    }

    #[test]
    fn ff_play_c_abi_feedback_failure_returns_eio() {
        // C ABI producer: the feedback queue is the delivery channel.  If it is
        // closed, emit_ff must report failure so op_ff_play returns EIO (and
        // does not leave a phantom playing effect behind).
        let (broker, p1, r1, did1, h1, _fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 1000, 2000, 100, 0);
        b.conns.get(&p1).unwrap().feedback.clone().unwrap().close();
        let r = b.op_ff_play(r1, 1, &json!({"handle_id": h1, "effect_id": eid, "count": 1}));
        assert_eq!(r.value["ok"].as_bool(), Some(false), "feedback failure must surface as EIO");
        assert_eq!(r.value["errno"].as_i64(), Some(EIO as i64));
        assert!(!b.devices[&did1].playing.contains_key(&eid), "failed play must not stay playing");
    }

    #[test]
    fn ff_gain_forwards_to_uinput_producer() {
        // For a uinput device the producer's ff-memless engine is
        // authoritative; a gain change is an explicit consumer action and must
        // be forwarded as EV_FF/FF_GAIN so the engine replays with the new gain.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 1000, "weak": 2000, "length_ms": 1000, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        let _ = drain_events(u2); // clear upload/play events
        let g = b.op_ff_gain(r1, 5, &json!({"handle_id": h1, "gain": 32768}));
        assert_eq!(g.value["ok"].as_bool(), Some(true));
        let events = drain_events(u2);
        assert!(
            events.iter().any(|(t, c, v)| *t == 0x15 && *c == 0x60 && *v == 32768),
            "gain must be forwarded as EV_FF/FF_GAIN, got {:?}", events
        );
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
    }

    #[test]
    fn ff_length_zero_ignores_stale_stop_at() {
        // replay.length == 0 never expires by time (kernel).  Even if a stale
        // timer left a past stop_at, a length-0 effect must keep playing and
        // keep contributing to the combined output.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 7000, 0, 0, 0);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((7000, 0)));
        b.devices.get_mut(&did1).unwrap().playing.get_mut(&eid).unwrap().stop_at =
            Instant::now().checked_sub(Duration::from_millis(100));
        b.check_timers();
        assert!(b.devices[&did1].playing.contains_key(&eid), "length-0 effect must not expire");
        assert_eq!(b.ff_combined(did1), (7000, 0));
    }

    #[test]
    fn ff_timer_transition_does_not_synthesize_uinput() {
        // Responsibility split: for uinput devices the producer's engine owns
        // timing; broker timer transitions only mirror to feedback and must
        // NOT synthesize EV_FF events on the uinput channel (doing so would
        // cut repeats short).
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 1000, "weak": 2000, "length_ms": 20, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        let _ = drain_events(u2); // clear upload/play events
        std::thread::sleep(Duration::from_millis(40));
        b.check_timers();
        let events = drain_events(u2);
        assert!(
            !events.iter().any(|(t, c, _)| *t == 0x15 && *c == 0),
            "timer transition must not synthesize EV_FF, got {:?}", events
        );
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
    }

    #[test]
    fn ff_erase_non_uinput_eio_on_feedback_failure() {
        // Non-uinput erase whose stop cannot be delivered must return EIO to the
        // consumer via the RPC response.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": false}}), Vec::new());
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let fb = b.op_feedback_subscribe(p1, 2);
        drop(fb.fds);
        let up = b.op_ff_upload(r1, 3, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(up.value["ok"].as_bool(), Some(true));
        let q = b.conns.get(&p1).unwrap().feedback.clone().unwrap();
        q.close();
        let r = b.op_ff_erase(r1, 4, &json!({"handle_id": h1, "effect_id": 0}));
        assert_eq!(r.value["ok"].as_bool(), Some(false));
        assert_eq!(r.value["errno"].as_i64(), Some(EIO as i64));
    }

    #[test]
    fn ff_end_erase_notifies_consumer_even_if_stop_fails() {
        // If the uinput channel breaks between op_ff_erase and the producer's
        // op_ff_end_erase confirmation, the waiting consumer must still be
        // completed with retval=0 and the producer must get OK (consistency).
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let (u1, u2) = socketpair_seqpacket().unwrap();
        let d1 = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [], "rel": [], "msc": [], "props": [], "ff": [80], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 4, "uinput": true}}), vec![unsafe { OwnedFd::from_raw_fd(u1) }]);
        let did1 = d1.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o1 = b.op_open(r1, 1, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did1 - 1)), "access": "rw"}));
        let h1 = o1.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let _keep: Vec<OwnedFd> = o1.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        let _ = b.op_ff_upload(r1, 2, &json!({"handle_id": h1, "effect": {"id": -1, "type": "rumble", "strong": 100, "weak": 200, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(b.op_ff_end_upload(p1, 3, &json!({"device_id": did1, "request_id": 1, "retval": 0})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_ff_play(r1, 4, &json!({"handle_id": h1, "effect_id": 0, "count": 1})).value["ok"].as_bool(), Some(true));
        // Consumer initiates erase; daemon returns a pending completion handle.
        let er = b.op_ff_erase(r1, 5, &json!({"handle_id": h1, "effect_id": 0}));
        let done = er.wait.clone().expect("erase pending");
        // Break the channel before the producer confirms.
        drop(unsafe { OwnedFd::from_raw_fd(u2) });
        // Producer confirms erase; stop delivery fails but response stays OK.
        let end = b.op_ff_end_erase(p1, 6, &json!({"device_id": did1, "request_id": 2, "retval": 0}));
        assert_eq!(end.value["ok"].as_bool(), Some(true));
        // Waiting consumer is completed with retval=0 (success), not an error.
        let g = done.0.lock().unwrap();
        assert!(matches!(*g, Some((0, None))), "consumer done is not Some((0, None))");
    }

    // ---- P11 kernel-diff characterization / RED tests (2026-12-08) ----
    // Reference: Linux v6.12 ff-memless.c / hid-nintendo.c.  See
    // docs/p11-ff-kernel-diffs.md.

    #[test]
    fn ff_delay_zero_repeat_logical_zero_sequence() {
        // delay=0 repeat: kernel ml_get_combo_effect drops the expired effect
        // from synthesis on the expire pass (combo type set, magnitudes 0) so
        // ml_play_effects emits a ZERO amplitude; the next pass (play_at=now)
        // re-enters and emits the magnitudes.  Logical sequence has zeros
        // between iterations (physical continuity != logical equivalence).
        let (broker, _p1, r1, _did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 5000, 40, 0);
        ff_play_fb(&mut b, r1, h1, eid, 2);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 5000)), "iteration 1");
        std::thread::sleep(Duration::from_millis(55));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "expire pass: zero output");
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 5000)), "iteration 2 (re-entry)");
        std::thread::sleep(Duration::from_millis(55));
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "count exhausted: zero output");
        assert!(!b.devices[&_did1].playing.contains_key(&eid));
    }

    #[test]
    fn ff_late_timer_clears_old_rumble() {
        // If the timer is delayed past the whole play window, the effect
        // expires on the late pass and the old rumble must NOT persist.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 5000, 40, 0);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 5000)));
        std::thread::sleep(Duration::from_millis(80)); // past stop_at (40 ms)
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "late timer must clear old rumble");
        assert!(!b.devices[&did1].playing.contains_key(&eid));
    }

    #[test]
    fn encode_rumble_output_packet_number_zero() {
        // hid-nintendo cycles packet_num 0..0xF; the virtual UHID path emits a
        // fixed 0 (libvirtualhid does not validate it).  Documented difference.
        let r = crate::switch_pro::encode_rumble_output(40000, 0);
        assert_eq!(r[0], 0x10, "rumble-only output id");
        assert_eq!(r[1], 0, "packet number fixed 0 (virtual path)");
        // left frame = strong, right frame = weak (kernel layout).
        assert_eq!(&r[2..6], &[0x00, 0x9d, 0x40, 0x67]);
        assert_eq!(&r[6..10], &[0x00, 0x01, 0x40, 0x40]);
    }

    #[test]
    fn switch_desc_advertises_rumble_and_gain() {
        // Kernel input_ff_create_memless advertises FF_GAIN and uses
        // FF_MEMLESS_EFFECTS (16) slots.  The virtual device advertises both
        // FF_RUMBLE and FF_GAIN (both implemented) and 16 effect slots.
        // FF_PERIODIC/SINE/TRIANGLE/SQUARE are emulated by the kernel but not
        // implemented here, so they are not advertised (do not advertise
        // unimplemented capabilities).
        let d = switch_pro_gamepad_desc(0x057e, 0x2009, "x".to_string());
        assert_eq!(d.ff, vec![0x50, 0x60], "FF_RUMBLE + FF_GAIN");
        assert_eq!(d.ff_effects_max, 16, "kernel FF_MEMLESS_EFFECTS");
    }

    #[test]
    fn ff_update_no_synchronous_emit() {
        // Kernel ml_ff_upload (ff-core input_ff_upload) does NOT emit on update:
        // it clears PLAYING and schedules the timer.  There is no synchronous
        // feedback; the new combination appears on the next timer pass.  Here
        // the OLD delay is 0, so the first pass emits the NEW magnitudes.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 1000, 1000, 100, 0);
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((1000, 1000)));
        // Update the started effect (NEW delay=60, but OLD delay=0 is used for
        // the first restarted iteration).
        let _ = ff_upload_fb(&mut b, r1, h1, eid as i64, 2000, 3000, 100, 60);
        assert_eq!(b.devices[&did1].playing[&eid].remaining, 1, "count preserved");
        assert_eq!(recv_feedback_pair(fb_fd, 30), None, "no synchronous emit on update");
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((2000, 3000)), "new magnitudes on first timer pass");
    }

    #[test]
    fn ff_update_indefinite_to_finite_no_residual() {
        // length 0 (indefinite) -> finite: the effect must NOT keep rumbling.
        // OLD length=0 -> stop_at=play_at, NEW length>0 -> expires immediately.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 0, 0, 0); // indefinite
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 0)));
        // Update to finite length=40 (old length=0, old delay=0).
        let _ = ff_upload_fb(&mut b, r1, h1, eid as i64, 5000, 0, 40, 0);
        b.check_timers();
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((0, 0)), "indefinite->finite must not leave residual rumble");
        assert!(!b.devices[&did1].playing.contains_key(&eid));
    }

    #[test]
    fn ff_update_finite_to_indefinite_no_timer() {
        // finite -> length 0 (indefinite): no finite stop_at (no needless
        // timer wakeups); the effect plays until explicitly stopped.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 5000, 0, 40, 0); // finite
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((5000, 0)));
        // Update to length 0 (old length=40).
        let _ = ff_upload_fb(&mut b, r1, h1, eid as i64, 5000, 0, 0, 0);
        let st = &b.devices[&did1].playing[&eid];
        assert_eq!(st.length_ms, 0, "new length 0 stored");
        assert_eq!(st.stop_at, None, "finite->indefinite: no finite stop_at (no needless timer)");
        // Still playing (indefinite) until explicit stop.
        std::thread::sleep(Duration::from_millis(60));
        b.check_timers();
        assert!(b.devices[&did1].playing.contains_key(&eid), "indefinite effect must not expire");
    }

    #[test]
    fn ff_update_old_new_length_differ() {
        // old length != new length: the FIRST restarted iteration uses the OLD
        // length (stop_at - play_at == old), while the stored length is NEW.
        let (broker, _p1, r1, did1, h1, fb_fd, _keep) = setup_ff_feedback_device();
        let mut b = broker.lock().unwrap();
        let eid = ff_upload_fb(&mut b, r1, h1, -1, 1000, 1000, 100, 0); // old length 100
        ff_play_fb(&mut b, r1, h1, eid, 1);
        assert_eq!(recv_feedback_pair(fb_fd, 1000), Some((1000, 1000)));
        // Update to length 40 (new), delay 0.
        let _ = ff_upload_fb(&mut b, r1, h1, eid as i64, 2000, 3000, 40, 0);
        let st = &b.devices[&did1].playing[&eid];
        assert_eq!(st.length_ms, 40, "NEW length stored for later iterations");
        let first = st.stop_at.expect("finite").saturating_duration_since(st.play_at);
        assert_eq!(first, Duration::from_millis(100), "first iteration uses OLD length");
    }

    #[test]
    fn timer_early_wakeup_on_notify() {
        let lock = Arc::new(Mutex::new(()));
        let cv = Arc::new(Condvar::new());
        let (l2, c2) = (Arc::clone(&lock), Arc::clone(&cv));
        let start = Instant::now();
        let h = std::thread::spawn(move || {
            let g = l2.lock().unwrap();
            let _ = c2.wait_timeout(g, Duration::from_millis(500)).unwrap();
        });
        std::thread::sleep(Duration::from_millis(50));
        cv.notify_one();
        h.join().unwrap();
        assert!(start.elapsed() < Duration::from_millis(400), "woke late: {:?}", start.elapsed());
    }

    // ---- P15 kernel-style duplicate suppression (submit_internal) ----

    #[test]
    fn submit_internal_suppresses_unchanged_abs_and_keys() {
        // Kernel input core (input_handle_abs_event / EV_KEY disposition)
        // drops ABS events whose value did not change and key events that
        // are not transitions. UHID-internal devices must behave the same:
        // a producer streaming identical reports must not flood readers.
        let mut b = Broker::new();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let r1 = b.add_conn(0, Role::Reader).unwrap();
        let d = b.op_create(p1, 1, &json!({"descriptor": {"kind": 1, "name": "Pad 1", "bustype": 3, "vendor": 1, "product": 1, "version": 1, "keys": [304], "abs": [{"code": 0, "min": 0, "max": 255, "fuzz": 0, "flat": 0, "resolution": 0, "initial": 0}], "rel": [], "msc": [], "props": [], "ff": [], "joy_buttons": [], "joy_axes": [], "ff_effects_max": 0, "uinput": false}}), vec![]);
        assert_eq!(d.value["ok"].as_bool(), Some(true), "create failed: {:?}", d.value);
        let did = d.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o = b.op_open(r1, 2, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did - 1)), "access": "ro"}));
        assert_eq!(o.value["ok"].as_bool(), Some(true), "open failed: {:?}", o.value);
        let rfd = o.fds[0];
        let _keep = unsafe { OwnedFd::from_raw_fd(rfd) };
        // Fanout is delivered by a writer thread; poll briefly for arrival.
        let wait_drain = |fd: RawFd| -> Vec<(u16, u16, i32)> {
            let mut acc = Vec::new();
            for _ in 0..50 {
                acc.extend(drain_events(fd));
                if !acc.is_empty() { break; }
                std::thread::sleep(Duration::from_millis(4));
            }
            acc
        };
        b.submit_internal(did, vec![(EV_ABS, 0, 128), (EV_KEY, 304, 1)]);
        let e1 = wait_drain(rfd);
        assert!(e1.contains(&(EV_ABS, 0, 128)), "first abs must be delivered: {:?}", e1);
        assert!(e1.contains(&(EV_KEY, 304, 1)), "first key press must be delivered: {:?}", e1);
        b.submit_internal(did, vec![(EV_ABS, 0, 128), (EV_KEY, 304, 1)]);
        std::thread::sleep(Duration::from_millis(100));
        let e2 = drain_events(rfd);
        assert!(e2.is_empty(), "unchanged abs/key must be suppressed (kernel semantics), got {:?}", e2);
        b.submit_internal(did, vec![(EV_ABS, 0, 129)]);
        let e3 = wait_drain(rfd);
        assert_eq!(e3.iter().filter(|e| e.0 == EV_ABS).count(), 1, "changed abs must be delivered once: {:?}", e3);
        b.submit_internal(did, vec![(EV_KEY, 304, 0), (EV_KEY, 304, 0)]);
        let e4 = wait_drain(rfd);
        assert_eq!(e4.iter().filter(|e| e.0 == EV_KEY).count(), 1, "only the release transition must be delivered: {:?}", e4);
    }

    #[test]
    fn defuzz_matches_kernel_gradual_smoothing() {
        // Expected values computed independently from the kernel formula in
        // drivers/input/input.c:input_defuzz_abs_event (fuzz=16).
        // Within fuzz/2 (exclusive): unchanged.
        assert_eq!(defuzz_abs_event(1007, 1000, 16), 1000);
        assert_eq!(defuzz_abs_event(993, 1000, 16), 1000);
        // Within fuzz: (3*old+value)/4.
        assert_eq!(defuzz_abs_event(1008, 1000, 16), 1002);
        assert_eq!(defuzz_abs_event(992, 1000, 16), 998);
        assert_eq!(defuzz_abs_event(1015, 1000, 16), 1003);
        // Within 2*fuzz: (old+value)/2.
        assert_eq!(defuzz_abs_event(1016, 1000, 16), 1008);
        assert_eq!(defuzz_abs_event(1031, 1000, 16), 1015);
        assert_eq!(defuzz_abs_event(984, 1000, 16), 992);
        // Beyond 2*fuzz: passthrough. Boundaries are exclusive in the kernel.
        assert_eq!(defuzz_abs_event(1032, 1000, 16), 1032);
        assert_eq!(defuzz_abs_event(968, 1000, 16), 968);
        assert_eq!(defuzz_abs_event(5000, 1000, 16), 5000);
        // fuzz=0: passthrough.
        assert_eq!(defuzz_abs_event(1001, 1000, 0), 1001);
        // Extremes must not overflow (i64 intermediates).
        assert_eq!(defuzz_abs_event(i32::MAX, i32::MAX - 10, 16), ((3 * (i32::MAX as i64 - 10) + i32::MAX as i64) / 4) as i32);
        assert_eq!(defuzz_abs_event(i32::MIN, i32::MIN + 10, 16), ((3 * (i32::MIN as i64 + 10) + i32::MIN as i64) / 4) as i32);
    }

    // ---- P5 stage-1 persistent logical device tests ----

    fn persist_create(b: &mut Broker, admin: u64, profile: &str) -> u32 {
        let r = b.op_persist_create(admin, 1, &json!({"profile": profile}));
        assert_eq!(r.value["ok"].as_bool(), Some(true), "persist_create failed: {:?}", r.value);
        r.value["result"]["device_id"].as_u64().unwrap() as u32
    }

    fn persist_attach(b: &mut Broker, producer: u64, profile: &str, kind_override: u32) -> Value {
        let mut desc = persist_profile(profile).unwrap();
        if kind_override != 0 { desc.kind = kind_override; }
        b.op_persist_attach(producer, 1, &json!({"profile": profile, "descriptor": desc}), Vec::new()).value
    }

    #[test]
    fn persist_open_and_capability_without_producer() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        // No producer attached, yet a consumer can open the fixed path.
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        assert_eq!(o.value["ok"].as_bool(), Some(true), "open failed: {:?}", o.value);
        let desc = &o.value["result"]["descriptor"];
        assert_eq!(desc["name"].as_str(), Some("Virtual Keyboard"));
        assert_eq!(desc["kind"].as_u64(), Some(KIND_KEYBOARD as u64));
        assert_eq!(desc["id"].as_u64(), Some(pid as u64));
        assert_eq!(desc["event_node"].as_str(), Some(PATH_KEYBOARD));
        // Distinct fixed paths for rel/abs mice.
        let pid_rel = persist_create(&mut b, admin, PROFILE_MOUSE_REL);
        let pid_abs = persist_create(&mut b, admin, PROFILE_MOUSE_ABS);
        assert_ne!(pid_rel, pid_abs);
        assert!(pid >= PERSIST_ID_BASE && pid_rel >= PERSIST_ID_BASE);
    }

    #[test]
    fn persist_attach_verifies_kind_and_rejects_double() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let p2 = b.add_conn(0, Role::Producer).unwrap();
        persist_create(&mut b, admin, PROFILE_KEYBOARD);
        // Wrong kind is rejected with ENOTSUP.
        let bad = persist_attach(&mut b, p1, PROFILE_KEYBOARD, KIND_MOUSE_REL);
        assert_eq!(bad["ok"].as_bool(), Some(false));
        assert_eq!(bad["errno"].as_i64(), Some(ENOTSUP as i64));
        // Canonical attach succeeds.
        let ok = persist_attach(&mut b, p1, PROFILE_KEYBOARD, 0);
        assert_eq!(ok["ok"].as_bool(), Some(true), "attach failed: {:?}", ok);
        // Second producer while attached -> EBUSY.
        let busy = persist_attach(&mut b, p2, PROFILE_KEYBOARD, 0);
        assert_eq!(busy["ok"].as_bool(), Some(false));
        assert_eq!(busy["errno"].as_i64(), Some(EBUSY as i64));
    }

    #[test]
    fn persist_multi_producer_union_and_release() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let p2 = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        // Opt-in multi-producer persistent device.
        let cr = b.op_persist_create(admin, 1, &json!({"profile": PROFILE_KEYBOARD, "multi_producer": true}));
        assert_eq!(cr.value["ok"].as_bool(), Some(true), "create failed: {:?}", cr.value);
        let pid = cr.value["result"]["device_id"].as_u64().unwrap() as u32;
        assert_eq!(persist_attach(&mut b, p1, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        assert_eq!(persist_attach(&mut b, p2, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        let h = o.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let state = |b: &Broker| b.op_state(9, reader, &json!({"handle_id": h})).value["result"]["keys_down"].clone();
        assert_eq!(b.op_submit(p1, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(state(&b), json!([30]));
        // Second producer pressing the same key: accepted, no duplicate state.
        assert_eq!(b.op_submit(p2, 4, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(state(&b), json!([30]));
        // First producer detaches: key stays down (second still holds it).
        let det = b.op_persist_detach(p1, 5, &json!({"profile": PROFILE_KEYBOARD}));
        assert_eq!(det.value["ok"].as_bool(), Some(true), "detach failed: {:?}", det.value);
        assert_eq!(state(&b), json!([30]));
        // Second producer releases: key goes up.
        assert_eq!(b.op_submit(p2, 6, &json!({"device_id": pid, "events": [[1, 30, 0]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(state(&b), json!([]));
    }

    #[test]
    fn persist_multi_disconnect_releases_only_its_keys() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p1 = b.add_conn(0, Role::Producer).unwrap();
        let p2 = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let cr = b.op_persist_create(admin, 1, &json!({"profile": PROFILE_KEYBOARD, "multi_producer": true}));
        let pid = cr.value["result"]["device_id"].as_u64().unwrap() as u32;
        assert_eq!(persist_attach(&mut b, p1, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        assert_eq!(persist_attach(&mut b, p2, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        let h = o.value["result"]["handle_id"].as_u64().unwrap() as u32;
        assert_eq!(b.op_submit(p1, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_submit(p2, 4, &json!({"device_id": pid, "events": [[1, 31, 1]]})).value["ok"].as_bool(), Some(true));
        b.remove_conn(p1);
        let st = b.op_state(5, reader, &json!({"handle_id": h}));
        assert_eq!(st.value["result"]["keys_down"], json!([31]));
        // Remaining producer can still submit; detached producer cannot.
        assert_eq!(b.op_submit(p2, 6, &json!({"device_id": pid, "events": [[1, 31, 0]]})).value["ok"].as_bool(), Some(true));
    }

    #[test]
    fn persist_gamepad0_lifecycle_and_ff_rejected() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let cr = b.op_persist_create(admin, 1, &json!({"profile": PROFILE_GAMEPAD0}));
        assert_eq!(cr.value["ok"].as_bool(), Some(true), "create gamepad0 failed: {:?}", cr.value);
        let pid = cr.value["result"]["device_id"].as_u64().unwrap() as u32;
        assert!(pid >= PERSIST_ID_BASE);
        // Consumer can open slot0 before any producer attaches.
        let o = b.op_open(reader, 2, &json!({"path": PATH_GAMEPAD0, "access": "ro"}));
        assert_eq!(o.value["ok"].as_bool(), Some(true), "open slot0 failed: {:?}", o.value);
        let h = o.value["result"]["handle_id"].as_u64().unwrap() as u32;
        assert_eq!(o.value["result"]["descriptor"]["kind"].as_u64(), Some(KIND_GAMEPAD as u64));
        // Producer attaches (desc from profile) and submits button+axis.
        assert_eq!(persist_attach(&mut b, p, PROFILE_GAMEPAD0, 0)["ok"].as_bool(), Some(true));
        let sub = b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 304, 1], [3, 0, 12000]]}));
        assert_eq!(sub.value["ok"].as_bool(), Some(true), "submit failed: {:?}", sub.value);
        let st = b.op_state(4, reader, &json!({"handle_id": h}));
        assert_eq!(st.value["result"]["keys_down"], json!([304]));
        // FF upload with a producer attached but no uinput token channel
        // (unit-test producer has no fd) fails honestly with EIO.
        let ff = b.op_ff_upload(reader, 5, &json!({"handle_id": h, "effect": {"type": "rumble", "id": 4294967295u64, "strong": 40000, "weak": 0, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(ff.value["ok"].as_bool(), Some(false));
        assert_eq!(ff.value["errno"].as_i64(), Some(EIO as i64), "ff reply: {:?}", ff.value);
        // Producer disconnect releases the held button; slot0 survives.
        b.remove_conn(p);
        assert!(b.persistent.contains_key(&pid));
        assert!(b.persistent[&pid].producers.is_empty());
        assert!(b.persistent[&pid].keys_down.is_empty());
        assert!(b.handles.contains_key(&h));
        let ff2 = b.op_ff_upload(reader, 6, &json!({"handle_id": h, "effect": {"type": "rumble", "id": 4294967295u64, "strong": 40000, "weak": 0, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(ff2.value["errno"].as_i64(), Some(ENODEV as i64), "ff2 reply: {:?}", ff2.value);
    }

    #[test]
    fn persist_create_unknown_and_duplicate_rejected() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let bad = b.op_persist_create(admin, 1, &json!({"profile": "vinput-nope-v1"}));
        assert_eq!(bad.value["ok"].as_bool(), Some(false));
        assert_eq!(bad.value["errno"].as_i64(), Some(ENOTSUP as i64));
        let ok1 = b.op_persist_create(admin, 2, &json!({"profile": PROFILE_KEYBOARD}));
        assert_eq!(ok1.value["ok"].as_bool(), Some(true));
        let dup = b.op_persist_create(admin, 3, &json!({"profile": PROFILE_KEYBOARD}));
        assert_eq!(dup.value["ok"].as_bool(), Some(false));
        assert_eq!(dup.value["errno"].as_i64(), Some(EEXIST as i64));
    }

    #[test]
    fn submit_rejects_empty_and_oversized_frames() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let empty = b.op_submit(p, 2, &json!({"device_id": pid, "events": []}));
        assert_eq!(empty.value["errno"].as_i64(), Some(EINVAL as i64));
        let many: Vec<Value> = (0..(MAX_EVENTS_PER_FRAME + 1)).map(|_| json!([1, 30, 1])).collect();
        let big = b.op_submit(p, 3, &json!({"device_id": pid, "events": many}));
        assert_eq!(big.value["errno"].as_i64(), Some(EINVAL as i64));
        // Unknown handle for ff_upload -> EBADF (not a panic).
        let ff = b.op_ff_upload(p, 4, &json!({"handle_id": 99999, "effect": {"type": "rumble", "id": 4294967295u64, "strong": 1, "weak": 1, "length_ms": 1, "delay_ms": 0}}));
        assert_eq!(ff.value["errno"].as_i64(), Some(EBADF as i64));
    }

    #[test]
    fn persist_submit_requires_lease_and_updates_state() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let stranger = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        // Submit without a lease -> EACCES.
        let nolease = b.op_submit(stranger, 2, &json!({"device_id": pid, "events": [[1, 30, 1]]}));
        assert_eq!(nolease.value["ok"].as_bool(), Some(false));
        assert_eq!(nolease.value["errno"].as_i64(), Some(EACCES as i64));
        // Attach then submit is accepted and reflected in state.
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let sub = b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]}));
        assert_eq!(sub.value["ok"].as_bool(), Some(true), "submit failed: {:?}", sub.value);
        let o = b.op_open(reader, 4, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        let h = o.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let st = b.op_state(5, reader, &json!({"handle_id": h}));
        assert_eq!(st.value["result"]["keys_down"], json!([30]));
    }

    #[test]
    fn persist_survives_producer_disconnect() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        // Consumer opens a handle before the producer disconnects.
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        assert_eq!(o.value["ok"].as_bool(), Some(true));
        // Producer disconnects: the device and the consumer handle survive.
        b.remove_conn(p);
        assert!(b.persistent.contains_key(&pid));
        assert!(b.persistent[&pid].producers.is_empty());
        assert!(b.handles.contains_key(&(o.value["result"]["handle_id"].as_u64().unwrap() as u32)));
        // A new producer can attach again.
        let p2 = b.add_conn(0, Role::Producer).unwrap();
        assert_eq!(persist_attach(&mut b, p2, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
    }

    #[test]
    fn persist_coexists_with_dynamic_device() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let producer = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        // Dynamic gamepad (device 1, event1000).
        let dynr = b.op_create_profile(producer, 2, &json!({"profile": "xbox360-compatible-v1"}));
        let dyn_id = dynr.value["result"]["device_id"].as_u64().unwrap() as u32;
        // Persistent keyboard (high id range).
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert!(dyn_id < PERSIST_ID_BASE && pid >= PERSIST_ID_BASE);
        // Both are openable by consumers at the same time.
        let o1 = b.op_open(reader, 3, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (dyn_id - 1)), "access": "ro"}));
        let o2 = b.op_open(reader, 4, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        assert_eq!(o1.value["ok"].as_bool(), Some(true));
        assert_eq!(o2.value["ok"].as_bool(), Some(true));
        // Dynamic list still returns only the dynamic device (P4 compat).
        let l = b.op_list(5);
        let devs = l.value["result"]["devices"].as_array().unwrap();
        assert_eq!(devs.len(), 1);
        assert_eq!(devs[0]["id"].as_u64(), Some(dyn_id as u64));
    }

    #[test]
    fn persist_release_clears_keys_on_disconnect() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        let h = o.value["result"]["handle_id"].as_u64().unwrap() as u32;
        let keep: Vec<OwnedFd> = o.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert!(b.persistent[&pid].keys_down.contains(&30));
        // Producer disconnects: held key is released, device + consumer FD survive.
        b.remove_conn(p);
        // FF upload on the keyboard persistent device: not advertised.
        let ff2 = b.op_ff_upload(reader, 6, &json!({"handle_id": h, "effect": {"type": "rumble", "id": 4294967295u64, "strong": 40000, "weak": 0, "length_ms": 100, "delay_ms": 0}}));
        assert_eq!(ff2.value["errno"].as_i64(), Some(ENOTSUP as i64), "ff2 reply: {:?}", ff2.value);
        assert!(b.persistent[&pid].keys_down.is_empty());
        assert!(b.persistent[&pid].producers.is_empty());
        assert!(b.handles.contains_key(&h));
        drop(keep);
    }

    #[test]
    fn persist_detach_releases_keys() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let o = b.op_open(reader, 2, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        let keep: Vec<OwnedFd> = o.fds.into_iter().map(|fd| unsafe { OwnedFd::from_raw_fd(fd) }).collect();
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert!(b.persistent[&pid].keys_down.contains(&30));
        let d = b.op_persist_detach(p, 4, &json!({"profile": PROFILE_KEYBOARD}));
        assert_eq!(d.value["ok"].as_bool(), Some(true));
        assert!(b.persistent[&pid].keys_down.is_empty());
        assert!(b.persistent.contains_key(&pid)); // device persists after detach
        drop(keep);
    }

    // ---- P5 stage-4: keyboard state management / auto-repeat ----

    fn recv_packets(fd: i32, max: usize) -> Vec<(u16, u16, i32)> {
        let mut out = Vec::new();
        for _ in 0..max {
            // The handle writer thread drains asynchronously; wait briefly.
            let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
            let pr = unsafe { libc::poll(&mut pfd, 1, 200) };
            if pr <= 0 {
                break;
            }
            let mut buf = [0u8; 16];
            let n = unsafe {
                libc::recv(fd, buf.as_mut_ptr() as *mut libc::c_void, 16, libc::MSG_DONTWAIT)
            };
            if n != 16 as isize {
                break;
            }
            let etype = u16::from_le_bytes([buf[8], buf[9]]);
            let code = u16::from_le_bytes([buf[10], buf[11]]);
            let value = i32::from_le_bytes([buf[12], buf[13], buf[14], buf[15]]);
            out.push((etype, code, value));
        }
        out
    }

    fn open_keyboard(b: &mut Broker, reader: u64, id: u32) -> i32 {
        let o = b.op_open(reader, id, &json!({"path": PATH_KEYBOARD, "access": "ro"}));
        assert_eq!(o.value["ok"].as_bool(), Some(true), "open failed: {:?}", o.value);
        o.fds[0]
    }

    #[test]
    fn stage4_duplicate_press_suppressed() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let fd = open_keyboard(&mut b, reader, 2);
        // Two identical presses: only the first (0->1) is delivered.
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_submit(p, 4, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        let pkts = recv_packets(fd, 32);
        let presses = pkts.iter().filter(|(t, c, v)| *t == EV_KEY && *c == 30 && *v == 1).count();
        assert_eq!(presses, 1, "duplicate press not suppressed: {:?}", pkts);
        assert!(b.persistent[&pid].keys_down.contains(&30));
    }

    #[test]
    fn stage4_value2_accepted_but_not_delivered() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let fd = open_keyboard(&mut b, reader, 2);
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 1]]})).value["ok"].as_bool(), Some(true));
        // Auto-repeat while pressed: accepted (ok) but not forwarded (Xorg owns repeat).
        let r = b.op_submit(p, 4, &json!({"device_id": pid, "events": [[1, 30, 2]]}));
        assert_eq!(r.value["ok"].as_bool(), Some(true), "value=2 rejected: {:?}", r.value);
        assert_eq!(b.op_submit(p, 5, &json!({"device_id": pid, "events": [[1, 30, 0]]})).value["ok"].as_bool(), Some(true));
        let pkts = recv_packets(fd, 32);
        assert!(!pkts.iter().any(|(t, c, v)| *t == EV_KEY && *c == 30 && *v == 2), "value=2 delivered: {:?}", pkts);
        let presses = pkts.iter().filter(|(t, c, v)| *t == EV_KEY && *c == 30 && *v == 1).count();
        let releases = pkts.iter().filter(|(t, c, v)| *t == EV_KEY && *c == 30 && *v == 0).count();
        assert_eq!((presses, releases), (1, 1), "transitions wrong: {:?}", pkts);
    }

    #[test]
    fn stage4_value2_when_not_pressed_discarded() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let fd = open_keyboard(&mut b, reader, 2);
        // value=2 without a prior press is discarded, not an error.
        let r = b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 2]]}));
        assert_eq!(r.value["ok"].as_bool(), Some(true), "value=2 should be accepted: {:?}", r.value);
        assert!(!b.persistent[&pid].keys_down.contains(&30));
        assert!(recv_packets(fd, 8).is_empty(), "discarded value=2 was delivered");
    }

    #[test]
    fn stage4_redundant_release_suppressed() {
        let mut b = Broker::new();
        let admin = b.add_conn(0, Role::Admin).unwrap();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let pid = persist_create(&mut b, admin, PROFILE_KEYBOARD);
        assert_eq!(persist_attach(&mut b, p, PROFILE_KEYBOARD, 0)["ok"].as_bool(), Some(true));
        let fd = open_keyboard(&mut b, reader, 2);
        // Release without press: suppressed.
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": pid, "events": [[1, 30, 0]]})).value["ok"].as_bool(), Some(true));
        assert!(recv_packets(fd, 8).is_empty(), "redundant release delivered");
        // Press, release, release: only press + first release delivered.
        b.op_submit(p, 4, &json!({"device_id": pid, "events": [[1, 30, 1]]}));
        b.op_submit(p, 5, &json!({"device_id": pid, "events": [[1, 30, 0]]}));
        b.op_submit(p, 6, &json!({"device_id": pid, "events": [[1, 30, 0]]}));
        let pkts = recv_packets(fd, 32);
        let releases = pkts.iter().filter(|(t, c, v)| *t == EV_KEY && *c == 30 && *v == 0).count();
        assert_eq!(releases, 1, "redundant release not suppressed: {:?}", pkts);
    }

    #[test]
    fn stage4_dynamic_keeps_p4_semantics() {
        let mut b = Broker::new();
        let p = b.add_conn(0, Role::Producer).unwrap();
        let reader = b.add_conn(0, Role::Reader).unwrap();
        let d = b.op_create_profile(p, 1, &json!({"profile": "xbox360-compatible-v1"}));
        let did = d.value["result"]["device_id"].as_u64().unwrap() as u32;
        let o = b.op_open(reader, 2, &json!({"path": format!("/dev/input/event{}", 1000 + 2 * (did - 1)), "access": "ro"}));
        let fd = o.fds[0];
        // P4 backward compat: a duplicate value=1 is delivered each time.
        assert_eq!(b.op_submit(p, 3, &json!({"device_id": did, "events": [[1, 304, 1]]})).value["ok"].as_bool(), Some(true));
        assert_eq!(b.op_submit(p, 4, &json!({"device_id": did, "events": [[1, 304, 1]]})).value["ok"].as_bool(), Some(true));
        let pkts = recv_packets(fd, 32);
        let presses = pkts.iter().filter(|(t, c, v)| *t == EV_KEY && *c == 304 && *v == 1).count();
        assert_eq!(presses, 2, "P4 dynamic duplicate press not delivered: {:?}", pkts);
        // P4 backward compat: value=2 is rejected with EINVAL on dynamic devices.
        let r = b.op_submit(p, 5, &json!({"device_id": did, "events": [[1, 304, 2]]}));
        assert_eq!(r.value["ok"].as_bool(), Some(false), "dynamic value=2 accepted: {:?}", r.value);
        assert_eq!(r.value["errno"].as_i64(), Some(EINVAL as i64));
    }
    fn ps_create2_payload(kind: playstation::PsKind, uniq: &str) -> Vec<u8> {
        let mut payload = vec![0u8; 276];
        payload[192..192 + uniq.len()].copy_from_slice(uniq.as_bytes());
        let rd = kind.descriptor();
        payload[256..258].copy_from_slice(&(rd.len() as u16).to_le_bytes());
        payload[258..260].copy_from_slice(&kind.bustype().to_le_bytes());
        payload[260..264].copy_from_slice(&(kind.vendor() as u32).to_le_bytes());
        payload[264..268].copy_from_slice(&(kind.product() as u32).to_le_bytes());
        payload[268..272].copy_from_slice(&(kind.version() as u32).to_le_bytes());
        payload.extend_from_slice(rd);
        payload
    }

    #[test]
    fn ps_create2_creates_three_devices_ds5bt() {
        let mut b = Broker::new();
        let payload = ps_create2_payload(playstation::PsKind::DualSenseBt, "02:00:00:00:00:07");
        let created = b.create_ps_devices(1, &payload).expect("ds5 bt recognized");
        assert_eq!(created.0, playstation::PsKind::DualSenseBt);
        assert_eq!(created.1.len(), 3);
        let names: Vec<String> = created.1.iter().map(|id| b.devices[id].desc.name.clone()).collect();
        assert_eq!(names, vec![
            "Wireless Controller".to_string(),
            "Wireless Controller Motion Sensors".to_string(),
            "Wireless Controller Touchpad".to_string(),
        ]);
        let gamepad = &b.devices[&created.1[0]];
        assert_eq!(gamepad.desc.vendor, 0x054C);
        assert_eq!(gamepad.desc.product, 0x0CE6);
        assert_eq!(gamepad.desc.bustype, 5);
        assert_eq!(gamepad.desc.ff, vec![0x50, 0x60]);
    }

    #[test]
    fn ps_create2_rejects_unknown_descriptor() {
        let mut b = Broker::new();
        let mut payload = ps_create2_payload(playstation::PsKind::DualSenseBt, "02:00:00:00:00:07");
        payload[300] ^= 0xFF;
        assert!(b.create_ps_devices(1, &payload).is_none());
        assert!(b.devices.is_empty());
    }

    #[test]
    fn ps_create2_ds4usb_kind() {
        let mut b = Broker::new();
        let payload = ps_create2_payload(playstation::PsKind::DualShock4Usb, "02:00:00:00:00:09");
        let created = b.create_ps_devices(1, &payload).expect("ds4 usb recognized");
        assert_eq!(created.0, playstation::PsKind::DualShock4Usb);
        assert_eq!(created.1.len(), 3);
        assert_eq!(b.devices[&created.1[0]].desc.bustype, 3);
        assert_eq!(b.devices[&created.1[0]].desc.product, 0x05C4);
    }

}
