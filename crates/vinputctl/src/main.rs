// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// vinputctl — validation and management CLI for libvirtualinput (P1).

use std::io::Write;
use std::os::unix::io::{AsRawFd, FromRawFd, RawFd};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::process::Command;

use serde_json::{json, Value};

const MAX_PACKET: usize = 65536;

fn socket_path() -> String {
    if let Ok(p) = std::env::var("VINPUT_SOCKET") {
        return p;
    }
    let runtime = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".to_string());
    format!("{}/libvirtualinput/control.sock", runtime)
}

fn connect(role: &str) -> Option<UnixStream> {
    let path = socket_path();
    let fd = unsafe { libc::socket(libc::AF_UNIX, libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return None;
    }
    let mut addr: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    addr.sun_family = libc::AF_UNIX as u16;
    let bytes = path.as_bytes();
    if bytes.len() >= addr.sun_path.len() {
        unsafe { libc::close(fd) };
        return None;
    }
    for (i, b) in bytes.iter().enumerate() {
        addr.sun_path[i] = *b as libc::c_char;
    }
    let rc = unsafe {
        libc::connect(
            fd,
            &addr as *const _ as *const libc::sockaddr,
            std::mem::size_of::<libc::sockaddr_un>() as libc::socklen_t,
        )
    };
    if rc != 0 {
        unsafe { libc::close(fd) };
        return None;
    }
    let mut stream = unsafe { UnixStream::from_raw_fd(fd) };
    let hello = json!({"v": 1, "id": 1, "op": "hello", "role": role}).to_string();
    if stream.write_all(hello.as_bytes()).is_err() {
        return None;
    }
    let (reply, _) = recv(stream.as_raw_fd());
    if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        return None;
    }
    Some(stream)
}

fn recv(fd: RawFd) -> (Value, Vec<RawFd>) {
    let mut buf = vec![0u8; MAX_PACKET];
    let mut cmsg = vec![0u8; unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32) as usize }];
    let mut iov = libc::iovec { iov_base: buf.as_mut_ptr() as *mut libc::c_void, iov_len: buf.len() };
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsg.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = cmsg.len() as _;
    let n = unsafe { libc::recvmsg(fd, &mut msg, libc::MSG_CMSG_CLOEXEC) };
    if n <= 0 {
        return (Value::Null, Vec::new());
    }
    buf.truncate(n as usize);
    let value = serde_json::from_slice(&buf).unwrap_or(Value::Null);
    let mut fds = Vec::new();
    if msg.msg_controllen > 0 {
        let mut cmsgp = unsafe { libc::CMSG_FIRSTHDR(&msg) };
        while !cmsgp.is_null() {
            if unsafe { (*cmsgp).cmsg_level } == libc::SOL_SOCKET
                && unsafe { (*cmsgp).cmsg_type } == libc::SCM_RIGHTS
            {
                let data = unsafe { libc::CMSG_DATA(cmsgp) };
                let count = (unsafe { (*cmsgp).cmsg_len } as usize
                    - unsafe { libc::CMSG_LEN(0) as usize })
                    / std::mem::size_of::<RawFd>();
                for i in 0..count {
                    fds.push(unsafe { *(data.add(i) as *const RawFd) });
                }
            }
            cmsgp = unsafe { libc::CMSG_NXTHDR(&msg, cmsgp) };
        }
    }
    (value, fds)
}

