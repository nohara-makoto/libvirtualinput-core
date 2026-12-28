#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P6: run the README Quick Start commands verbatim in a clean, isolated HOME and
# verify observable results (doctor OK, persistent device created, demo emits and
# destroys a device).  SKIPs (77) only if no dist tarball exists.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
TARBALL="${1:-$(ls -1 "$ROOT"/dist/libvirtualinput-*-linux-amd64.tar.gz 2>/dev/null | sort -V | tail -1)}"
[ -f "$TARBALL" ] || { echo "SKIP readme-quickstart (no tarball)"; exit 77; }

W="$(mktemp -d "${TMPDIR:-/tmp}/vinput-readme.XXXXXX")"
HOME_DIR="$W/home"; mkdir -p "$HOME_DIR"
DP=""
cleanup() { local rc=$?; [ -n "$DP" ] && kill "$DP" 2>/dev/null || true; if [ "$rc" -ne 0 ]; then echo "logs kept: $W"; else rm -rf "$W"; fi; }
trap cleanup EXIT
fail=0
ok() { echo "PASS $*"; }
bad() { echo "FAIL $*"; fail=1; }

tar xf "$TARBALL" -C "$W"
DIST="$(find "$W" -mindepth 1 -maxdepth 1 -type d | head -1)"
[ -n "$DIST" ] || { echo "SKIP readme-quickstart (no extracted directory)"; exit 77; }
( cd "$DIST" && HOME="$HOME_DIR" ./scripts/install.sh --user --link-current >/dev/null 2>&1 ) \
    && ok "install" || bad "install"

export HOME="$HOME_DIR"
export XDG_RUNTIME_DIR="$W/run"; mkdir -p -m700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
unset LD_PRELOAD LD_LIBRARY_PATH
BIN="$HOME/.local/libvirtualinput/current/bin"

"$BIN/vinputd" --socket "$VINPUT_SOCKET" >"$W/daemon.log" 2>&1 & DP=$!
for _ in $(seq 1 100); do [ -S "$VINPUT_SOCKET" ] && break; sleep 0.05; done
[ -S "$VINPUT_SOCKET" ] && ok "broker-ready" || bad "broker-ready"

"$BIN/vinputctl" doctor >/dev/null 2>&1 && ok "doctor" || bad "doctor"

"$BIN/vinputctl" persist create vinput-keyboard-v1 >/dev/null 2>&1
"$BIN/vinputctl" persist create vinput-mouse-rel-v1 >/dev/null 2>&1
"$BIN/vinputctl" persist list --json 2>/dev/null | grep -q 'vinput-keyboard' \
    && ok "persist-list" || bad "persist-list"

# Producer demo (real): emits events then destroys the device.
DEMO="$("$BIN/vinputctl" demo 2>&1)"
echo "$DEMO" | grep -q 'created device' && echo "$DEMO" | grep -q 'destroyed device' \
    && ok "demo-emit-destroy" || { bad "demo-emit-destroy"; echo "$DEMO" | sed 's/^/    /'; }

[ "$fail" = 0 ] && { echo "PASS readme-quickstart"; exit 0; }
echo "FAIL readme-quickstart"; exit 1