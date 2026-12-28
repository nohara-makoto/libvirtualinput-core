#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P17e deploy test (inner): runs inside a systemd-PID1 container as the
# unprivileged "tester" user with a lingered systemd --user instance.
# Exercises the real deployment path:
#   dist tarball (VI_DIST_WAYLAND=1) -> install.sh --user --link-current
#   -> examples/systemd/vinput-wayland.service lifecycle
#   (start / key flow / stop-with-release / kill -9 + on-failure restart)
#   -> current/bin/vinput-wayland under dist preload -> headless sway ->
#   wl_test_client assertions (segment-isolated).
# Env (set by run_deploy_test.sh / su session): HOME, XDG_RUNTIME_DIR,
# WAYLAND_DISPLAY is chosen here (wayland-1) and imported into the user
# manager environment, mirroring a graphical session.
set -uo pipefail
export HOME="${HOME:?HOME required}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR required}"
export WAYLAND_DISPLAY=wayland-1
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_EVENTS=1
unset VINPUT_SOCKET
WORK=/tmp/p17deploy
mkdir -p "$WORK" "$XDG_RUNTIME_DIR/libvirtualinput"
ROOT=/work
BUILD="$ROOT/build"
BWAY="$ROOT/build-wayland"
# Wayland variant tarball (P18b naming); fall back to the standard name
# for older dist layouts (the bin/vinput-wayland check below then fails
# with a clear message).
if [ -f "$ROOT/release/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz" ]; then
  DIST_TAR="$ROOT/release/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz"
elif [ -f "$ROOT/dist/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz" ]; then
  DIST_TAR="$ROOT/dist/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz"
else
  DIST_TAR="$ROOT/dist/libvirtualinput-0.1.0-linux-amd64.tar.gz"
fi
SOCK="$XDG_RUNTIME_DIR/libvirtualinput/control.sock"
FAIL=0
bad() { echo "FAIL $*"; FAIL=1; }
seg_offset() { wc -l < "$1" 2>/dev/null || echo 0; }
wait_grep_from() {
  local f="$1" pat="$2" secs="${3:-5}" off="${4:-0}" waited=0
  while [ "$waited" -lt "$secs" ]; do
    tail -n "+$((off+1))" "$f" 2>/dev/null | grep -qE "$pat" && return 0
    sleep 0.2; waited=$((waited+1))
  done
  tail -n "+$((off+1))" "$f" 2>/dev/null | grep -qE "$pat"
}
echo "=== deploy env: uid=$(id -u) HOME=$HOME XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR XDG=$XDG_RUNTIME_DIR"
systemctl --user status >/dev/null 2>&1 || { echo "FAIL: systemd --user not reachable"; systemctl --user status 2>&1 | head -5; exit 1; }
echo "systemd --user reachable"

echo "=== install dist (VI_DIST_WAYLAND=1 tarball) ==="
[ -f "$DIST_TAR" ] || bad "dist tarball missing: $DIST_TAR (build with VI_DIST_WAYLAND=1 scripts/make_dist.sh)"
if [ -f "$DIST_TAR" ]; then
  tar tzf "$DIST_TAR" >"$WORK/tarlist.txt" 2>"$WORK/tarerr.log" || bad "dist tarball unreadable"
  grep -q "bin/vinput-wayland" "$WORK/tarlist.txt" || bad "dist tarball lacks bin/vinput-wayland (was it built with VI_DIST_WAYLAND=1?)"
  mkdir -p "$WORK/dist-src"
  tar xzf "$DIST_TAR" -C "$WORK/dist-src" || bad "dist extract failed"
  DISTDIR=$(ls -d "$WORK/dist-src"/libvirtualinput-*/ | head -1)
  ( cd "$DISTDIR" && ./scripts/install.sh --user --link-current ) >"$WORK/install.log" 2>&1 || { bad "install.sh failed"; tail -10 "$WORK/install.log"; }
  CUR="$HOME/.local/libvirtualinput/current"
  [ -L "$CUR" ] || bad "current symlink not created by install.sh --link-current"
  [ -x "$CUR/bin/vinput-wayland" ] || bad "current/bin/vinput-wayland missing/not executable"
  [ -x "$CUR/bin/vinputd" ] || bad "current/bin/vinputd missing"
  echo "installed: current -> $(readlink "$CUR")"
fi
CUR="$HOME/.local/libvirtualinput/current"

echo "=== broker + persistent devices (dist binaries, default socket path) ==="
"$CUR/bin/vinputd" --socket "$SOCK" >"$WORK/daemon.log" 2>&1 &
DPID=$!
for _ in $(seq 1 200); do [ -S "$SOCK" ] && break; sleep 0.05; done
[ -S "$SOCK" ] || bad "dist broker socket did not appear at $SOCK"
for prof in vinput-keyboard-v1 vinput-mouse-rel-v1 vinput-mouse-abs-v1; do
  "$CUR/bin/vinputctl" persist create "$prof" >/dev/null 2>&1 || bad "persist create $prof failed"
done
echo "persistent devices created via dist vinputctl"

