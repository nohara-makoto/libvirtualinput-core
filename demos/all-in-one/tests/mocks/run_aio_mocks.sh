#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# run_aio_mocks.sh — lifecycle mocks for the AIO entrypoint (no real demo stack).
#
# Usage: tests/mocks/run_aio_mocks.sh <aio-image>
#
# The real entrypoint runs with stubbed stack/MWS/setup/pair commands and a real
# demo-cert.sh (openssl leaf generated and validated).  Cases:
#   fresh:           cert before stack; CPU/auto; setup/pair once; init marker;
#                    MWS CWD=/moonlight-web; real PID/PGID; supervision
#   existing:        setup/pair skipped; cert/pair preserved; marker backfill
#   existing-nomarker: same without aio-init-complete (backfilled, no reset)
#   partial:         cert/key without pair marker -> fail before start, no wipe
#   stale-ready:     stale /data ready not accepted; partial fail/no wipe
#   invalid-perms:   fails before start with ownership diagnostic
#   term:            TERM terminates both groups (including a grandchild)
#   stack-exit:      stack death terminates MWS and exits nonzero
#   mws-exit:        MWS death terminates stack and exits nonzero
#   startup-timeout: bounded failure, no curl/retry inflation, no MWS start
#   gpu-fail-fast:   explicit gpu without devices fails before stack start
#   mode-mismatch:   ready mode/encoder mismatch is rejected and cleaned up
#
# The mock containers run as the image UID 1000 with named volumes.  The
# invalid-permission helper uses a rootless root helper container only to chmod
# a test volume; it is not the demo runtime.

set -u
IMG="${1:-}"
if [ -z "$IMG" ]; then
    echo "usage: $0 <aio-image>" >&2
    exit 64
fi
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/aio-mocks.XXXXXX") || exit 1
FAIL=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; FAIL=1; }

VOLS=""
cleanup_all() {
    for v in $VOLS; do podman volume rm -f "$v" >/dev/null 2>&1 || true; done
    podman ps -a --format '{{.Names}}' | grep -E '^aio-mock-' | xargs -r podman rm -f >/dev/null 2>&1 || true
    rm -rf "$ROOT"
}
trap cleanup_all EXIT

mkdir -p "$ROOT/stubs"
chmod 0755 "$ROOT" "$ROOT/stubs"
cp "$(cd "$(dirname "$0")" && pwd)/stubs/make_valid_mws_state.py" "$ROOT/stubs/" 2>/dev/null || true

cat >"$ROOT/stubs/stack.sh" <<'STACK'
#!/bin/sh
echo "MOCK stack start pid=$$ pgid=$(ps -o pgid= -p $$ | tr -d ' ') mode=${LVI_MODE:-} encoder=${LVI_ENCODER:-} final=${LVI_FINAL_MODE:-} fresh=${LVI_FRESH:-}" >>/data/mock-events.log
echo "stack-start" >>/data/mock-events.log
# Grandchild in the same process group; must receive group TERM.
sh -c 'trap "echo grandchild-term >>/data/mock-events.log; exit 0" TERM INT; sleep 300' &
GP=$!
trap 'echo "MOCK stack term" >>/data/mock-events.log; echo "stack-term" >>/data/mock-events.log; kill $GP 2>/dev/null; exit 0' TERM INT
mkdir -p "${LVI_RUNTIME_STATE:-/tmp/aio-runtime/state}"
if [ "${LVI_FRESH:-0}" = 1 ]; then
    if [ ! -s /data/sunshine/cert ] || [ ! -s /data/sunshine/pkey ]; then
        echo "FAIL cert-missing-before-stack" >&2
        echo "FAIL cert-missing-before-stack" >"${LVI_RUNTIME_STATE:-/tmp/aio-runtime/state}/failure"
        exit 1
    fi
    openssl x509 -in /data/sunshine/cert -noout >/dev/null 2>&1 || {
        echo "FAIL cert-invalid" >&2
        echo "FAIL cert-invalid" >"${LVI_RUNTIME_STATE:-/tmp/aio-runtime/state}/failure"
        exit 1
    }
fi
if [ "${STUB_NEVER_READY:-0}" = 1 ]; then
    sleep 300
fi
if [ -n "${STUB_READY_MODE:-}" ]; then
    printf 'mode=%s\nencoder=%s\nsocket=wayland-0\n' "$STUB_READY_MODE" "${STUB_READY_ENCODER:-nvenc}" \
        >"${LVI_RUNTIME_STATE:-/tmp/aio-runtime/state}/ready"
else
    printf 'mode=%s\nencoder=%s\nsocket=wayland-0\n' "${LVI_MODE:-cpu}" "${LVI_ENCODER:-libx264}" \
        >"${LVI_RUNTIME_STATE:-/tmp/aio-runtime/state}/ready"
fi
echo "MOCK stack ready"
if [ -n "${STACK_EXIT_AFTER:-}" ]; then
    sleep "$STACK_EXIT_AFTER"
    echo "MOCK stack forced exit" >>/data/mock-events.log
    echo "stack-exit" >>/data/mock-events.log
    exit 3
fi
sleep 300
STACK

cat >"$ROOT/stubs/mws.sh" <<'MWS'
#!/bin/sh
echo "MOCK mws start pid=$$ cwd=$(pwd) args=$*" >>/data/mock-events.log
echo "mws-start" >>/data/mock-events.log
SRV=""
trap 'echo "MOCK mws term" >>/data/mock-events.log; echo "mws-term" >>/data/mock-events.log; [ -n "$SRV" ] && kill "$SRV" 2>/dev/null; exit 0' TERM INT
python3 -m http.server 8080 --bind 127.0.0.1 >/dev/null 2>&1 &
SRV=$!
if [ -n "${MWS_EXIT_AFTER:-}" ]; then
    sleep "$MWS_EXIT_AFTER"
    echo "MOCK mws forced exit" >>/data/mock-events.log
    echo "mws-exit" >>/data/mock-events.log
    kill "$SRV" 2>/dev/null || true
    exit 4
fi
wait "$SRV"
MWS

