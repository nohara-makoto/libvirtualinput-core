#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P18b inner install-switch test (plain uid-1000 container, no systemd):
# install BOTH dist variants (standard + wayland) under one prefix,
# verify simultaneous coexistence, switch `current` forth and back
# (rollback), and smoke-check the broker from each `current` target.
# Tarballs are taken from $ROOT/release/ (persistent RC storage) or
# $ROOT/dist/ as fallback; paths are overridable via env for CI reuse:
#   STD_TAR=... WAYLAND_TAR=...
set -uo pipefail
ROOT=/work
export HOME=/tmp/p18b-home
export XDG_RUNTIME_DIR=/tmp/p18b-xdg
mkdir -p -m700 "$HOME" "$XDG_RUNTIME_DIR/libvirtualinput"
STD_TAR="${STD_TAR:-}"
WL_TAR="${WAYLAND_TAR:-}"
if [ -z "$STD_TAR" ]; then
  for c in "$ROOT/release/libvirtualinput-0.1.0-linux-amd64.tar.gz" "$ROOT/dist/libvirtualinput-0.1.0-linux-amd64.tar.gz"; do
    [ -f "$c" ] && { STD_TAR="$c"; break; }
  done
fi
if [ -z "$WL_TAR" ]; then
  for c in "$ROOT/release/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz" "$ROOT/dist/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz"; do
    [ -f "$c" ] && { WL_TAR="$c"; break; }
  done
fi
WORK=/tmp/p18b-switch
mkdir -p "$WORK"
FAIL=0
bad() { echo "FAIL $*"; FAIL=1; }
[ -n "$STD_TAR" ] && [ -f "$STD_TAR" ] || bad "standard tarball missing (STD_TAR=$STD_TAR)"
[ -n "$WL_TAR" ] && [ -f "$WL_TAR" ] || bad "wayland tarball missing (WAYLAND_TAR=$WL_TAR)"
echo "standard tarball: $STD_TAR"
echo "wayland tarball:  $WL_TAR"
[ "$FAIL" -eq 0 ] || exit 1

extract_install() { # $1=tarball $2=tag
  local dir="$WORK/src-$2"
  mkdir -p "$dir"
  tar xzf "$1" -C "$dir" || { bad "extract $2 failed"; return 1; }
  ls -d "$dir"/libvirtualinput-*/ | head -1
}

doctor_current() { # $1=label ; uses $HOME/.local/libvirtualinput/current
  local cur="$HOME/.local/libvirtualinput/current"
  local sock="$XDG_RUNTIME_DIR/libvirtualinput/control.sock"
  rm -f "$sock"
  "$cur/bin/vinputd" --socket "$sock" >"$WORK/daemon-$1.log" 2>&1 &
  local dpid=$!
  for _ in $(seq 1 200); do [ -S "$sock" ] && break; sleep 0.05; done
  if [ ! -S "$sock" ]; then bad "broker from current ($1) did not start"; kill $dpid 2>/dev/null; return; fi
  local out
  out=$("$cur/bin/vinputctl" --socket "$sock" doctor 2>&1 || true)
  echo "$out" | grep -q "daemon_reachable: true" || bad "doctor daemon_reachable failed ($1)"
  echo "$out" | grep -q "preload_amd64: true" || bad "doctor preload_amd64 failed ($1)"
  kill $dpid 2>/dev/null || true
  wait $dpid 2>/dev/null || true
  echo "doctor via current ($1) ok"
}

echo "=== install standard ==="
STD_SRC=$(extract_install "$STD_TAR" standard) || exit 1
( cd "$STD_SRC" && ./scripts/install.sh --user --link-current ) >"$WORK/install-std.log" 2>&1 \
  || { bad "standard install failed"; tail -10 "$WORK/install-std.log"; }
CUR="$HOME/.local/libvirtualinput/current"
STD_ID=$(cat "$STD_SRC/VERSION")
echo "standard VERSION=$STD_ID current->$(readlink "$CUR")"
[ "$(readlink "$CUR")" = "$STD_ID" ] || bad "current not standard after first install"
[ -x "$CUR/bin/vinputd" ] || bad "standard current/bin/vinputd missing"
if [ -e "$CUR/bin/vinput-wayland" ]; then bad "standard variant unexpectedly contains bin/vinput-wayland"; fi
doctor_current standard

echo "=== install wayland side by side ==="
WL_SRC=$(extract_install "$WL_TAR" wayland) || exit 1
( cd "$WL_SRC" && ./scripts/install.sh --user --link-current ) >"$WORK/install-wl.log" 2>&1 \
  || { bad "wayland install failed"; tail -10 "$WORK/install-wl.log"; }
WL_ID=$(cat "$WL_SRC/VERSION")
echo "wayland VERSION=$WL_ID current->$(readlink "$CUR")"
[ "$WL_ID" != "$STD_ID" ] || bad "deploy_id not distinguished between variants ($STD_ID)"
case "$WL_ID" in *-wayland) : ;; *) bad "wayland deploy_id lacks -wayland suffix: $WL_ID";; esac
[ "$(readlink "$CUR")" = "$WL_ID" ] || bad "current not wayland after second install"
[ -d "$HOME/.local/libvirtualinput/$STD_ID" ] || bad "standard install dir vanished after wayland install"
[ -x "$CUR/bin/vinput-wayland" ] || bad "wayland current/bin/vinput-wayland missing"
doctor_current wayland

echo "=== rollback: switch current back to standard ==="
( cd "$STD_SRC" && ./scripts/install.sh --user --link-current ) >"$WORK/rollback-std.log" 2>&1 \
  || { bad "rollback reinstall failed"; tail -10 "$WORK/rollback-std.log"; }
[ "$(readlink "$CUR")" = "$STD_ID" ] || bad "current did not roll back to standard (now: $(readlink "$CUR"))"
[ -d "$HOME/.local/libvirtualinput/$WL_ID" ] || bad "wayland install dir vanished after rollback"
if [ -e "$CUR/bin/vinput-wayland" ]; then bad "rolled-back current unexpectedly has vinput-wayland"; fi
doctor_current rollback

echo "=== switch forward again to wayland ==="
( cd "$WL_SRC" && ./scripts/install.sh --user --link-current ) >"$WORK/reswitch-wl.log" 2>&1 \
  || { bad "re-switch to wayland failed"; tail -10 "$WORK/reswitch-wl.log"; }
[ "$(readlink "$CUR")" = "$WL_ID" ] || bad "current did not switch back to wayland"
doctor_current reswitch

echo "installed variants: $(ls "$HOME/.local/libvirtualinput" | grep -v install.lock | tr '\n' ' ')"
for f in install-std.log install-wl.log rollback-std.log reswitch-wl.log daemon-standard.log daemon-wayland.log daemon-rollback.log daemon-reswitch.log; do
  cp "$WORK/$f" /work-out/ 2>/dev/null || { echo "FAIL: evidence copy $f"; FAIL=1; }
done
if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p18b install-switch test (dual variant install, current switch, rollback)"
  exit 0
fi
echo "FAIL: p18b install-switch test"
exit 1