fn send(fd: RawFd, value: &Value, fds: &[RawFd]) -> bool {
    let data = value.to_string().into_bytes();
    if fds.is_empty() {
        return unsafe { libc::send(fd, data.as_ptr() as *const _, data.len(), 0) } as isize > 0;
    }
    let mut iov = libc::iovec { iov_base: data.as_ptr() as *mut libc::c_void, iov_len: data.len() };
    let mut cmsg = vec![0u8; unsafe {
        libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32 * fds.len() as u32) as usize
    }];
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsg.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = cmsg.len() as _;
    let header = unsafe { libc::CMSG_FIRSTHDR(&msg) };
    if !header.is_null() {
        unsafe {
            (*header).cmsg_level = libc::SOL_SOCKET;
            (*header).cmsg_type = libc::SCM_RIGHTS;
            (*header).cmsg_len = libc::CMSG_LEN(fds.len() as u32 * std::mem::size_of::<RawFd>() as u32) as _;
            let data = libc::CMSG_DATA(header) as *mut RawFd;
            for (i, fd) in fds.iter().enumerate() {
                *data.add(i) = *fd;
            }
        }
    }
    (unsafe { libc::sendmsg(fd, &msg, 0) }) >= 0
}

fn rpc(stream: &UnixStream, id: u32, op: &str, extra: Value) -> Option<(Value, Vec<RawFd>)> {
    let mut req = json!({"v": 1, "id": id, "op": op});
    if let (Some(a), Some(b)) = (req.as_object_mut(), extra.as_object()) {
        for (k, v) in b {
            a.insert(k.clone(), v.clone());
        }
    }
    if !send(stream.as_raw_fd(), &req, &[]) {
        return None;
    }
    let (reply, fds) = recv(stream.as_raw_fd());
    Some((reply, fds))
}

fn preload_path() -> String {
    if let Ok(p) = std::env::var("VINPUT_PRELOAD") {
        return p;
    }
    let exe = std::env::current_exe().ok();
    let dir = exe
        .as_ref()
        .and_then(|p| p.parent())
        .map(|p| p.to_path_buf())
        .unwrap_or_else(|| std::path::PathBuf::from("."));
    for candidate in [dir.join("../lib/libvinput-preload.so"), dir.join("libvinput-preload.so")] {
        if candidate.exists() {
            return candidate.to_string_lossy().to_string();
        }
    }
    "libvinput-preload.so".to_string()
}

/// Sibling udev shim next to the preload, if present.
fn udev_path(preload: &str) -> Option<String> {
    let p = std::path::Path::new(preload);
    let cand = p.with_file_name("libvinput-udev.so");
    if cand.exists() {
        Some(cand.to_string_lossy().to_string())
    } else {
        None
    }
}

fn cmd_doctor(json_out: bool) -> i32 {
    let path = socket_path();
    let mut warnings: Vec<String> = Vec::new();
    let meta = std::fs::symlink_metadata(&path);
    let mut daemon_reachable = false;
    let mut protocol_version = 0u32;
    let mut epoch = String::new();
    if meta.is_err() {
        warnings.push(format!("socket not found: {path}"));
    } else if let Some(stream) = connect("admin") {
        daemon_reachable = true;
        if let Some((reply, _)) = rpc(&stream, 2, "list", json!({})) {
            protocol_version = reply.get("v").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
        }
        if let Some((reply, _)) = rpc(&stream, 3, "hello", json!({"role": "admin"})) {
            epoch = reply
                .get("result")
                .and_then(|r| r.get("epoch"))
                .and_then(|e| e.as_str())
                .unwrap_or("")
                .to_string();
        }
    } else {
        warnings.push("daemon unreachable".to_string());
    }
    let preload = preload_path();
    let preload_amd64 = std::path::Path::new(&preload).exists();
    let preload_i386 = std::env::var("VINPUT_PRELOAD_I386")
        .map(|p| std::path::Path::new(&p).exists())
        .unwrap_or(false);
    if !preload_amd64 {
        warnings.push(format!("preload not found: {preload}"));
    }
    let real_udev = std::env::var("VINPUT_REAL_LIBUDEV").unwrap_or_else(|_| "system".to_string());
    let global_preload_detected = std::fs::read_to_string("/etc/ld.so.preload")
        .ok()
        .filter(|s| !s.trim().is_empty());
    if global_preload_detected.is_some() {
        warnings.push("/etc/ld.so.preload is non-empty; container scope is not used".to_string());
    }
    let out = json!({
        "protocol_version": protocol_version,
        "daemon_reachable": daemon_reachable,
        "preload_amd64": preload_amd64,
        "preload_i386": preload_i386,
        "real_udev": real_udev,
        "warnings": warnings,
        "scope": "application",
        "role": "both",
        "libc_abi": "glibc-amd64",
        "preload_compatible": preload_amd64,
        "global_preload_detected": global_preload_detected,
        "epoch": epoch,
    });
    if json_out {
        println!("{}", serde_json::to_string_pretty(&out).unwrap());
    } else {
        println!("protocol_version: {}", out["protocol_version"]);
        println!("daemon_reachable: {}", out["daemon_reachable"]);
        println!("preload_amd64: {}", out["preload_amd64"]);
        println!("preload_i386: {}", out["preload_i386"]);
        println!("real_udev: {}", out["real_udev"]);
        for w in warnings {
            println!("warning: {w}");
        }
    }
    if daemon_reachable && preload_amd64 {
        0
    } else {
        1
    }
}