cat >"$ROOT/stubs/ssh.sh" <<'SSH'
#!/bin/sh
echo "MOCK ssh start pid=$$" >>/data/mock-events.log
if [ -f /data/ssh-exit ]; then
    sleep 3
    echo "MOCK ssh forced exit" >>/data/mock-events.log
    exit 0
fi
sleep 300
SSH

cat >"$ROOT/stubs/setup.sh" <<'SETUP'
#!/bin/sh
echo "MOCK demo-setup called url=${SUNSHINE_URL:-} cert=${SUNSHINE_CERT:-}" >>/data/mock-events.log
SETUP

cat >"$ROOT/stubs/pair" <<'PAIR'
#!/bin/sh
echo "MOCK pair called user=${DEMO_USER:-demo} mws=$1 sun=$2 bad_init=${PAIR_BAD_INIT_MARKER:-0} bad_pair=${PAIR_BAD_PAIR_MARKER:-0}" >>/data/mock-events.log
# Simulated pinned MWS durable state: the real MWS creates data.json on
# login/pair.  The entrypoint must require it before READY/backfill.
if [ "${PAIR_MOCK_DURABLE:-1}" = 1 ]; then
    mkdir -p /data/mws
    /stubs/make_valid_mws_state.py /data/mws/data.json
fi
if [ "${PAIR_BAD_INIT_MARKER:-0}" = 1 ]; then
    mkdir -p /data/sunshine/aio-init-complete
fi
if [ "${PAIR_BAD_PAIR_MARKER:-0}" = 1 ]; then
    mkdir -p /data/sunshine/pair.ok
fi
PAIR

chmod +x "$ROOT/stubs/"*

newvol() {
    v="aio-mock-$1-$$"
    podman volume create "$v" >/dev/null || return 1
    VOLS="$VOLS $v"
    printf '%s\n' "$v"
}

vol_run() {
    podman run --rm --user 1000:1000 -v "$1:/data:rw" \
        --entrypoint /bin/sh "$IMG" -c "$2" 2>/dev/null
}

vol_run_stubs() {
    podman run --rm --user 1000:1000 -v "$1:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
        --entrypoint /bin/sh "$IMG" -c "$2" 2>/dev/null
}

events() {
    vol_run "$1" 'cat /data/mock-events.log 2>/dev/null || true'
}

data_hashes() {
    vol_run "$1" 'sha256sum /data/sunshine/cert /data/sunshine/pkey 2>/dev/null || true'
}

data_ls() {
    vol_run "$1" 'ls -la /data/sunshine /data/mws 2>/dev/null || true'
}

prep_existing() {
    _v=$1
    _marker=${2:-yes}
    vol_run "$_v" '
set -e
mkdir -p /data/sunshine /data/mws
/usr/local/bin/demo-cert.sh /data/sunshine >/dev/null
echo "dummy sunshine.conf" >/data/sunshine/sunshine.conf
printf "fresh_setup=0\nuser=demo\n" >/data/sunshine/pair.ok
' 2>/dev/null || true
    vol_run_stubs "$_v" '/stubs/make_valid_mws_state.py /data/mws/data.json' 2>/dev/null || true
    if [ "$_marker" = yes ]; then
        vol_run "$_v" 'printf "fresh_setup=0\nmode=cpu\nencoder=libx264\n" >/data/sunshine/aio-init-complete' 2>/dev/null || true
    fi
}

# run_detached NAME VOL [extra env assignments...]
run_detached() {
    _name=$1; _vol=$2; shift 2
    podman run -d --name "$_name" \
        --cap-drop=ALL --security-opt no-new-privileges \
        --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
        -v "$_vol:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
        -e PATH="/stubs:$PATH" \
        -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
        -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
        -e LVI_STARTUP_TIMEOUT=10 -e LVI_MWS_TIMEOUT=5 \
        "$@" "$IMG" >/dev/null
}

# Standard editable profile (no cap-drop/NNP/read-only) so SSH/sudo can start.
run_detached_standard() {
    _name=$1; _vol=$2; shift 2
    podman run -d --name "$_name" \
        --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
        -v "$_vol:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
        -e PATH="/stubs:$PATH" \
        -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
        -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
        -e LVI_STARTUP_TIMEOUT=10 -e LVI_MWS_TIMEOUT=5 \
        "$@" "$IMG" >/dev/null
}

wait_log() {
    _name=$1; _pat=$2; _limit=${3:-25}
    _i=0
    while [ "$_i" -lt "$_limit" ]; do
        if podman logs "$_name" 2>&1 | grep -q "$_pat"; then return 0; fi
        sleep 0.5; _i=$((_i + 1))
    done
    return 1
}

wait_exited() {
    _name=$1; _limit=${2:-30}
    _i=0
    while [ "$_i" -lt "$_limit" ]; do
        _s=$(podman inspect -f '{{.State.Status}}' "$_name" 2>/dev/null || echo running)
        [ "$_s" = exited ] && return 0
        sleep 0.5; _i=$((_i + 1))
    done
    return 1
}

exit_code() {
    podman inspect -f '{{.State.ExitCode}}' "$1" 2>/dev/null || echo 999
}

stop_and_log() {
    _name=$1
    podman stop -t 10 "$_name" >/dev/null 2>&1 || true
    podman logs "$_name" 2>&1 || true
}

