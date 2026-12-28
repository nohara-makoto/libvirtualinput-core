#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""CORE-QA-3: mode=off transparency differential probe.

Runs a fixed battery of ordinary libc/OS operations and prints one
normalized result line per op. The harness runs this with no preload,
with preload+mode=off, and with preload+mode=virtual (broker absent);
off must match none exactly, virtual must match except operations on
virtual paths (reported separately by the caller).
"""
import ctypes, errno, fcntl, mmap, os, socket, stat, sys

def rec(name, val):
    print(f"{name}={val}", flush=True)

def attempt(name, fn):
    try:
        rec(name, fn())
    except OSError as e:
        rec(name, f"ERR{e.errno}")

def op_open():
    fd = os.open("/etc/hosts", os.O_RDONLY)
    data = os.read(fd, 32); fstat = os.fstat(fd)
    info = (len(data), stat.S_ISREG(fstat.st_mode), fstat.st_size > 0)
    os.close(fd); return info
attempt("open_read_fstat", op_open)
attempt("stat", lambda: (stat.S_ISREG(os.stat("/etc/hosts").st_mode),
                         os.stat("/etc/hosts").st_size > 0,
                         stat.S_ISDIR(os.stat("/tmp").st_mode)))
attempt("stat_missing_errno", lambda: os.stat("/nonexistent-xyz"))
attempt("readlink", lambda: os.readlink("/proc/self/exe").split("/")[-1])
attempt("listdir_tmp", lambda: isinstance(os.listdir("/tmp"), list))
def op_dup():
    fd = os.open("/etc/hosts", os.O_RDONLY)
    d = os.dup(fd); flags = fcntl.fcntl(d, 3)  # F_GETFL
    os.close(fd); os.close(d); return flags is not None
attempt("dup_fcntl", op_dup)
def _ioctl_bad():
    fd = os.open("/etc/hosts", os.O_RDONLY); os.close(fd)
    return fcntl.ioctl(fd, 0x5401, b"\0"*16)  # closed fd -> EBADF
attempt("ioctl_badfd_errno", _ioctl_bad)
attempt("mmap_anon", lambda: (lambda m: (len(m), m.__class__.__name__))(mmap.mmap(-1, 16)))
def op_socket():
    a, b = socket.socketpair()
    a.sendall(b"hi"); r = b.recv(2)
    a.close(); b.close(); return r
attempt("socketpair", op_socket)
def op_fork():
    pid = os.fork()
    if pid == 0:
        os._exit(7)
    _, status = os.waitpid(pid, 0)
    return os.waitstatus_to_exitcode(status)
attempt("fork_wait", op_fork)
def op_dlopen():
    lib = ctypes.CDLL("libc.so.6")
    fn = getattr(lib, "getpid")
    fn.restype = ctypes.c_int
    return fn() > 0
attempt("dlopen_dlsym", op_dlopen)
attempt("open_missing_errno", lambda: os.open("/nonexistent-xyz", os.O_RDONLY))
attempt("getcwd", lambda: os.getcwd().startswith("/"))
rec("argv0_present", bool(sys.argv))
print("PROBE_DONE")