fn cmd_list(json_out: bool) -> i32 {
    let stream = match connect("admin") {
        Some(s) => s,
        None => {
            eprintln!("vinputctl: daemon unreachable");
            return 1;
        }
    };
    let (reply, _) = match rpc(&stream, 2, "list", json!({})) {
        Some(v) => v,
        None => return 1,
    };
    if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        eprintln!("vinputctl: list failed: {}", reply);
        return 1;
    }
    if json_out {
        println!("{}", serde_json::to_string_pretty(&reply["result"]).unwrap());
        return 0;
    }
    let devices = reply["result"]["devices"].as_array().cloned().unwrap_or_default();
    if devices.is_empty() {
        println!("no devices");
        return 0;
    }
    println!("{:<4} {:<12} {:<8} name", "id", "event", "js");
    for d in devices {
        println!(
            "{:<4} {:<12} {:<8} {}",
            d["id"].as_u64().unwrap_or(0),
            d["event_node"].as_str().unwrap_or(""),
            d["js_node"].as_str().unwrap_or(""),
            d["name"].as_str().unwrap_or("")
        );
    }
    0
}

fn cmd_watch(json_out: bool) -> i32 {
    let stream = match connect("monitor") {
        Some(s) => s,
        None => {
            eprintln!("vinputctl: daemon unreachable");
            return 1;
        }
    };
    let (reply, fds) = match rpc(&stream, 2, "watch", json!({})) {
        Some(v) => v,
        None => return 1,
    };
    if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) || fds.is_empty() {
        eprintln!("vinputctl: watch failed: {}", reply);
        return 1;
    }
    let fd = fds[0];
    if !json_out {
        println!("watching; revision {}", reply["result"]["revision"]);
    }
    loop {
        let (event, _) = recv(fd);
        if event.is_null() {
            break;
        }
        if json_out {
            println!("{}", event);
        } else {
            println!(
                "{} {} {}",
                event["event"].as_str().unwrap_or(""),
                event["revision"].as_str().unwrap_or(""),
                event["descriptor"]["name"].as_str().unwrap_or("")
            );
        }
    }
    0
}