# ---------------------------------------------------------------- fresh
VOL=$(newvol fresh) || exit 1
run_detached aio-mock-fresh "$VOL"
if wait_log aio-mock-fresh 'supervision active' 30; then
    sleep 1
    LOG=$(podman logs aio-mock-fresh 2>&1 || true)
    EV=$(events "$VOL")
    ok "fresh: supervision reached"
    echo "$LOG" | grep -q 'generating demo certificate.*before stack start' \
        && ok "fresh: cert generated before stack start" || bad "fresh: cert/stack order"
    _FPID=$(printf '%s\n' "$LOG" | sed -n 's/.*stack pid\/pgid=\([0-9]*\) launcher=\([0-9]*\).*/\1 \2/p' | head -1)
    if [ -n "$_FPID" ]; then
        set -- $_FPID
        if [ "$1" = "$2" ]; then ok "fresh: direct stack PID/PGID ($_FPID)"; else bad "fresh: PID/PGID differ ($_FPID)"; fi
    else
        bad "fresh: stack PID/PGID marker"
    fi
    echo "$EV" | grep -q 'mode=cpu encoder=libx264 final=auto fresh=1' \
        && ok "fresh: auto selected CPU/libx264 with fresh=1" || bad "fresh: mode env/fresh flag"
    echo "$EV" | grep -q 'cwd=/moonlight-web' \
        && ok "fresh: MWS started from /moonlight-web" || bad "fresh: MWS CWD"
    [ "$(printf '%s\n' "$EV" | grep -c 'MOCK demo-setup called')" = 1 ] \
        && ok "fresh: setup once" || bad "fresh: setup count"
    [ "$(printf '%s\n' "$EV" | grep -c 'MOCK pair called')" = 1 ] \
        && ok "fresh: pair once" || bad "fresh: pair count"
    vol_run "$VOL" 'test -s /data/sunshine/pair.ok && test -s /data/sunshine/aio-init-complete' \
        && ok "fresh: pair/init markers written" || bad "fresh: markers missing"
    echo "$LOG" | grep -q 'LVI_READY fresh_setup=1' \
        && ok "fresh: LVI_READY fresh_setup=1" || bad "fresh: LVI_READY"
else
    bad "fresh: supervision not reached"
    podman logs aio-mock-fresh 2>&1 | tail -40
fi
stop_and_log aio-mock-fresh >/dev/null
# cleanup markers are ephemeral; the persistent pair/init must remain
vol_run "$VOL" 'test -s /data/sunshine/aio-init-complete && test -s /data/sunshine/pair.ok' \
    && ok "fresh: persistent init/pair markers after stop" || bad "fresh: markers lost"

# ---------------------------------------------------------------- existing (marker)
VOL=$(newvol existing) || exit 1
prep_existing "$VOL" yes
BEFORE=$(data_hashes "$VOL")
run_detached aio-mock-existing "$VOL"
if wait_log aio-mock-existing 'supervision active' 30; then
    sleep 1
    LOG=$(podman logs aio-mock-existing 2>&1 || true)
    EV=$(events "$VOL")
    echo "$LOG" | grep -q 'existing /data detected' && ok "existing: detected/preserved" || bad "existing: not detected"
    echo "$LOG" | grep -q 'skipping demo setup/pair' && ok "existing: setup/pair skipped" || bad "existing: setup/pair not skipped"
    ! printf '%s\n' "$EV" | grep -q 'MOCK demo-setup called' && ok "existing: no setup call" || bad "existing: setup called"
    ! printf '%s\n' "$EV" | grep -q 'MOCK pair called' && ok "existing: no pair call" || bad "existing: pair called"
    [ "$BEFORE" = "$(data_hashes "$VOL")" ] && ok "existing: cert/key unchanged" || bad "existing: cert/key changed"
    vol_run "$VOL" 'test -s /data/sunshine/aio-init-complete' && ok "existing: init marker present" || bad "existing: marker missing"
else
    bad "existing: supervision not reached"
    podman logs aio-mock-existing 2>&1 | tail -40
fi
stop_and_log aio-mock-existing >/dev/null

# ---------------------------------------------------------------- existing (no marker)
VOL=$(newvol existing-nomarker) || exit 1
prep_existing "$VOL" no
run_detached aio-mock-existing-nomarker "$VOL"
if wait_log aio-mock-existing-nomarker 'supervision active' 30; then
    sleep 1
    LOG=$(podman logs aio-mock-existing-nomarker 2>&1 || true)
    echo "$LOG" | grep -q 'backfilled init marker' && ok "existing-nomarker: marker backfilled" || bad "existing-nomarker: no backfill"
    echo "$LOG" | grep -q 'skipping demo setup/pair' && ok "existing-nomarker: setup/pair skipped" || bad "existing-nomarker: setup/pair not skipped"
    vol_run "$VOL" 'test -s /data/sunshine/aio-init-complete && test -s /data/sunshine/pair.ok' \
        && ok "existing-nomarker: valid state not reset" || bad "existing-nomarker: state not preserved"
else
    bad "existing-nomarker: supervision not reached"
    podman logs aio-mock-existing-nomarker 2>&1 | tail -40
fi
stop_and_log aio-mock-existing-nomarker >/dev/null

# ---------------------------------------------------------------- existing: MWS durable state empty
VOL=$(newvol existing-mws-empty) || exit 1
vol_run "$VOL" '
set -e
mkdir -p /data/sunshine /data/mws
/usr/local/bin/demo-cert.sh /data/sunshine >/dev/null
printf "fresh_setup=0\nuser=demo\n" >/data/sunshine/pair.ok
# deliberately no /data/mws/data.json (real MWS durable state)
' 2>/dev/null || true
BEFORE=$(data_hashes "$VOL")
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_STARTUP_TIMEOUT=3 -e LVI_MWS_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'refusing to backfill/READY/reset/overwrite' && ok "existing-mws-empty: no backfill/READY with empty MWS state" || bad "existing-mws-empty: no durable-state diagnostic"
printf '%s' "$OUT" | grep -q 'backfilled init marker' && bad "existing-mws-empty: backfilled marker" || ok "existing-mws-empty: no marker backfill"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "existing-mws-empty: stack started" || ok "existing-mws-empty: no stack start"
printf '%s' "$OUT" | grep -q 'LVI_READY' && bad "existing-mws-empty: READY emitted" || ok "existing-mws-empty: no READY"
[ "$RC" = 2 ] && ok "existing-mws-empty: exit 2" || bad "existing-mws-empty: exit $RC"
[ "$BEFORE" = "$(data_hashes "$VOL")" ] && ok "existing-mws-empty: cert/key not modified" || bad "existing-mws-empty: cert/key modified"
vol_run "$VOL" 'test ! -e /data/sunshine/aio-init-complete' && ok "existing-mws-empty: init marker not created" || bad "existing-mws-empty: init marker created"