echo "=== headless sway + client ==="
export HOME_BAK="$HOME"
printf '%s\n' 'output HEADLESS-1 resolution 1280x720' 'xwayland enable' > "$WORK/sway.conf"
sway -c "$WORK/sway.conf" >"$WORK/sway.log" 2>&1 &
SPID=$!
for _ in $(seq 1 200); do [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && break; sleep 0.1; done
[ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] || { bad "sway socket missing"; tail -10 "$WORK/sway.log"; }
sleep 1
timeout 300 "$BWAY/wl_test_client" >"$WORK/wlclient.log" 2>&1 &
WPID=$!
sleep 2

inject() {
  LD_PRELOAD="$CUR/lib/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
    "$BUILD/vinput_inject" "$@" >>"$WORK/inject.log" 2>&1
}

echo "=== systemd --user service lifecycle ==="
mkdir -p "$HOME/.config/systemd/user"
cp "$ROOT/examples/systemd/vinput-wayland.service" "$HOME/.config/systemd/user/vinput-wayland.service" \
  || bad "cannot install service sample"
systemctl --user daemon-reload || bad "daemon-reload failed"
# Mirror a graphical session: the service inherits session environment.
systemctl --user import-environment WAYLAND_DISPLAY XDG_RUNTIME_DIR || bad "import-environment failed"

systemd_is_active() { systemctl --user is-active vinput-wayland.service >/dev/null 2>&1; }
wait_active() {
  local n=0
  while [ "$n" -lt 50 ]; do systemd_is_active && return 0; sleep 0.2; n=$((n+1)); done
  return 1
}

echo "--- start service"
systemctl --user start vinput-wayland.service || bad "service start command failed"
wait_active || bad "service did not become active"
MAIN1=$(systemctl --user show -p MainPID --value vinput-wayland.service)
echo "MainPID=$MAIN1"
systemctl --user status vinput-wayland.service --no-pager 2>&1 | head -6
OFF1=$(seg_offset "$WORK/wlclient.log")
inject key 30 1; sleep 0.3
inject key 30 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF1" || bad "KEY_A via systemd service bridge not seen"
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF1" || bad "KEY_A release via systemd service bridge not seen"

echo "--- stop service releases held key"
OFF2=$(seg_offset "$WORK/wlclient.log")
LD_PRELOAD="$CUR/lib/libvinput-preload.so" VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny VINPUT_PERSIST=1 \
  "$BUILD/vinput_inject" holdkey 32 20 >"$WORK/hold.log" 2>&1 &
HPID=$!
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=32 state=1" 5 "$OFF2" || bad "KEY_D hold press not seen"
systemctl --user stop vinput-wayland.service || bad "service stop failed"
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=32 state=0" 5 "$OFF2" || bad "service stop did not release held KEY_D"
systemd_is_active && bad "service still active after stop"
kill $HPID 2>/dev/null || true

echo "--- abnormal exit (kill -9 MainPID) triggers on-failure restart"
systemctl --user start vinput-wayland.service || bad "service restart-start failed"
wait_active || bad "service did not become active (2nd start)"
MAIN2=$(systemctl --user show -p MainPID --value vinput-wayland.service)
echo "MainPID(2nd)=$MAIN2"
[ -n "$MAIN2" ] && [ "$MAIN2" != "0" ] || bad "MainPID invalid on 2nd start"
# The unit's ExecStart ends in `exec`, so MainPID is the bridge itself;
# tolerate the brief pre-exec sh phase by preferring a child pid if any.
BRPID=$(pgrep -P "$MAIN2" 2>/dev/null | head -1)
[ -n "$BRPID" ] || BRPID="$MAIN2"
echo "killing bridge pid=$BRPID (MainPID=$MAIN2)"
kill -9 "$BRPID" 2>/dev/null || bad "kill -9 bridge failed"
# Restart=on-failure with RestartSec=2: poll for a new MainPID + active.
RESTARTED=0
for _ in $(seq 1 75); do
  sleep 0.2
  if systemd_is_active; then
    MAIN3=$(systemctl --user show -p MainPID --value vinput-wayland.service)
    if [ -n "$MAIN3" ] && [ "$MAIN3" != "0" ] && [ "$MAIN3" != "$MAIN2" ]; then RESTARTED=1; break; fi
  fi
done
[ "$RESTARTED" -eq 1 ] || bad "service did not restart with a new MainPID after kill -9"
echo "restarted MainPID=${MAIN3:-?}"
# The recreated virtual keyboard does not re-enter the pre-existing
# surface in sway; restart the client so the fresh surface receives
# keyboard-enter from the already-running bridge.
OFF3=$(seg_offset "$WORK/wlclient.log")
CPID=$(pgrep -P "$WPID" 2>/dev/null | head -1)
[ -n "$CPID" ] && kill "$CPID" 2>/dev/null
kill "$WPID" 2>/dev/null || true
sleep 1
timeout 300 "$BWAY/wl_test_client" >>"$WORK/wlclient.log" 2>&1 &
WPID=$!
sleep 2
swaymsg '[title="wl-test-client"] focus' >/dev/null 2>&1 || true
sleep 0.5
inject key 30 1; sleep 0.3
inject key 30 0; sleep 0.5
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=1" 5 "$OFF3" || bad "KEY_A after on-failure restart not seen"
wait_grep_from "$WORK/wlclient.log" "WLEVENT key .*keycode=30 state=0" 5 "$OFF3" || bad "KEY_A release after on-failure restart not seen"

echo "--- final stop"
systemctl --user stop vinput-wayland.service || bad "final service stop failed"
systemd_is_active && bad "service still active after final stop"
journalctl --user -u vinput-wayland.service --no-pager >"$WORK/journal.log" 2>&1 || true

kill $WPID $SPID $DPID 2>/dev/null || true
sleep 0.5
for f in install.log daemon.log sway.log wlclient.log inject.log hold.log journal.log; do
  cp "$WORK/$f" /work-out/ || { echo "FAIL: evidence copy $f"; FAIL=1; }
done
systemctl --user status vinput-wayland.service --no-pager >"$WORK/service-status.log" 2>&1 || true
cp "$WORK/service-status.log" /work-out/ || { echo "FAIL: evidence copy service-status.log"; FAIL=1; }

if [ "$FAIL" -eq 0 ]; then
  echo "PASS: p17 deploy test (dist + systemd user service lifecycle)"
  exit 0
fi
echo "FAIL: p17 deploy test"
exit 1