fn cmd_demo(profile: &str) -> i32 {
    let stream = match connect("producer") {
        Some(s) => s,
        None => {
            eprintln!("vinputctl: daemon unreachable");
            return 1;
        }
    };
    let (reply, _) = match rpc(&stream, 2, "create_profile", json!({"profile": profile})) {
        Some(v) => v,
        None => return 1,
    };
    if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        eprintln!("vinputctl: create_profile failed: {}", reply);
        return 1;
    }
    let device = reply["result"]["device_id"].as_u64().unwrap_or(0) as u32;
    println!(
        "created device {} at {}",
        device,
        reply["result"]["event_node"].as_str().unwrap_or("")
    );
    let mut id = 3;
    let mut pressed = false;
    for _ in 0..40 {
        let events = if pressed {
            json!([[1u64, 304u64, 1i64], [3u64, 0u64, 16384i64]])
        } else {
            json!([[1u64, 304u64, 0i64], [3u64, 0u64, -16384i64]])
        };
        let (r, _) = match rpc(&stream, id, "submit", json!({"device_id": device, "events": events})) {
            Some(v) => v,
            None => break,
        };
        id += 1;
        if r.get("ok").and_then(|v| v.as_bool()) != Some(true) {
            eprintln!("vinputctl: submit failed: {r}");
            return 1;
        }
        pressed = !pressed;
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let (r, _) = rpc(&stream, id, "destroy", json!({"device_id": device})).unwrap_or((Value::Null, vec![]));
    if r.get("ok").and_then(|v| v.as_bool()) != Some(true) {
        eprintln!("vinputctl: destroy failed: {r}");
        return 1;
    }
    println!("destroyed device {device}");
    0
}

fn cmd_persist(args: &[String]) -> i32 {
    if args.is_empty() {
        eprintln!("usage: vinputctl persist <create|list> [profile]");
        return 2;
    }
    let stream = match connect("admin") {
        Some(s) => s,
        None => {
            eprintln!("vinputctl: daemon unreachable");
            return 1;
        }
    };
    match args[0].as_str() {
        "create" => {
            let profile = match args.get(1) {
                Some(p) => p,
                None => {
                    eprintln!("usage: vinputctl persist create <profile> [--multi-producer]");
                    return 2;
                }
            };
            // Opt-in multi-producer lease (default remains exclusive).
            let multi = args.get(2).map(|a| a == "--multi-producer").unwrap_or(false);
            let (reply, _) = match rpc(&stream, 2, "persist_create", json!({"profile": profile, "multi_producer": multi})) {
                Some(v) => v,
                None => return 1,
            };
            if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) {
                eprintln!(
                    "vinputctl: persist create failed: errno={} {}",
                    reply["errno"].as_i64().unwrap_or(-1),
                    reply["message"].as_str().unwrap_or("")
                );
                return 1;
            }
            println!(
                "created persistent device {} at {}",
                reply["result"]["device_id"].as_u64().unwrap_or(0),
                reply["result"]["path"].as_str().unwrap_or("")
            );
            0
        }
        "list" => {
            let (reply, _) = match rpc(&stream, 2, "persist_list", json!({})) {
                Some(v) => v,
                None => return 1,
            };
            if reply.get("ok").and_then(|v| v.as_bool()) != Some(true) {
                eprintln!("vinputctl: persist list failed: {}", reply);
                return 1;
            }
            if args.iter().any(|a| a == "--json") {
                println!("{}", serde_json::to_string_pretty(&reply["result"]).unwrap());
                return 0;
            }
            let devices = reply["result"]["devices"].as_array().cloned().unwrap_or_default();
            if devices.is_empty() {
                println!("no persistent devices");
                return 0;
            }
            println!("{:<4} {:<32} name", "id", "path");
            for d in devices {
                println!(
                    "{:<4} {:<32} {}",
                    d["id"].as_u64().unwrap_or(0),
                    d["event_node"].as_str().unwrap_or(""),
                    d["name"].as_str().unwrap_or("")
                );
            }
            0
        }
        other => {
            eprintln!("vinputctl: unknown persist subcommand {other}");
            2
        }
    }
}