# ---------------------------------------------------------------- existing: opposite side missing
VOL=$(newvol existing-opposite-missing) || exit 1
vol_run_stubs "$VOL" '
set -e
mkdir -p /data/sunshine /data/mws
/stubs/make_valid_mws_state.py /data/mws/data.json
# deliberately no pair.ok / init marker (valid state but one-side marker missing)
' 2>/dev/null || true
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_STARTUP_TIMEOUT=3 -e LVI_MWS_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'partial /data' && ok "existing-opposite-missing: clear partial fail" || bad "existing-opposite-missing: no partial diagnostic"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "existing-opposite-missing: stack started" || ok "existing-opposite-missing: no stack start"
printf '%s' "$OUT" | grep -q 'LVI_READY' && bad "existing-opposite-missing: READY emitted" || ok "existing-opposite-missing: no READY"
[ "$RC" = 2 ] && ok "existing-opposite-missing: exit 2" || bad "existing-opposite-missing: exit $RC"

# ---------------------------------------------------------------- fresh marker write failures
for _case in marker-failure-pair marker-failure-init; do
    VOL=$(newvol "$_case") || exit 1
    if [ "$_case" = marker-failure-pair ]; then _extra='-e PAIR_BAD_PAIR_MARKER=1'; _needle='pair marker'; else _extra='-e PAIR_BAD_INIT_MARKER=1'; _needle='init marker'; fi
    run_detached "aio-mock-$_case" "$VOL" $_extra
    if wait_exited "aio-mock-$_case" 30; then
        _rc=$(exit_code "aio-mock-$_case")
        [ "$_rc" != 0 ] && ok "$_case: nonzero exit ($_rc)" || bad "$_case: exit 0"
        LOG=$(podman logs "aio-mock-$_case" 2>&1 || true)
        printf '%s\n' "$LOG" | grep -q 'refusing READY' && ok "$_case: READY refused on marker write failure" || bad "$_case: no READY-refusal diagnostic"
        printf '%s\n' "$LOG" | grep -q 'LVI_READY\|supervision active' && bad "$_case: READY/supervision emitted" || ok "$_case: no READY/supervision"
    else
        bad "$_case: container did not exit"
        podman logs "aio-mock-$_case" 2>&1 | tail -30
    fi
    podman stop -t 5 "aio-mock-$_case" >/dev/null 2>&1 || true
done

# ---------------------------------------------------------------- session rc/autostart config-only
VOL=$(newvol session-config) || exit 1
vol_run "$VOL" '
set -e
mkdir -p /data/home/.config/labwc
cat > /data/home/.config/labwc/rc.xml <<"XML"
<?xml version="1.0" encoding="UTF-8"?>
<labwc_config>
  <core>
  </core>
  <keyboard>
    <default />
    <keybind key="A-Return">
      <action name="Execute"><command>custom-terminal --user-setting</command></action>
    </keybind>
    <keybind key="C-A-x">
      <action name="Execute"><command>custom-extra</command></action>
    </keybind>
  </keyboard>
  <mouse>
    <default />
  </mouse>
</labwc_config>
XML
printf "custom-autostart --user-setting\n" > /data/home/.config/labwc/autostart
chmod +x /data/home/.config/labwc/autostart
' 2>/dev/null || true
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" --entrypoint /usr/local/bin/session-unified.sh \
    -e HOME=/data/home -e LVI_SESSION_CONFIG_ONLY=1 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'config-only OK' && ok "session-config: config-only path OK" || bad "session-config: config-only failed"
[ "$RC" = 0 ] && ok "session-config: exit 0" || bad "session-config: exit $RC"
vol_run "$VOL" '
set -e
grep -q "custom-terminal --user-setting" /data/home/.config/labwc/rc.xml
grep -q "key=\"C-A-x\"" /data/home/.config/labwc/rc.xml
grep -q "key=\"C-A-Space\"" /data/home/.config/labwc/rc.xml
! grep -q "managed-by: aio-session" /data/home/.config/labwc/rc.xml
grep -q "custom-autostart --user-setting" /data/home/.config/labwc/autostart
! grep -q "managed-by: aio-session" /data/home/.config/labwc/autostart
test ! -e /data/home/.config/labwc/rc.xml.aio.new
test ! -e /data/home/.config/labwc/rc.xml.tmp
' 2>/dev/null && ok "session-config: custom rc/autostart preserved, only C-A-Space merged, no tmp" || bad "session-config: rc/autostart preservation/merge"

