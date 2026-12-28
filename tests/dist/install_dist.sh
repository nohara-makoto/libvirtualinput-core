#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P6 clean-room distribution import test (no false positives).
#
# Uses ONLY installed artifacts (no source tree, no Cargo, no dev libs).  A
# missing REQUIRED binary is a FAIL, never a silent SKIP.  Covers: A/B coexist,
# A->B->A current switch with real launch, running-version reinstall (inode/SHA
# unchanged), running-version delete refused, non-managed protection, failure
# recovery, amd64+i386 SIMULTANEOUS clients on one broker, vinputctl run
# roundtrip, actual preload/udev load path + SHA256, and an execution count.
#
# Usage: tests/dist/install_dist.sh [DIST_TARBALL]
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
BUILD32="${VINPUT_BUILD_DIR32:-$ROOT/build32}"
TARBALL="${1:-$(ls -1 "$ROOT"/dist/libvirtualinput-*-linux-amd64.tar.gz 2>/dev/null | sort -V | tail -1)}"
[ -f "$TARBALL" ] || { echo "SKIP dist (no tarball; run scripts/make_dist.sh)"; exit 77; }

W="$(mktemp -d "${TMPDIR:-/tmp}/vinput-dist.XXXXXX")"
DP=""; PP=""; CP=""; A64=""; A32=""
cleanup() { local rc=$?; for p in "$A32" "$A64" "$CP" "$PP" "$DP"; do [ -n "$p" ] && kill "$p" 2>/dev/null || true; done; if [ "$rc" -ne 0 ]; then echo "logs kept: $W"; else rm -rf "$W"; fi; }
trap cleanup EXIT
NPASS=0; NFAIL=0
ok()  { echo "PASS $*"; NPASS=$((NPASS+1)); }
bad() { echo "FAIL $*"; NFAIL=$((NFAIL+1)); }
need() { # need <binary> <label>
    if [ -x "$1" ]; then return 0; fi
    bad "$2 (missing required binary: $1)"; return 1
}

# 1) extract + MANIFEST verify
tar xf "$TARBALL" -C "$W"
DISTA="$(find "$W" -mindepth 1 -maxdepth 1 -type d | head -1)"
[ -n "$DISTA" ] || { echo "SKIP dist (no extracted directory)"; exit 77; }
( cd "$DISTA" && sha256sum -c MANIFEST.txt >/dev/null 2>&1 ) && ok "manifest" || bad "manifest"

# Build a SECOND, different artifact B (different deploy id + content).
DISTB="$W/distB"; cp -a "$DISTA" "$DISTB"
echo "0.1.0-testb" > "$DISTB/VERSION"
echo "B" >> "$DISTB/README.md"
( cd "$DISTB" && find . -type f -o -type l | grep -v '^\./MANIFEST.txt$' | sort | while read -r f; do
    printf '%s  %s\n' "$(sha256sum "$f" | awk '{print $1}')" "$f"; done ) > "$DISTB/MANIFEST.txt"

PREFIX="$W/prefix"
INSTA="$(cd "$DISTA" && ./scripts/install.sh --prefix "$PREFIX" >/dev/null 2>&1; echo "$?")"
INSTB="$(cd "$DISTB" && ./scripts/install.sh --prefix "$PREFIX" >/dev/null 2>&1; echo "$?")"
IDA="$(cat "$DISTA/VERSION")"; IDB="$(cat "$DISTB/VERSION")"
VDIRA="$PREFIX/libvirtualinput/$IDA"; VDIRB="$PREFIX/libvirtualinput/$IDB"
{ [ "$INSTA" = 0 ] && [ "$INSTB" = 0 ] && [ -x "$VDIRA/bin/vinputd" ] && [ -x "$VDIRB/bin/vinputd" ]; } \
    && ok "A/B-coexist" || bad "A/B-coexist"