fn cmd_run(
    scope: &str,
    role: &str,
    socket: Option<&str>,
    real_input: Option<&str>,
    use_udev: bool,
    arch: &str,
    command: &[String],
) -> i32 {
    if command.is_empty() {
        eprintln!("vinputctl: run requires -- COMMAND");
        return 2;
    }
    if scope != "application" && scope != "session" {
        eprintln!("vinputctl: unsupported scope {scope}");
        return 2;
    }
    if role != "producer" && role != "consumer" && role != "both" {
        eprintln!("vinputctl: unsupported role {role}");
        return 2;
    }
    if arch != "multi" && arch != "amd64" && arch != "i386" {
        eprintln!("vinputctl: unsupported arch {arch} (multi|amd64|i386)");
        return 2;
    }
    let preload = preload_path();
    if !std::path::Path::new(&preload).exists() {
        eprintln!("vinputctl: preload not found: {preload} (set VINPUT_PRELOAD or install the distribution)");
        return 1;
    }
    // Build LD_PRELOAD from existing entries (colon- and whitespace-separated),
    // de-duplicating by canonical path (handles aliases / symlinks / other paths)
    // and refusing to mix a DIFFERENT libvinput-preload.so version.
    // Architecture selection. Default "multi" lists both arch absolute
    // paths (loader picks the matching ELF class). Single-arch trees
    // (e.g. 64-bit Wine, whose loader fails when i386 preload entries
    // are present) can pin one arch with --arch=amd64|--arch=i386.
    let preload_dir_early = std::path::Path::new(&preload).parent().map(|d| d.to_path_buf());
    let i386_preload_early = preload_dir_early
        .as_ref()
        .map(|d| d.join("i386/libvinput-preload.so"));
    let i386_exists = i386_preload_early
        .as_ref()
        .map(|p| p.exists())
        .unwrap_or(false);
    let use_multi = arch == "multi" && i386_exists;
    let effective_preload = if arch == "i386" {
        match &i386_preload_early {
            Some(p) if i386_exists => p.to_string_lossy().to_string(),
            _ => {
                eprintln!("vinputctl: --arch=i386 requested but no i386 preload sibling exists");
                return 1;
            }
        }
    } else {
        preload.clone()
    };
    let preload_canon = std::fs::canonicalize(&effective_preload).ok();
    let existing = std::env::var("LD_PRELOAD").unwrap_or_default();
    let mut parts: Vec<String> = existing
        .split(|c: char| c == ':' || c.is_whitespace())
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect();
    for p in &parts {
        if std::fs::canonicalize(p).ok().as_ref() == preload_canon.as_ref() {
            continue; // same file via another path
        }
        let is_vinput_preload = std::path::Path::new(p)
            .file_name()
            .map(|n| n == "libvinput-preload.so")
            .unwrap_or(false)
            && std::fs::canonicalize(p).is_ok();
        if is_vinput_preload {
            eprintln!("vinputctl: a different libvinput-preload.so is already in LD_PRELOAD ({p}); refusing to mix versions");
            return 1;
        }
    }
    // Multi-arch: when an i386 sibling preload exists, reference the
    // library by bare soname and put both lib dirs on LD_LIBRARY_PATH so
    // the loader selects the ELF-class-correct file per child process
    // (an absolute amd64 path would be silently ignored by 32-bit apps).
    let preload_dir = std::path::Path::new(&preload).parent().map(|d| d.to_path_buf());
    let i386_dir = preload_dir.as_ref().map(|d| d.join("i386"));
    let multiarch = use_multi;
    let has_preload = parts.iter().any(|p| {
        std::fs::canonicalize(p).ok().as_ref() == preload_canon.as_ref()
            || (multiarch
                && std::path::Path::new(p).file_name().map(|n| n == "libvinput-preload.so").unwrap_or(false))
            || (!multiarch && std::path::Path::new(p) == std::path::Path::new(&effective_preload))
    });
    if !has_preload {
        if multiarch {
            // Both absolute paths: the loader silently skips the wrong-ELF-
            // class entry, and absolute paths survive environment scrubbing
            // by intermediaries (e.g. Wine's loader does not propagate
            // LD_LIBRARY_PATH to wineserver, which broke bare-soname lookup).
            parts.push(effective_preload.clone());
            if let Some(dir) = &preload_dir {
                parts.push(dir.join("i386/libvinput-preload.so").to_string_lossy().to_string());
            }
        } else {
            parts.push(effective_preload.clone());
        }
    }
    if use_udev && role != "producer" {
        if let Some(u) = udev_path(&effective_preload) {
            let u_canon = std::fs::canonicalize(&u).ok();
            for p in &parts {
                if std::fs::canonicalize(p).ok().as_ref() == u_canon.as_ref() {
                    continue;
                }
                let is_vinput_udev = std::path::Path::new(p)
                    .file_name()
                    .map(|n| n == "libvinput-udev.so")
                    .unwrap_or(false)
                    && std::fs::canonicalize(p).is_ok();
                if is_vinput_udev {
                    eprintln!("vinputctl: a different libvinput-udev.so is already in LD_PRELOAD ({p}); refusing to mix versions");
                    return 1;
                }
            }
            let has_u = parts.iter().any(|p| {
                std::fs::canonicalize(p).ok().as_ref() == u_canon.as_ref()
                    || (multiarch
                        && std::path::Path::new(p).file_name().map(|n| n == "libvinput-udev.so").unwrap_or(false))
            });
            if !has_u {
                if multiarch {
                    parts.push(u.clone());
                    if let Some(dir) = &preload_dir {
                        parts.push(dir.join("i386/libvinput-udev.so").to_string_lossy().to_string());
                    }
                } else {
                    parts.push(u.clone());
                }
            }
        }
    }
    let combined = parts.join(":");
    if arch == "i386" && !multiarch {
        if let Some(dir) = &preload_dir {
            let i386d = dir.join("i386").to_string_lossy().to_string();
            let existing_lp = std::env::var("LD_LIBRARY_PATH").unwrap_or_default();
            let mut lp = vec![i386d];
            for e in existing_lp.split(':') {
                if !e.is_empty() && !lp.iter().any(|x| x == e) { lp.push(e.to_string()); }
            }
            std::env::set_var("LD_LIBRARY_PATH", lp.join(":"));
        }
    }
    if multiarch {
        if let Some(dir) = &preload_dir {
            let mut lp = vec![
                dir.to_string_lossy().to_string(),
                dir.join("i386").to_string_lossy().to_string(),
            ];
            if let Ok(existing_lp) = std::env::var("LD_LIBRARY_PATH") {
                for e in existing_lp.split(':') {
                    if !e.is_empty() && !lp.iter().any(|x| x == e) {
                        lp.push(e.to_string());
                    }
                }
            }
            std::env::set_var("LD_LIBRARY_PATH", lp.join(":"));
        }
    }
    let mut cmd = Command::new(&command[0]);
    cmd.args(&command[1..])
        .env("VINPUT_MODE", "virtual")
        .env("VINPUT_ROLE", role)
        .env("VINPUT_SCOPE", scope)
        .env("VINPUT_ARCH", arch)
        .env("LD_PRELOAD", combined);
    if let Some(s) = socket {
        cmd.env("VINPUT_SOCKET", s);
    }
    if let Some(r) = real_input {
        cmd.env("VINPUT_REAL_INPUT", r);
    }
    let err = cmd.exec();
    eprintln!("vinputctl: exec failed: {err}");
    1
}