# ---------------------------------------------------------------- menu merge helper fixture
VOL=$(newvol menu-merge) || exit 1
if MERGE_OUT=$(vol_run "$VOL" '
set -e
mkdir -p /data/home/.config/labwc
cat > /data/home/.config/labwc/menu.xml <<"XML"
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
  <menu id="root-menu">
    <item label="Custom User Item">
      <action name="Execute"><command>custom-app</command></action>
    </item>
  </menu>
</openbox_menu>
XML
cat > /data/home/.config/labwc/menu.candidate.xml <<"XML"
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
  <menu id="root-menu">
    <item label="Terminal">
      <action name="Execute"><command>xfce4-terminal</command></action>
    </item>
    <item label="Gamepad Test">
      <action name="Execute"><command>gamepad_tester</command></action>
    </item>
  </menu>
</openbox_menu>
XML
python3 /usr/local/bin/aio-merge-menu.py \
  /data/home/.config/labwc/menu.xml \
  /data/home/.config/labwc/menu.candidate.xml \
  /data/home/.config/labwc/menu.merged.xml
grep -q "Custom User Item" /data/home/.config/labwc/menu.merged.xml
grep -q "Terminal" /data/home/.config/labwc/menu.merged.xml
grep -q "Gamepad Test" /data/home/.config/labwc/menu.merged.xml
python3 -c "import sys, xml.etree.ElementTree as ET; ET.parse(sys.argv[1])" /data/home/.config/labwc/menu.merged.xml
test ! -e /data/home/.config/labwc/menu.xml.tmp
echo MENU_MERGE_OK
' 2>&1); then
    ok "menu-merge: custom item preserved + static items merged, valid XML, no tmp"
else
    bad "menu-merge: helper merge/preservation"
    printf '%s\n' "$MERGE_OUT" | tail -40
    vol_run "$VOL" 'ls -la /data/home/.config/labwc; echo ---; cat /data/home/.config/labwc/menu.merged.xml 2>/dev/null' 2>&1 | tail -40
fi

# ---------------------------------------------------------------- sunshine.conf merge
VOL=$(newvol sunshine-conf) || exit 1
vol_run "$VOL" '
set -e
mkdir -p /data/sunshine
cat > /data/sunshine/sunshine.conf <<"CONF"
# user-owned comment
custom_user_key = keep-me
encoder = x264
capture = x11
CONF
' 2>/dev/null || true
if SUN_OUT=$(podman run --rm -v "$VOL:/data:rw" \
    --entrypoint /usr/local/bin/aio-sunshine-conf-merge.sh "$IMG" \
    /data/sunshine/sunshine.conf libx264 switch 47989 "http://localhost:47989" /data/sunshine 2>&1); then
    ok "sunshine-conf: valid user file merged (no backup)"
else
    bad "sunshine-conf: merge failed"
    printf '%s\n' "$SUN_OUT" | tail -20
fi
vol_run "$VOL" '
set -e
grep -q "custom_user_key = keep-me" /data/sunshine/sunshine.conf
grep -q "^encoder = libx264$" /data/sunshine/sunshine.conf
grep -q "^capture = wlr$" /data/sunshine/sunshine.conf
grep -q "^# managed-by: aio-entrypoint$" /data/sunshine/sunshine.conf
test -z "$(ls /data/sunshine/*.bak /data/sunshine/*.user-* /data/sunshine/*.tmp /data/sunshine/*.new 2>/dev/null | head -1)"
' 2>/dev/null && ok "sunshine-conf: unrelated key preserved, managed keys updated, no backup/tmp" || bad "sunshine-conf: preservation/no-backup"

# damaged file: fail closed and leave it untouched
vol_run "$VOL" 'printf "this is not key=value\n" > /data/sunshine/sunshine.conf'
set +e
podman run --rm -v "$VOL:/data:rw" \
    --entrypoint /usr/local/bin/aio-sunshine-conf-merge.sh "$IMG" \
    /data/sunshine/sunshine.conf libx264 switch 47989 "http://x" /data/sunshine \
    >/tmp/sunshine-damaged.out 2>&1
DRC=$?
set -e
[ "$DRC" = 3 ] && ok "sunshine-conf: damaged file exits 3" || bad "sunshine-conf: damaged exit $DRC"
vol_run "$VOL" 'grep -q "this is not key=value" /data/sunshine/sunshine.conf && ! ls /data/sunshine/sunshine.conf.aio.new' 2>/dev/null \
    && ok "sunshine-conf: damaged file untouched" || bad "sunshine-conf: damaged file modified"

# ---------------------------------------------------------------- MWS data.json schema fixtures
prep_existing_no_init() {
    _v=$1
    vol_run "$_v" '
set -e
mkdir -p /data/sunshine /data/mws
/usr/local/bin/demo-cert.sh /data/sunshine >/dev/null
echo "dummy sunshine.conf" >/data/sunshine/sunshine.conf
printf "fresh_setup=0\nuser=demo\n" >/data/sunshine/pair.ok
' 2>/dev/null || true
    vol_run_stubs "$_v" '/stubs/make_valid_mws_state.py /data/mws/data.json' 2>/dev/null || true
}

run_existing_invalid() {
    _name=$1; _vol=$2
    BEFORE=$(data_hashes "$_vol")
    set +e
    OUT=$(podman run --rm \
        --cap-drop=ALL --security-opt no-new-privileges \
        --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
        -v "$_vol:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
        -e PATH="/stubs:$PATH" \
        -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
        -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
        -e LVI_STARTUP_TIMEOUT=3 -e LVI_MWS_TIMEOUT=3 \
        "$IMG" 2>&1)
    RC=$?
    set -e
    echo "$OUT" | grep -q 'refusing to backfill/READY/reset/overwrite' && ok "$_name: structural fail-closed diagnostic" || bad "$_name: no structural fail-closed diagnostic"
    printf '%s' "$OUT" | grep -q 'LVI_READY' && bad "$_name: READY emitted" || ok "$_name: no READY"
    printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "$_name: stack started" || ok "$_name: no stack start"
    [ "$RC" = 2 ] && ok "$_name: exit 2" || bad "$_name: exit $RC"
    [ "$BEFORE" = "$(data_hashes "$_vol")" ] && ok "$_name: cert/key not modified" || bad "$_name: cert/key modified"
    vol_run "$_vol" 'test ! -e /data/sunshine/aio-init-complete' && ok "$_name: init marker not backfilled" || bad "$_name: init marker backfilled"
}

VOL=$(newvol existing-mws-malformed) || exit 1
prep_existing_no_init "$VOL"
vol_run "$VOL" 'printf "{\"version\":\"3\",\n" > /data/mws/data.json' 2>/dev/null || true
run_existing_invalid existing-mws-malformed "$VOL"

VOL=$(newvol existing-mws-empty-object) || exit 1
prep_existing_no_init "$VOL"
vol_run "$VOL" 'printf "{}\n" > /data/mws/data.json' 2>/dev/null || true
run_existing_invalid existing-mws-empty-object "$VOL"

VOL=$(newvol existing-mws-marker-only) || exit 1
prep_existing_no_init "$VOL"
vol_run "$VOL" 'printf "{\"mock\":true}\n" > /data/mws/data.json' 2>/dev/null || true
run_existing_invalid existing-mws-marker-only "$VOL"

VOL=$(newvol existing-mws-unpaired) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --unpaired' 2>/dev/null || true
run_existing_invalid existing-mws-unpaired "$VOL"

VOL=$(newvol existing-mws-no-password) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --no-password' 2>/dev/null || true
run_existing_invalid existing-mws-no-password "$VOL"

# password old 2x lengths (must be rejected), bad/one bad pubkeys, external-only
VOL=$(newvol existing-mws-password-old-lengths) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --old-lengths' 2>/dev/null || true
run_existing_invalid existing-mws-password-old-lengths "$VOL"

VOL=$(newvol existing-mws-both-bad-keys) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --both-bad-keys' 2>/dev/null || true
run_existing_invalid existing-mws-both-bad-keys "$VOL"

VOL=$(newvol existing-mws-one-bad-key) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --one-bad-key' 2>/dev/null || true
run_existing_invalid existing-mws-one-bad-key "$VOL"

VOL=$(newvol existing-mws-external-only) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --external-only' 2>/dev/null || true
run_existing_invalid existing-mws-external-only "$VOL"

# whitespace hex (hex::decode rejects it) and iterations=0 (cannot authenticate)
VOL=$(newvol existing-mws-whitespace-hex) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --whitespace-hex' 2>/dev/null || true
run_existing_invalid existing-mws-whitespace-hex "$VOL"

VOL=$(newvol existing-mws-iterations-zero) || exit 1
prep_existing_no_init "$VOL"
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --iterations-zero' 2>/dev/null || true
run_existing_invalid existing-mws-iterations-zero "$VOL"

# valid modified state (extra user/host, changed hash) must be preserved, not reset
VOL=$(newvol existing-mws-valid-modified) || exit 1
prep_existing "$VOL"
BEFORE_DATA=$(vol_run "$VOL" 'sha256sum /data/mws/data.json' | awk '{print $1}')
vol_run_stubs "$VOL" '/stubs/make_valid_mws_state.py /data/mws/data.json --extra-user --extra-host --modify-password' 2>/dev/null || true
EXPECTED_DATA=$(vol_run "$VOL" 'sha256sum /data/mws/data.json' | awk '{print $1}')
run_detached existing-mws-valid-modified "$VOL"
if wait_log existing-mws-valid-modified 'LVI_READY' 30; then
    ok "existing-mws-valid-modified: READY with valid modified state"
else
    bad "existing-mws-valid-modified: no READY"
    podman logs existing-mws-valid-modified 2>&1 | tail -40
fi
if wait_log existing-mws-valid-modified 'stack pid/pgid' 30; then
    ok "existing-mws-valid-modified: stack started"
else
    bad "existing-mws-valid-modified: no stack start"
fi
[ "$BEFORE_DATA" != "$EXPECTED_DATA" ] && ok "existing-mws-valid-modified: fixture modified before run" || bad "existing-mws-valid-modified: fixture not modified"
AFTER_DATA=$(vol_run "$VOL" 'sha256sum /data/mws/data.json' | awk '{print $1}')
[ "$AFTER_DATA" = "$EXPECTED_DATA" ] && ok "existing-mws-valid-modified: data.json preserved (no reset/overwrite)" || bad "existing-mws-valid-modified: data.json changed"
podman stop -t 5 existing-mws-valid-modified >/dev/null 2>&1 || true
podman rm -f existing-mws-valid-modified >/dev/null 2>&1 || true

# ---------------------------------------------------------------- partial
VOL=$(newvol partial) || exit 1
vol_run "$VOL" '
set -e
mkdir -p /data/sunshine /data/mws
/usr/local/bin/demo-cert.sh /data/sunshine >/dev/null
echo "stale config" >/data/sunshine/sunshine.conf
' 2>/dev/null || true
BEFORE=$(data_hashes "$VOL")
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_STARTUP_TIMEOUT=3 -e LVI_MWS_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'partial /data' && ok "partial: clear fail before start" || bad "partial: no partial diagnostic"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "partial: stack started" || ok "partial: no stack start"
printf '%s' "$OUT" | grep -q 'MOCK demo-setup called' && bad "partial: setup called" || ok "partial: no setup call"
[ "$RC" = 2 ] && ok "partial: exit 2" || bad "partial: exit $RC"
[ "$BEFORE" = "$(data_hashes "$VOL")" ] && ok "partial: cert/key not modified" || bad "partial: cert/key modified"

# ---------------------------------------------------------------- stale ready
VOL=$(newvol stale-ready) || exit 1
vol_run "$VOL" '
set -e
mkdir -p /data/sunshine /data/mws
/usr/local/bin/demo-cert.sh /data/sunshine >/dev/null
echo "mode=cpu
encoder=libx264" >/data/sunshine/ready
echo "stale mws ready" >/data/mws/ready
' 2>/dev/null || true
BEFORE=$(data_hashes "$VOL")
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_STARTUP_TIMEOUT=3 -e LVI_MWS_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'removed stale ephemeral runtime markers' && ok "stale-ready: stale marker removed" || bad "stale-ready: stale marker not removed"
echo "$OUT" | grep -q 'partial /data' && ok "stale-ready: not treated as ready" || bad "stale-ready: stale ready accepted"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "stale-ready: stack started" || ok "stale-ready: no stack start"
[ "$BEFORE" = "$(data_hashes "$VOL")" ] && ok "stale-ready: cert/key not modified" || bad "stale-ready: cert/key modified"

# ---------------------------------------------------------------- invalid perms
VOL=$(newvol badperm) || exit 1
podman run --rm --user 0:0 -v "$VOL:/data:rw" --entrypoint /bin/sh "$IMG" \
    -c 'chmod 0500 /data' >/dev/null 2>&1 || true
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_STARTUP_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'not writable' && ok "invalid-perms: fails before start with diagnostic" || bad "invalid-perms: no diagnostic"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "invalid-perms: stack started" || ok "invalid-perms: no stack start"
[ "$RC" = 2 ] && ok "invalid-perms: exit 2" || bad "invalid-perms: exit $RC"

# ---------------------------------------------------------------- TERM (grandchild)
VOL=$(newvol term) || exit 1
run_detached aio-mock-term "$VOL"
if wait_log aio-mock-term 'supervision active' 30; then
    sleep 1
    podman stop -t 10 aio-mock-term >/dev/null 2>&1 || true
    sleep 1
    EV=$(events "$VOL")
    printf '%s\n' "$EV" | grep -q 'stack-term' && ok "TERM: stack group terminated" || bad "TERM: stack not terminated"
    printf '%s\n' "$EV" | grep -q 'mws-term' && ok "TERM: MWS group terminated" || bad "TERM: MWS not terminated"
    printf '%s\n' "$EV" | grep -q 'grandchild-term' && ok "TERM: grandchild in group terminated" || bad "TERM: grandchild survived"
    LOG=$(podman logs aio-mock-term 2>&1 || true)
    printf '%s\n' "$LOG" | grep -q 'received SIGTERM/SIGINT' && ok "TERM: entrypoint shutdown log" || bad "TERM: no shutdown log"
else
    bad "TERM: supervision not reached"
    podman logs aio-mock-term 2>&1 | tail -40
fi

# ---------------------------------------------------------------- stack exit
VOL=$(newvol stackexit) || exit 1
run_detached aio-mock-stackexit "$VOL" -e STACK_EXIT_AFTER=2
if wait_exited aio-mock-stackexit 30; then
    RC=$(exit_code aio-mock-stackexit)
    [ "$RC" != 0 ] && ok "stack-exit: nonzero exit ($RC)" || bad "stack-exit: exit 0"
    LOG=$(podman logs aio-mock-stackexit 2>&1 || true)
    EV=$(events "$VOL")
    printf '%s\n' "$LOG" | grep -q 'stack exited; terminating MWS' && ok "stack-exit: MWS terminated" || bad "stack-exit: MWS not terminated"
    printf '%s\n' "$EV" | grep -q 'mws-term' && ok "stack-exit: MWS term marker" || bad "stack-exit: MWS no term"
    printf '%s\n' "$EV" | grep -q 'stack-exit' && ok "stack-exit: stack exit observed" || bad "stack-exit: no stack exit marker"
else
    bad "stack-exit: container did not exit"
    podman logs aio-mock-stackexit 2>&1 | tail -40
fi

# ---------------------------------------------------------------- MWS exit
VOL=$(newvol mwsexit) || exit 1
run_detached aio-mock-mwsexit "$VOL" -e MWS_EXIT_AFTER=2
if wait_exited aio-mock-mwsexit 30; then
    RC=$(exit_code aio-mock-mwsexit)
    [ "$RC" != 0 ] && ok "mws-exit: nonzero exit ($RC)" || bad "mws-exit: exit 0"
    LOG=$(podman logs aio-mock-mwsexit 2>&1 || true)
    EV=$(events "$VOL")
    printf '%s\n' "$LOG" | grep -q 'MWS exited; terminating stack' && ok "mws-exit: stack terminated" || bad "mws-exit: stack not terminated"
    printf '%s\n' "$EV" | grep -q 'stack-term' && ok "mws-exit: stack term marker" || bad "mws-exit: stack no term"
else
    bad "mws-exit: container did not exit"
    podman logs aio-mock-mwsexit 2>&1 | tail -40
fi

# ---------------------------------------------------------------- supervision alive (SSH disabled)
VOL=$(newvol alive-both) || exit 1
run_detached aio-mock-aliveboth "$VOL"
if wait_log aio-mock-aliveboth 'supervision active' 30; then
    sleep 6
    if podman inspect -f '{{.State.Running}}' aio-mock-aliveboth | grep -q true; then
        ok "alive-both: stack+MWS alive after 6 ticks (SSH disabled)"
    else
        bad "alive-both: container exited while both children alive"
    fi
    podman stop -t 10 aio-mock-aliveboth >/dev/null 2>&1 || true
else
    bad "alive-both: supervision not reached"
    podman logs aio-mock-aliveboth 2>&1 | tail -40
fi

# ---------------------------------------------------------------- supervision SSH alive (3 children)
VOL=$(newvol ssh-alive) || exit 1
run_detached_standard aio-mock-sshalive "$VOL" \
    -e LVI_SSH_SCRIPT=/stubs/ssh.sh \
    -e AIO_SSH_MODE=demo-shell -e AIO_SSH_DEMO_PASSWORD=test -e AIO_SSH_PORT=2222
if wait_log aio-mock-sshalive 'supervision active' 30; then
    sleep 6
    if podman inspect -f '{{.State.Running}}' aio-mock-sshalive | grep -q true; then
        ok "ssh-alive: stack+MWS+SSH alive after 6 ticks"
    else
        bad "ssh-alive: container exited while 3 children alive"
    fi
    podman stop -t 10 aio-mock-sshalive >/dev/null 2>&1 || true
    sleep 1
    LOG=$(podman logs aio-mock-sshalive 2>&1 || true)
    printf '%s\n' "$LOG" | grep -q 'received SIGTERM/SIGINT' && ok "ssh-alive: TERM shutdown log" || bad "ssh-alive: no TERM shutdown log"
else
    bad "ssh-alive: supervision not reached"
    podman logs aio-mock-sshalive 2>&1 | tail -40
fi

# ---------------------------------------------------------------- supervision SSH single exit
VOL=$(newvol ssh-exit) || exit 1
vol_run "$VOL" 'touch /data/ssh-exit'
run_detached_standard aio-mock-sshxit "$VOL" \
    -e LVI_SSH_SCRIPT=/stubs/ssh.sh \
    -e AIO_SSH_MODE=demo-shell -e AIO_SSH_DEMO_PASSWORD=test -e AIO_SSH_PORT=2222
if wait_exited aio-mock-sshxit 30; then
    RC=$(exit_code aio-mock-sshxit)
    [ "$RC" = 7 ] && ok "ssh-exit: exit 7 ($RC)" || bad "ssh-exit: expected 7, got $RC"
    LOG=$(podman logs aio-mock-sshxit 2>&1 || true)
    EV=$(events "$VOL")
    printf '%s\n' "$LOG" | grep -q 'SSH demo-shell exited' && ok "ssh-exit: SSH reason logged" || bad "ssh-exit: no SSH reason"
    printf '%s\n' "$EV" | grep -q 'stack-term' && ok "ssh-exit: stack terminated" || bad "ssh-exit: stack not terminated"
    printf '%s\n' "$EV" | grep -q 'mws-term' && ok "ssh-exit: MWS terminated" || bad "ssh-exit: MWS not terminated"
else
    bad "ssh-exit: container did not exit"
    podman logs aio-mock-sshxit 2>&1 | tail -40
fi

# ---------------------------------------------------------------- supervision all exit (converge)
VOL=$(newvol allexit) || exit 1
run_detached_standard aio-mock-allexit "$VOL" \
    -e LVI_SSH_SCRIPT=/stubs/ssh.sh \
    -e AIO_SSH_MODE=demo-shell -e AIO_SSH_DEMO_PASSWORD=test -e AIO_SSH_PORT=2222 \
    -e STACK_EXIT_AFTER=2 -e MWS_EXIT_AFTER=3 -e SSH_EXIT_AFTER=4
if wait_exited aio-mock-allexit 30; then
    RC=$(exit_code aio-mock-allexit)
    [ "$RC" != 0 ] && ok "all-exit: nonzero exit ($RC)" || bad "all-exit: exit 0"
    LOG=$(podman logs aio-mock-allexit 2>&1 || true)
    EV=$(events "$VOL")
    printf '%s\n' "$LOG" | grep -qE 'stack exited|MWS exited|SSH demo-shell exited' && ok "all-exit: reason logged" || bad "all-exit: no reason"
    printf '%s\n' "$EV" | grep -qE 'stack-term|mws-term' && ok "all-exit: group cleanup" || bad "all-exit: no cleanup"
else
    bad "all-exit: container did not exit (hang)"
    podman logs aio-mock-allexit 2>&1 | tail -40
fi

# ---------------------------------------------------------------- startup timeout
VOL=$(newvol startup-timeout) || exit 1
run_detached aio-mock-timeout "$VOL" -e STUB_NEVER_READY=1 -e LVI_STARTUP_TIMEOUT=2
T0=$(date +%s)
if wait_exited aio-mock-timeout 20; then
    T1=$(date +%s)
    RC=$(exit_code aio-mock-timeout)
    [ "$RC" != 0 ] && ok "startup-timeout: nonzero exit ($RC)" || bad "startup-timeout: exit 0"
    LOG=$(podman logs aio-mock-timeout 2>&1 || true)
    printf '%s\n' "$LOG" | grep -q 'stack readiness timeout after 2s' && ok "startup-timeout: bounded log" || bad "startup-timeout: no bounded log"
    ELAPSED=$((T1 - T0))
    [ "$ELAPSED" -lt 12 ] && ok "startup-timeout: host elapsed ${ELAPSED}s (not inflated)" || bad "startup-timeout: elapsed ${ELAPSED}s"
    printf '%s\n' "$LOG" | grep -q 'starting MWS' && bad "startup-timeout: MWS started" || ok "startup-timeout: no MWS start"
else
    bad "startup-timeout: container did not exit"
    podman logs aio-mock-timeout 2>&1 | tail -40
fi

# ---------------------------------------------------------------- explicit gpu fail-fast
VOL=$(newvol gpu-fail) || exit 1
set +e
OUT=$(podman run --rm \
    --cap-drop=ALL --security-opt no-new-privileges \
    --read-only --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" -v "$ROOT/stubs:/stubs:rw" \
    -e PATH="/stubs:$PATH" \
    -e LVI_STACK_SCRIPT=/stubs/stack.sh -e LVI_MWS_BIN=/stubs/mws.sh \
    -e LVI_DEMO_SETUP=/stubs/setup.sh -e LVI_PAIR_SCRIPT=/stubs/pair \
    -e LVI_ACCELERATION=gpu -e LVI_STARTUP_TIMEOUT=3 \
    "$IMG" 2>&1)
RC=$?
set -e
echo "$OUT" | grep -q 'explicit gpu requested but required GPU device nodes are missing' \
    && ok "gpu-fail-fast: explicit gpu fail-fast diagnostic" || bad "gpu-fail-fast: no diagnostic"
printf '%s' "$OUT" | grep -q 'stack pid/pgid' && bad "gpu-fail-fast: stack started" || ok "gpu-fail-fast: no stack start"
printf '%s' "$OUT" | grep -q 'MOCK demo-setup called' && bad "gpu-fail-fast: setup called" || ok "gpu-fail-fast: no setup/pair"
[ "$RC" = 2 ] && ok "gpu-fail-fast: exit 2" || bad "gpu-fail-fast: exit $RC"

# ---------------------------------------------------------------- mode mismatch
VOL=$(newvol mismatch) || exit 1
run_detached aio-mock-mismatch "$VOL" -e LVI_ACCELERATION=cpu -e STUB_READY_MODE=gpu -e STUB_READY_ENCODER=nvenc
if wait_exited aio-mock-mismatch 30; then
    RC=$(exit_code aio-mock-mismatch)
    [ "$RC" != 0 ] && ok "mode-mismatch: nonzero exit ($RC)" || bad "mode-mismatch: exit 0"
    LOG=$(podman logs aio-mock-mismatch 2>&1 || true)
    EV=$(events "$VOL")
    printf '%s\n' "$LOG" | grep -q 'mode/encoder mismatch' && ok "mode-mismatch: rejected" || bad "mode-mismatch: not rejected"
    printf '%s\n' "$LOG" | grep -q 'stack exited; terminating MWS\|starting MWS' && bad "mode-mismatch: continued to MWS" || ok "mode-mismatch: no MWS start"
    printf '%s\n' "$EV" | grep -q 'stack-term' && ok "mode-mismatch: stack cleaned up" || bad "mode-mismatch: stack not cleaned"
else
    bad "mode-mismatch: container did not exit"
    podman logs aio-mock-mismatch 2>&1 | tail -40
fi

echo
if [ "$FAIL" = 0 ]; then
    echo "AIO_MOCKS_PASS"
    exit 0
fi
echo "AIO_MOCKS_FAIL=$FAIL"
exit 1