# 2) A -> B -> A current switch with real launch from `current`.
RUN="$W/run"; mkdir -p -m700 "$RUN"
export XDG_RUNTIME_DIR="$RUN"
unset LD_LIBRARY_PATH LD_PRELOAD
switch_ok=1
for pair in "$IDA:$DISTA" "$IDB:$DISTB" "$IDA:$DISTA"; do
    id="${pair%%:*}"; dist="${pair#*:}"
    ( cd "$dist" && ./scripts/install.sh --prefix "$PREFIX" --link-current >/dev/null 2>&1 )
    [ "$(readlink "$PREFIX/libvirtualinput/current")" = "$id" ] || { switch_ok=0; break; }
    SOCK="$RUN/switch-$id.sock"
    "$PREFIX/libvirtualinput/current/bin/vinputd" --socket "$SOCK" >"$W/sw-$id.log" 2>&1 & P=$!
    for _ in $(seq 1 100); do [ -S "$SOCK" ] && break; sleep 0.05; done
    [ -S "$SOCK" ] || { switch_ok=0; kill $P 2>/dev/null; break; }
    kill $P 2>/dev/null; wait $P 2>/dev/null
done
[ "$switch_ok" = 1 ] && ok "current-switch-A-B-A" || bad "current-switch-A-B-A"

# 3) running-version reinstall: inode + SHA unchanged, broker alive.
SOCK="$RUN/protect.sock"
"$VDIRA/bin/vinputd" --socket "$SOCK" >"$W/protect.log" 2>&1 & DP=$!
for _ in $(seq 1 100); do [ -S "$SOCK" ] && break; sleep 0.05; done
INO1="$(stat -c %i "$VDIRA/bin/vinputd")"; SHA1="$(sha256sum "$VDIRA/bin/vinputd" | awk '{print $1}')"
( cd "$DISTA" && ./scripts/install.sh --prefix "$PREFIX" >/dev/null 2>&1 )
INO2="$(stat -c %i "$VDIRA/bin/vinputd")"; SHA2="$(sha256sum "$VDIRA/bin/vinputd" | awk '{print $1}')"
{ [ "$INO1" = "$INO2" ] && [ "$SHA1" = "$SHA2" ] && kill -0 "$DP" 2>/dev/null; } \
    && ok "running-reinstall-unchanged" || bad "running-reinstall-unchanged"

# 4) running-version delete refused.
( cd "$DISTA" && ./scripts/uninstall.sh --prefix "$PREFIX" >/dev/null 2>&1 )
{ [ $? -ne 0 ] && [ -d "$VDIRA" ]; } && ok "running-delete-refused" || bad "running-delete-refused"
kill "$DP" 2>/dev/null; wait "$DP" 2>/dev/null; DP=""

# 5) non-managed file protection.
touch "$VDIRA/userfile"
( cd "$DISTA" && ./scripts/uninstall.sh --prefix "$PREFIX" >/dev/null 2>&1 )
{ [ $? -ne 0 ] && [ -f "$VDIRA/userfile" ]; } && ok "non-managed-protected" || bad "non-managed-protected"
rm -f "$VDIRA/userfile"

# 6) failure recovery: a tampered source must not disturb the installed A.
DISTC="$W/distC"; cp -a "$DISTA" "$DISTC"; echo x >> "$DISTC/lib/libvinput-preload.so"
( cd "$DISTC" && ./scripts/install.sh --prefix "$PREFIX" >/dev/null 2>&1 ); rc=$?
{ [ "$rc" -ne 0 ] && [ -x "$VDIRA/bin/vinputd" ]; } && ok "failure-recovery" || bad "failure-recovery"

# 7) amd64 + i386 clients SIMULTANEOUS on one broker + 8) vinputctl run roundtrip.
need "$BUILD/uhid_switch_producer" "producer-binary" && need "$BUILD/switch_pro_sdl_test" "sdl2-consumer" \
  && need "$BUILD/evdev_read_test" "amd64-consumer" && need "$BUILD32/evdev_read_test" "i386-consumer" || true