fn opt_value(args: &[String], i: &mut usize, name: &str, inline: Option<String>) -> String {
    if let Some(v) = inline {
        return v;
    }
    *i += 1;
    if *i >= args.len() {
        eprintln!("vinputctl: option --{name} needs a value");
        std::process::exit(2);
    }
    args[*i].clone()
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    // Global options before the subcommand (e.g. `vinputctl --socket PATH persist ...`).
    let mut idx = 0;
    while idx < args.len() {
        let a = &args[idx];
        if a == "--socket" || a.starts_with("--socket=") {
            let v = if let Some(v) = a.strip_prefix("--socket=") {
                v.to_string()
            } else {
                idx += 1;
                if idx >= args.len() {
                    eprintln!("vinputctl: --socket needs a value");
                    std::process::exit(2);
                }
                args[idx].clone()
            };
            std::env::set_var("VINPUT_SOCKET", v);
            idx += 1;
        } else if a == "--json" {
            idx += 1;
        } else {
            break;
        }
    }
    let rest_args: Vec<String> = args[idx..].to_vec();
    if rest_args.is_empty() {
        eprintln!("usage: vinputctl [--socket PATH] <doctor|list|watch|persist|demo|run> ...");
        std::process::exit(2);
    }
    let json = rest_args.iter().any(|a| a == "--json");
    let code = match rest_args[0].as_str() {
        "doctor" => cmd_doctor(json),
        "list" => cmd_list(json),
        "watch" => cmd_watch(json),
        "persist" => cmd_persist(&rest_args[1..]),
        "demo" => {
            let profile = rest_args
                .iter()
                .position(|a| a == "--profile")
                .and_then(|i| rest_args.get(i + 1))
                .map(|s| s.as_str())
                .unwrap_or("xbox360-compatible-v1");
            cmd_demo(profile)
        }
        "run" => {
            let mut scope = "application".to_string();
            let mut role = "both".to_string();
            let mut socket: Option<String> = None;
            let mut real_input: Option<String> = None;
            let mut use_udev = true;
            let mut arch = "multi".to_string();
            let mut rest: Vec<String> = Vec::new();
            let mut i = 1;
            while i < rest_args.len() {
                let a = rest_args[i].clone();
                if a == "--" {
                    rest = rest_args[i + 1..].to_vec();
                    break;
                }
                let (name, inline): (String, Option<String>) = if let Some(r) = a.strip_prefix("--")
                {
                    if let Some((n, v)) = r.split_once('=') {
                        (n.to_string(), Some(v.to_string()))
                    } else {
                        (r.to_string(), None)
                    }
                } else {
                    eprintln!("vinputctl: run: unexpected argument '{a}' (use -- COMMAND)");
                    std::process::exit(2);
                };
                match name.as_str() {
                    "scope" => scope = opt_value(&rest_args, &mut i, "scope", inline),
                    "role" => role = opt_value(&rest_args, &mut i, "role", inline),
                    "socket" => socket = Some(opt_value(&rest_args, &mut i, "socket", inline)),
                    "real-input" => real_input = Some(opt_value(&rest_args, &mut i, "real-input", inline)),
                    "arch" => arch = opt_value(&rest_args, &mut i, "arch", inline),
                    "no-udev" => {
                        if inline.is_some() {
                            eprintln!("vinputctl: run: --no-udev takes no value");
                            std::process::exit(2);
                        }
                        use_udev = false;
                    }
                    _ => {
                        eprintln!("vinputctl: run: unknown option '--{name}'");
                        std::process::exit(2);
                    }
                }
                i += 1;
            }
            if role != "producer" && role != "consumer" && role != "both" {
                eprintln!("vinputctl: run: invalid role '{role}' (producer|consumer|both)");
                std::process::exit(2);
            }
            if scope != "application" && scope != "session" {
                eprintln!("vinputctl: run: invalid scope '{scope}' (application|session)");
                std::process::exit(2);
            }
            if let Some(r) = &real_input {
                if r != "deny" && r != "allow" {
                    eprintln!("vinputctl: run: invalid --real-input '{r}' (deny|allow)");
                    std::process::exit(2);
                }
            }
            if arch != "multi" && arch != "amd64" && arch != "i386" {
                eprintln!("vinputctl: invalid --arch '{arch}' (multi|amd64|i386)");
                std::process::exit(2);
            }
            cmd_run(&scope, &role, socket.as_deref(), real_input.as_deref(), use_udev, &arch, &rest)
        }
        other => {
            eprintln!("vinputctl: unknown command {other}");
            2
        }
    };
    std::process::exit(code);
}