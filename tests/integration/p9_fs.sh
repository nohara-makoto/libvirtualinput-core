#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P9: virtual input filesystem transparency.
#
# Verifies stat/lstat/statx/fstatat/access/faccessat/open and
# opendir/readdir on /dev/input and virtual device nodes, that attributes
# match the broker descriptor, that a non-existent virtual node is ENOENT,
# and that the /dev/input mtime changes when devices are added.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vinput-fs.XXXXXX")"
SERVER_PID=""; P1=""; P2=""
cleanup() { [ -n "$P2" ] && kill "$P2" 2>/dev/null || true; [ -n "$P1" ] && kill "$P1" 2>/dev/null || true; [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
export XDG_RUNTIME_DIR="$WORK/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"; export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
"$ROOT/target/debug/vinputd" --socket "$VINPUT_SOCKET" >"$WORK/daemon.log" 2>&1 & SERVER_PID=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done

PRE="$BUILD/libvinput-preload.so"
runp() { env LD_PRELOAD="${VINPUT_LD_PRELOAD_PREFIX:+$VINPUT_LD_PRELOAD_PREFIX:}$PRE" VINPUT_MODE=virtual VINPUT_ROLE=consumer "$@"; }

"$BUILD/producer" 400 >"$WORK/p1.log" 2>&1 & P1=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/p1.log" 2>/dev/null && break; sleep 0.05; done
m1=$(runp stat -c %Y /dev/input)
runp "$BUILD/fs_probe" /dev/input/event1000 /dev/input/event9999 >"$WORK/probe1.out" 2>&1

"$BUILD/producer" 400 >"$WORK/p2.log" 2>&1 & P2=$!
for _ in $(seq 1 100); do grep -q '^ready ' "$WORK/p2.log" 2>/dev/null && break; sleep 0.05; done
m2=$(runp stat -c %Y /dev/input)

fail=0
ck() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }

# /dev/input is a directory, mtime changes on add
ck "dir-type" '[ "$(runp stat -c %F /dev/input)" = "directory" ]'
ck "dir-trailing-slash" '[ "$(runp stat -c %F /dev/input/)" = "directory" ]'
ck "mtime-changes" '[ -n "$m1" ] && [ -n "$m2" ] && [ "$m2" -gt "$m1" ]'
# event1000 is a char device with major 13 minor 1000
ck "chr-type" 'grep -q "type=chr rdev=13:1000" "$WORK/probe1.out"'
ck "lstat-chr" 'grep -q "lstat: r=0.*type=chr rdev=13:1000" "$WORK/probe1.out"'
ck "statx-chr" 'grep -q "statx: r=0.*type=chr rdev=13:1000" "$WORK/probe1.out"'
ck "fstatat-ok" 'grep -q "fstatat: r=0" "$WORK/probe1.out"'
ck "access-ok" 'grep -q "access(F_OK): r=0" "$WORK/probe1.out"'
ck "open-ok" 'grep -q "open: fd=[0-9]" "$WORK/probe1.out"'
ck "fstat-ok" 'grep -q "fstat type=chr" "$WORK/probe1.out"'
# non-existent virtual node -> ENOENT
ck "enoent" 'grep -q "stat: r=-1 errno=2" "$WORK/probe1.out"'
# trailing slash on a char node -> ENOTDIR; X_OK denied
ck "trailing-nondir" 'grep -q "stat-trailing: r=-1 errno=20" "$WORK/probe1.out"'
ck "access-xok" 'grep -q "access(X_OK): r=-1 errno=13" "$WORK/probe1.out"'
# non-virtual scandir works (leak-free under LSan)
ck "scandir-tmp" 'grep -q "scandir(/tmp): n=[0-9]" "$WORK/probe1.out"'
# opendir/readdir on /dev/input/
ck "opendir" 'grep -q "opendir(/dev/input/): OK" "$WORK/probe1.out"'
ck "readdir-event" 'grep -q "entry event1000" "$WORK/probe1.out"'
# real coreutils
ck "ls" 'runp ls -1 /dev/input | grep -q event1000'
ck "ls-slash" 'runp ls -1 /dev/input/ | grep -q event1000'
ck "test-e" 'runp test -e /dev/input/event1000'
ck "test-c" 'runp test -c /dev/input/event1000'
ck "file-type" 'runp file /dev/input/event1000 | grep -qi "character special"'

if [ "$fail" -eq 0 ]; then echo "PASS fs"; exit 0; fi
echo "FAIL fs"; exit 1