if [ -x "$BUILD/uhid_switch_producer" ] && [ -x "$BUILD/switch_pro_sdl_test" ] \
   && [ -x "$BUILD/evdev_read_test" ] && [ -x "$BUILD32/evdev_read_test" ]; then
    VDIR="$VDIRA"
    PRE="$VDIR/lib/libvinput-preload.so"; UDEV="$VDIR/lib/libvinput-udev.so"
    PRE32="$VDIR/lib/i386/libvinput-preload.so"; UDEV32="$VDIR/lib/i386/libvinput-udev.so"
    SOCK="$RUN/rt.sock"; export VINPUT_SOCKET="$SOCK"
    "$VDIR/bin/vinputd" --socket "$SOCK" >"$W/rt.log" 2>&1 & DP=$!
    for _ in $(seq 1 100); do [ -S "$SOCK" ] && break; sleep 0.05; done
    # 8) producer/consumer via vinputctl run (not direct LD_PRELOAD).
    SP_TOGGLE_Y=1 "$VDIR/bin/vinputctl" run --role=producer --real-input=deny -- "$BUILD/uhid_switch_producer" run-test >"$W/prod.log" 2>&1 & PP=$!
    for _ in $(seq 1 200); do grep -q '^ready' "$W/prod.log" 2>/dev/null && break; sleep 0.05; done
    "$VDIR/bin/vinputctl" run --role=consumer --real-input=deny -- "$BUILD/switch_pro_sdl_test" >"$W/cons.out" 2>&1
    grep -q 'switch pro ok' "$W/cons.out" && ok "vinputctl-run-roundtrip" || bad "vinputctl-run-roundtrip"
    # 9) actual preload/udev load path + SHA256 (capture a live consumer).
    NODE="$("$VDIR/bin/vinputctl" list 2>/dev/null | awk '/Switch Pro/{print $2; exit}')"; [ -n "$NODE" ] || NODE=/dev/input/event1000
    "$VDIR/bin/vinputctl" run --role=consumer --real-input=deny -- "$BUILD/evdev_read_test" "$NODE" 3 >"$W/c64.out" 2>&1 & CP=$!
    sleep 0.2
    LOADED="$(grep -i 'vinput-preload' /proc/$CP/maps 2>/dev/null | awk '{print $6}' | sort -u | head -1)"
    USHA="$(sha256sum "$LOADED" 2>/dev/null | awk '{print $1}')"; PSHA="$(sha256sum "$PRE" | awk '{print $1}')"
    { [ "$LOADED" = "$PRE" ] && [ "$USHA" = "$PSHA" ]; } && ok "preload-path-sha" || bad "preload-path-sha (got '$LOADED')"
    wait "$CP" 2>/dev/null; CP=""
    # 7) amd64 + i386 SIMULTANEOUS.
    LD_PRELOAD="$PRE:$UDEV" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$BUILD/evdev_read_test" "$NODE" 3 >"$W/a64.out" 2>&1 & A64=$!
    LD_PRELOAD="$PRE32:$UDEV32" VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny "$BUILD32/evdev_read_test" "$NODE" 3 >"$W/a32.out" 2>&1 & A32=$!
    wait "$A64" 2>/dev/null; r64=$?; wait "$A32" 2>/dev/null; r32=$?; A64=""; A32=""
    { [ "$r64" = 0 ] && [ "$r32" = 0 ]; } && ok "amd64+i386-simultaneous" || bad "amd64+i386-simultaneous"
    kill "$PP" 2>/dev/null; wait "$PP" 2>/dev/null; PP=""
    kill "$DP" 2>/dev/null; wait "$DP" 2>/dev/null; DP=""
else
    bad "required-binaries"
fi

# 10) execution count: a minimum number of checks must have run.
[ "$NPASS" -ge 10 ] && ok "exec-count($NPASS)" || bad "exec-count($NPASS<10)"

echo "---- $NPASS passed, $NFAIL failed ----"
[ "$NFAIL" = 0 ] && { echo "PASS dist-install (clean-room)"; exit 0; }
echo "FAIL dist-install"; exit 1