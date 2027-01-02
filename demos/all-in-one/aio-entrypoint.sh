#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# aio-entrypoint — single PID1 for the All-in-One demo image.
#
# One container runs the existing unified desktop/Sunshine stack and the MWS
# web-server in the same network namespace.  /data is the single persistent
# mount; /tmp, XDG_RUNTIME_DIR and the runtime readiness state are ephemeral.
#
# Order of operations:
#   1. validate the /data layout and stale ephemeral markers (never wipe /data)
#   2. fresh vs existing: fresh generates the cert BEFORE the stack; existing
#      validates cert/key/pair and skips setup/pair (no reset/overwrite)
#   3. select cpu/gpu/auto using the same rules as runtime/entrypoint-unified.sh;
#      explicit gpu without devices fails fast, auto records the CPU reason
#   4. start the stack directly (real PID/PGID), wait for its ephemeral READY,
#      and reject a mode/encoder mismatch instead of silently continuing
#   5. start MWS from the original /moonlight-web working directory (the
#      server symlink points at /data/mws), wait for HTTP
#   6. fresh only: HTTPS demo admin + normal PIN pairing, then atomic pair/init
#      markers; existing only: preserve credentials/pair
#   7. supervise both children; TERM/INT and every failure path clean up the
#      process groups and exit with an exact status
#
# Environment overrides are primarily for tests/preflight; production defaults
# are the image paths below.

set -u

DATA_DIR="${LVI_DATA_DIR:-/data}"
HOME_DIR="${LVI_HOME_DIR:-/data/home}"
STATE_DIR="${LVI_STATE_DIR:-${DATA_DIR}/sunshine}"
MWS_DIR="${LVI_MWS_DIR:-${DATA_DIR}/mws}"
APPS_DIR="${LVI_APPS_DIR:-${DATA_DIR}/apps}"
STEAM_DIR="${LVI_STEAM_DIR:-${DATA_DIR}/steam}"
RUNTIME_DIR="${LVI_RUNTIME_DIR:-/tmp/aio-runtime}"
RUNTIME_STATE="${LVI_RUNTIME_STATE:-${RUNTIME_DIR}/state}"
TMP_STATE="${LVI_TMP_STATE:-/tmp/state}"
INIT_MARKER="${LVI_INIT_MARKER:-${STATE_DIR}/aio-init-complete}"
PAIR_MARKER="${LVI_PAIR_MARKER:-${STATE_DIR}/pair.ok}"
READY_FILE="${LVI_READY_FILE:-/tmp/aio-ready}"
FAIL_FILE="${LVI_FAIL_FILE:-/tmp/aio-failure}"
LOG="${LVI_ENTRYPOINT_LOG:-/tmp/aio-entrypoint.log}"
STACK_SCRIPT="${LVI_STACK_SCRIPT:-/usr/local/bin/stack-unified.sh}"
MWS_RUN="${LVI_MWS_RUN:-/usr/local/bin/aio-mws-run.sh}"
MWS_BIN="${LVI_MWS_BIN:-/moonlight-web/web-server}"
CERT_SCRIPT="${LVI_CERT_SCRIPT:-/usr/local/bin/demo-cert.sh}"
DEMO_SETUP="${LVI_DEMO_SETUP:-/usr/local/bin/demo-setup-https.sh}"
PAIR_SCRIPT="${LVI_PAIR_SCRIPT:-/usr/local/bin/quickstart-pair.py}"
STARTUP_TIMEOUT="${LVI_STARTUP_TIMEOUT:-120}"
MWS_TIMEOUT="${LVI_MWS_TIMEOUT:-30}"
CLEANUP_TIMEOUT="${LVI_CLEANUP_TIMEOUT:-10}"
PREFLIGHT_ONLY="${LVI_AIO_PREFLIGHT:-0}"
SSH_MODE="${AIO_SSH_MODE:-disabled}"
NO_STACK="${LVI_AIO_NO_STACK:-0}"
SSH_SCRIPT="${LVI_SSH_SCRIPT:-/usr/local/bin/aio-sshd-demo-shell.sh}"
SSH_PORT="${AIO_SSH_PORT:-2222}"
SSH_BIND="${AIO_SSH_BIND:-0.0.0.0}"  # container-local default; host publish stays loopback
SSH_DATA_DIR="${AIO_SSH_DATA_DIR:-/data/etc/ssh}"
SSH_DEMO_PASSWORD="${AIO_SSH_DEMO_PASSWORD:-}"
SSH_AUTHORIZED_KEY="${AIO_SSH_AUTHORIZED_KEY:-}"
SSH_PGID=""
DEMO_USER="${DEMO_USER:-demo}"
DEMO_PASSWORD="${DEMO_PASSWORD:-demo}"

export HOME="${LVI_HOME:-/home/vinput}"
export XDG_RUNTIME_DIR="$RUNTIME_DIR"
export XDG_STATE_HOME="$STATE_DIR"
export LVI_RUNTIME_STATE="$RUNTIME_STATE"
export MWS_BIN
export GAMEPAD="${GAMEPAD:-switch}"
export PORT="${PORT:-47989}"
export LVI_CSRF_PUBLISH_HOSTS="${LVI_CSRF_PUBLISH_HOSTS:-127.0.0.1}"
export LVI_CSRF_WEB_PORT="${LVI_CSRF_WEB_PORT:-47990}"

# --- mode selection (same rules as runtime/entrypoint-unified.sh) --------------
MODE_REQ="${LVI_ACCELERATION:-auto}"
ENCODER_REQ="${LVI_ENCODER:-${SUNSHINE_ENCODER:-auto}}"
FINAL=auto
ATTEMPT=cpu
ENCODER=libx264

log() {
    msg="[aio] $*"
    printf '%s\n' "$msg" >&2
    printf '%s\n' "$msg" >>"$LOG" 2>/dev/null || true
}

die() {
    log "ERROR: $*"
    exit "${2:-1}"
}

log_ssh_launcher_tail() {
    [ -s "$LOG" ] || return 0
    _ssh_lines=$(grep -a '^aio-sshd-demo-shell:' "$LOG" 2>/dev/null | tail -n 20 || true)
    [ -n "$_ssh_lines" ] || return 0
    log "--- SSH launcher log ---"
    printf '%s\n' "$_ssh_lines" >&2
    log "--- end SSH launcher log ---"
}

have_gpu_devices() {
    for d in /dev/nvidia0 /dev/nvidiactl /dev/nvidia-uvm /dev/dri/card0 /dev/dri/renderD128; do
        [ -e "$d" ] || return 1
    done
    return 0
}

select_mode() {
    case "$MODE_REQ" in
        auto|cpu|gpu) ;;
        *) die "invalid LVI_ACCELERATION=$MODE_REQ (expected auto|cpu|gpu)" 64 ;;
    esac
    case "$ENCODER_REQ" in
        auto|nvenc|libx264) ;;
        *) die "invalid LVI_ENCODER=$ENCODER_REQ (expected auto|nvenc|libx264)" 64 ;;
    esac

    if [ "$MODE_REQ" = cpu ]; then
        FINAL=cpu
        ATTEMPT=cpu
        ENCODER=libx264
        if [ "$ENCODER_REQ" = nvenc ]; then
            log "WARN: cpu mode forces libx264 (ignoring LVI_ENCODER=nvenc)"
        fi
    elif [ "$MODE_REQ" = gpu ]; then
        FINAL=gpu
        ATTEMPT=gpu
        if [ "$ENCODER_REQ" = auto ]; then ENCODER=nvenc; else ENCODER="$ENCODER_REQ"; fi
        if ! have_gpu_devices; then
            die "explicit gpu requested but required GPU device nodes are missing; no CPU fallback (refusing to silently claim GPU)" 2
        fi
        log "explicit gpu: attempt=$ATTEMPT encoder=$ENCODER final=$FINAL (fail-fast; no CPU fallback)"
    else
        FINAL=auto
        if have_gpu_devices; then
            ATTEMPT=gpu
            ENCODER=nvenc
            log "auto: GPU devices present; attempting GPU/NVENC (stack falls back to CPU only on GPU-related failure)"
        else
            ATTEMPT=cpu
            ENCODER=libx264
            log "auto: no GPU device nodes; selecting CPU/Pixman/libx264 (CPU fallback recorded; not a GPU claim)"
        fi
        if [ "$ENCODER_REQ" != auto ]; then
            log "NOTE: auto uses the mode pair (GPU/NVENC or CPU/libx264); for mixed GPU+libx264 use explicit gpu + LVI_ENCODER=libx264"
        fi
    fi

    if [ "$ATTEMPT" = cpu ]; then
        export WLR_RENDERER=pixman
    else
        unset WLR_RENDERER
    fi
    export LVI_MODE="$ATTEMPT"
    export LVI_ENCODER="$ENCODER"
    export LVI_FINAL_MODE="$FINAL"
    log "mode request=$MODE_REQ encoder request=$ENCODER_REQ => attempt=$ATTEMPT encoder=$ENCODER final=$FINAL"
}

# --- data layout / certificate / state helpers --------------------------------
check_data() {
    for d in "$DATA_DIR" "$HOME_DIR" "$STATE_DIR" "$MWS_DIR" "$APPS_DIR" "$STEAM_DIR"; do
        [ -d "$d" ] || die "missing data directory: $d" 2
        [ -w "$d" ] || die "data directory not writable: $d (check bind-mount ownership; this tool does not recursively chown)" 2
    done
    [ -L /home/vinput ] || die "/home/vinput is not a symlink (image layout mismatch)" 2
    [ "$(readlink /home/vinput)" = "$HOME_DIR" ] || die "/home/vinput -> $(readlink /home/vinput), expected $HOME_DIR" 2
    [ -L /moonlight-web/server ] || die "/moonlight-web/server is not a symlink (image layout mismatch)" 2
    [ "$(readlink /moonlight-web/server)" = "$MWS_DIR" ] || die "/moonlight-web/server -> $(readlink /moonlight-web/server), expected $MWS_DIR" 2
    [ -d /moonlight-web/static ] || die "/moonlight-web/static is missing" 2
    if [ -L "$TMP_STATE" ]; then
        [ "$(readlink "$TMP_STATE")" = "$STATE_DIR" ] || die "$TMP_STATE -> $(readlink "$TMP_STATE"), expected $STATE_DIR" 2
    fi
    log "data layout OK: home=$HOME_DIR state=$STATE_DIR mws=$MWS_DIR apps=$APPS_DIR steam=$STEAM_DIR runtime_state=$RUNTIME_STATE"
}

cert_pub() {
    openssl x509 -in "$1" -pubkey -noout 2>/dev/null \
        | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}'
}

key_pub() {
    openssl pkey -in "$1" -pubout -outform DER -passin pass: 2>/dev/null \
        | sha256sum | awk '{print $1}'
}

validate_cert() {
    _cert=$1
    _key=$2
    [ -s "$_cert" ] && [ -s "$_key" ] || return 1
    openssl x509 -in "$_cert" -noout >/dev/null 2>&1 || return 1
    openssl x509 -in "$_cert" -noout -ext basicConstraints 2>/dev/null \
        | grep -q 'CA:FALSE' || return 1
    openssl x509 -in "$_cert" -noout -ext extendedKeyUsage 2>/dev/null \
        | grep -Eq 'serverAuth|TLS Web Server Authentication' || return 1
    openssl x509 -in "$_cert" -noout -ext subjectAltName 2>/dev/null \
        | grep -q 'DNS:localhost' || return 1
    openssl x509 -in "$_cert" -noout -ext subjectAltName 2>/dev/null \
        | grep -q 'IP Address:127.0.0.1' || return 1
    _cp=$(cert_pub "$_cert") || return 1
    _kp=$(key_pub "$_key") || return 1
    [ -n "$_cp" ] && [ -n "$_kp" ] && [ "$_cp" = "$_kp" ] || return 1
    openssl verify -CAfile "$_cert" -partial_chain "$_cert" >/dev/null 2>&1 || return 1
    return 0
}

remove_legacy_runtime_markers() {
    _removed=0
    for f in ready failure fallback preflight.txt; do
        if [ -e "$STATE_DIR/$f" ]; then
            rm -f "$STATE_DIR/$f" && _removed=1
        fi
    done
    [ "$_removed" = 1 ] && log "removed stale ephemeral runtime markers from $STATE_DIR (credentials/pair untouched)"
}

clear_ephemeral_runtime() {
    mkdir -p "$RUNTIME_DIR" "$RUNTIME_STATE" 2>/dev/null || true
    chmod 1777 /tmp/.X11-unix 2>/dev/null || true
    rm -f "$RUNTIME_DIR"/wayland-* "$RUNTIME_DIR"/*.lock "$RUNTIME_DIR"/control.sock \
          "$RUNTIME_DIR"/pipewire-0* "$RUNTIME_DIR"/pulse "$RUNTIME_DIR"/*.pgid \
          "$RUNTIME_STATE"/ready "$RUNTIME_STATE"/failure "$RUNTIME_STATE"/fallback \
          "$RUNTIME_STATE"/preflight.txt 2>/dev/null || true
    rm -rf "$RUNTIME_DIR"/dbus-1 2>/dev/null || true
    rm -f /tmp/.X11-unix/X0 /tmp/.X11-unix/X0-lock 2>/dev/null || true
    rm -f "$READY_FILE" "$FAIL_FILE"
    if [ -e "$TMP_STATE" ] || [ -L "$TMP_STATE" ]; then
        [ -L "$TMP_STATE" ] && [ "$(readlink "$TMP_STATE")" = "$STATE_DIR" ] || rm -f "$TMP_STATE"
    fi
    ln -sfn "$STATE_DIR" "$TMP_STATE" 2>/dev/null || true
}

# --- process startup / supervision -------------------------------------------
LAST_LAUNCH=""
LAST_PGID=""

# start_session <pgidfile> <command...>
# Starts a new session leader directly; the child writes its real PID (== PGID)
# before exec.  Returns 0 and sets LAST_LAUNCH/LAST_PGID.
start_session() {
    _pgidfile=$1
    shift
    rm -f "$_pgidfile"
    setsid /bin/sh -c 'echo $$ > "$1"; shift; exec "$@"' sh "$_pgidfile" "$@" \
        >>"$LOG" 2>&1 &
    _launch=$!
    _i=0
    while [ "$_i" -lt 400 ]; do
        [ -s "$_pgidfile" ] && break
        sleep 0.05
        _i=$((_i + 1))
    done
    if [ ! -s "$_pgidfile" ]; then
        LAST_LAUNCH=$_launch
        return 1
    fi
    LAST_LAUNCH=$_launch
    LAST_PGID=$(cat "$_pgidfile")
    if [ "$LAST_LAUNCH" != "$LAST_PGID" ]; then
        log "WARN launcher pid=$LAST_LAUNCH session pgid=$LAST_PGID (using PGID for cleanup)"
    fi
    return 0
}

wait_http() {
    _url=$1
    _timeout=$2
    _start=$(date +%s)
    _deadline=$((_start + _timeout))
    _attempt=0
    while [ "$(date +%s)" -lt "$_deadline" ]; do
        _attempt=$((_attempt + 1))
        if curl -fsS --max-time 2 "$_url" >/dev/null 2>&1; then
            log "MWS HTTP ready after $(( $(date +%s) - _start ))s (attempt=$_attempt)"
            return 0
        fi
        sleep 0.2
    done
    log "MWS HTTP not ready on $_url after ${_timeout}s"
    return 1
}

wait_ready_or_fail() {
    _timeout=$1
    _start=$(date +%s)
    _deadline=$((_start + _timeout))
    while [ "$(date +%s)" -lt "$_deadline" ]; do
        if [ -s "$RUNTIME_STATE/ready" ]; then
            log "stack READY marker after $(( $(date +%s) - _start ))s"
            return 0
        fi
        if [ -s "$RUNTIME_STATE/failure" ]; then
            log "stack failure marker after $(( $(date +%s) - _start ))s:"
            sed 's/^/  /' "$RUNTIME_STATE/failure" >&2 || true
            return 2
        fi
        if [ -n "${STACK_PGID:-}" ] && ! kill -0 "$STACK_PGID" 2>/dev/null; then
            log "stack exited before READY after $(( $(date +%s) - _start ))s"
            return 3
        fi
        sleep 0.2
    done
    log "stack readiness timeout after ${_timeout}s (elapsed $(( $(date +%s) - _start ))s)"
    return 4
}

start_ssh_demo() {
    [ "$SSH_MODE" = "demo-shell" ] || return 0
    if ! sudo -n true 2>/dev/null; then
        log "SSH demo-shell not started: sudo unavailable (strict/NNP/cap-drop profile)"
        return 0
    fi
    if ! sudo -n test -w /run 2>/dev/null || ! sudo -n test -w /data 2>/dev/null; then
        log "SSH demo-shell not started: /run or /data is read-only (read-only profile)"
        return 0
    fi
    if ! start_session "$RUNTIME_DIR/ssh.pgid" sudo -n env \
        AIO_SSH_MODE=demo-shell \
        AIO_SSH_PORT="$SSH_PORT" \
        AIO_SSH_BIND="$SSH_BIND" \
        AIO_SSH_DATA_DIR="$SSH_DATA_DIR" \
        AIO_SSH_DEMO_PASSWORD="$SSH_DEMO_PASSWORD" \
        AIO_SSH_AUTHORIZED_KEY="$SSH_AUTHORIZED_KEY" \
        "$SSH_SCRIPT"; then
        log "failed to launch SSH demo-shell"
        log_ssh_launcher_tail
        return 1
    fi
    SSH_PGID=$LAST_PGID
    SSH_LAUNCH=$LAST_LAUNCH
    log "SSH demo-shell pid/pgid=$SSH_PGID"
    return 0
}

STACK_PGID=""
MWS_PGID=""
SSH_PGID=""
STACK_LAUNCH=""
MWS_LAUNCH=""
SSH_LAUNCH=""
CLEANED_UP=0

cleanup_children() {
    [ "$CLEANED_UP" = 1 ] && return 0
    CLEANED_UP=1
    for pgid in "${MWS_PGID:-}" "${STACK_PGID:-}" "${SSH_PGID:-}"; do
        [ -n "$pgid" ] || continue
        kill -TERM -"$pgid" 2>/dev/null || true
    done
    _i=0
    while [ "$_i" -lt $((CLEANUP_TIMEOUT * 10)) ]; do
        _alive=0
        for pgid in "${MWS_PGID:-}" "${STACK_PGID:-}" "${SSH_PGID:-}"; do
            [ -n "$pgid" ] || continue
            kill -0 "$pgid" 2>/dev/null && _alive=1
        done
        [ "$_alive" = 0 ] && break
        sleep 0.1
        _i=$((_i + 1))
    done
    for pgid in "${MWS_PGID:-}" "${STACK_PGID:-}" "${SSH_PGID:-}"; do
        [ -n "$pgid" ] || continue
        kill -KILL -"$pgid" 2>/dev/null || true
    done
    # Reap the direct launcher children (normally equal to the session PGIDs).
    wait "$STACK_LAUNCH" "$MWS_LAUNCH" "${SSH_LAUNCH:-}" 2>/dev/null || true
    rm -f "$READY_FILE" "$FAIL_FILE" \
          "$RUNTIME_STATE/ready" "$RUNTIME_STATE/failure" \
          "$RUNTIME_STATE/fallback" "$RUNTIME_STATE/preflight.txt" 2>/dev/null || true
}

on_exit() {
    _rc=$?
    cleanup_children
    exit "$_rc"
}
trap on_exit EXIT

on_term() {
    log "received SIGTERM/SIGINT; shutting down both children"
    cleanup_children
    exit 0
}
trap on_term TERM INT

# --- preflight: data layout only, no services ---------------------------------
if [ "$PREFLIGHT_ONLY" = 1 ]; then
    check_data
    log "preflight OK"
    exit 0
fi

# --- layout and fresh/existing detection --------------------------------------
clear_ephemeral_runtime
check_data
remove_legacy_runtime_markers

if [ "$NO_STACK" = 1 ]; then
    log "NO_STACK: skipping stack/MWS/demo setup"
    if [ "$SSH_MODE" = "demo-shell" ]; then
        if ! start_ssh_demo; then
            log_ssh_launcher_tail
            cleanup_children
            exit 7
        fi
        if [ -n "${SSH_PGID:-}" ]; then
            log "NO_STACK SSH demo-shell ready; supervising sshd (pid/pgid=$SSH_PGID)"
            while kill -0 "$SSH_PGID" 2>/dev/null; do sleep 2; done
            log "NO_STACK sshd exited"
        fi
        log_ssh_launcher_tail
        cleanup_children
        exit 7
    fi
    log "NO_STACK: no SSH demo-shell requested; exiting"
    cleanup_children
    exit 0
fi

# The pinned MWS image stores its users/hosts/pair/auth state in
# /moonlight-web/server/data.json (observed on a fresh isolated MWS login).
# A pair.ok marker alone is not proof that the MWS durable state exists.
# Structural MWS durable-state check (pinned v3.1.0 schema): requires a user
# password hash/client_unique_id and a fully paired host (client key matches
# client certificate, server certificate parses).  Marker-only/empty/malformed/
# unpaired/no-credential states fail closed; valid modified states are preserved.
mws_state_valid() {
    python3 /usr/local/bin/aio-mws-state-check.py --data "$MWS_DIR/data.json" >/dev/null 2>&1
}
mws_durable_present() {
    python3 /usr/local/bin/aio-mws-state-check.py --data "$MWS_DIR/data.json" \
        --pair-marker "$PAIR_MARKER" --require-pair >/dev/null 2>&1
}
mws_state_reason() {
    # $1 = 0 (no pair marker required) or 1 (require pair marker)
    if [ "${1:-0}" = 1 ]; then
        python3 /usr/local/bin/aio-mws-state-check.py --data "$MWS_DIR/data.json" \
            --pair-marker "$PAIR_MARKER" --require-pair 2>&1 >/dev/null
    else
        python3 /usr/local/bin/aio-mws-state-check.py --data "$MWS_DIR/data.json" 2>&1 >/dev/null
    fi
}

if [ -f "$INIT_MARKER" ] || { [ -f "$PAIR_MARKER" ] && [ -s "$PAIR_MARKER" ]; }; then
    FRESH=0
    if ! validate_cert "$STATE_DIR/cert" "$STATE_DIR/pkey"; then
        die "existing /data has a missing/invalid certificate or key in $STATE_DIR; refusing to regenerate/overwrite" 2
    fi
    if [ ! -f "$PAIR_MARKER" ] || [ ! -s "$PAIR_MARKER" ]; then
        die "existing /data has a certificate/key but no pair marker ($PAIR_MARKER); refusing to reset or wipe. Inspect/migrate the volume before starting." 2
    fi
    if ! _err=$(mws_state_reason 1); then
        die "existing /data has cert/key/pair marker but MWS durable state ($MWS_DIR/data.json) is invalid/incomplete ($_err); refusing to backfill/READY/reset/overwrite. Inspect/migrate the volume before starting." 2
    fi
    log "existing /data detected: certificate/pair/MWS durable state preserved; skipping fresh setup/pair"
    if [ ! -f "$INIT_MARKER" ]; then
        _init_tmp="$INIT_MARKER.tmp"
        if ! {
            printf 'fresh_setup=0\n'
            printf 'mode=%s\n' "${LVI_MODE:-unknown}"
            printf 'encoder=%s\n' "${LVI_ENCODER:-unknown}"
            printf 'backfilled=%s\n' "$(date -u +%FT%TZ)"
        } >"$_init_tmp"; then
            rm -f "$_init_tmp"
            die "failed to write init marker ($INIT_MARKER); refusing READY/reset/overwrite" 6
        fi
        if ! mv "$_init_tmp" "$INIT_MARKER"; then
            rm -f "$_init_tmp"
            die "failed to install init marker ($INIT_MARKER); refusing READY/reset/overwrite" 6
        fi
        if [ ! -f "$INIT_MARKER" ] || [ ! -s "$INIT_MARKER" ]; then
            die "init marker is missing/empty after write ($INIT_MARKER); refusing READY" 6
        fi
        log "backfilled init marker for pre-existing valid state (no credentials changed)"
    fi
else
    _entries=0
    for d in "$STATE_DIR" "$MWS_DIR"; do
        if [ -n "$(ls -A "$d" 2>/dev/null | grep -vE '^(ready|failure|fallback|preflight\.txt)$')" ]; then
            _entries=1
        fi
    done
    if [ "$_entries" = 1 ]; then
        if { [ -f "$PAIR_MARKER" ] && [ -s "$PAIR_MARKER" ]; } && ! mws_durable_present; then
            _err=$(mws_state_reason 1 || true)
            die "partial /data: pair marker present but MWS durable state ($MWS_DIR/data.json) is invalid/incomplete ($_err); refusing to backfill/READY/reset/overwrite. Inspect/migrate the volume before starting." 2
        fi
        die "partial /data: state/MWS entries exist without a valid pair marker/MWS durable state; refusing to regenerate/overwrite or wipe. Inspect/migrate the volume before starting." 2
    fi
    FRESH=1
    log "fresh /data: no persistent state/MWS entries; demo/demo setup will run once"
fi

# --- fresh: generate the certificate BEFORE starting the stack ----------------
if [ "$FRESH" = 1 ]; then
    log "generating demo certificate in $STATE_DIR before stack start"
    "$CERT_SCRIPT" "$STATE_DIR" || die "certificate generation failed" 6
    if ! validate_cert "$STATE_DIR/cert" "$STATE_DIR/pkey"; then
        die "generated certificate failed CA:FALSE/serverAuth/SAN/key-match/verify validation" 6
    fi
    log "demo certificate ready (not printing key material)"
fi

# --- mode selection and stack start -------------------------------------------
select_mode
export LVI_FRESH="$FRESH"
log "starting unified stack (attempt=$LVI_MODE encoder=$LVI_ENCODER final=$LVI_FINAL_MODE)"
if ! start_session "$RUNTIME_DIR/stack.pgid" /bin/sh "$STACK_SCRIPT"; then
    die "could not start stack process" 3
fi
STACK_LAUNCH=$LAST_LAUNCH
STACK_PGID=$LAST_PGID
log "stack pid/pgid=$STACK_PGID launcher=$STACK_LAUNCH"

wait_ready_or_fail "$STARTUP_TIMEOUT"
_rc=$?
if [ "$_rc" -ne 0 ]; then
    cleanup_children
    exit "$_rc"
fi

READY_MODE=$(sed -n 's/^mode=//p' "$RUNTIME_STATE/ready" 2>/dev/null | head -1)
READY_ENCODER=$(sed -n 's/^encoder=//p' "$RUNTIME_STATE/ready" 2>/dev/null | head -1)
READY_SOCK=$(sed -n 's/^socket=//p' "$RUNTIME_STATE/ready" 2>/dev/null | head -1)
FALLBACK=no
[ -s "$RUNTIME_STATE/fallback" ] && FALLBACK=yes

case "$FINAL" in
    cpu)
        EXP_MODE=cpu
        EXP_ENCODER=libx264
        ;;
    gpu)
        EXP_MODE=gpu
        EXP_ENCODER="$ENCODER"
        ;;
    auto)
        if [ "$READY_MODE" = cpu ]; then
            EXP_MODE=cpu
            EXP_ENCODER=libx264
            if [ -s "$RUNTIME_STATE/fallback" ]; then
                log "auto: stack fell back to CPU/libx264 (recorded: $(cat "$RUNTIME_STATE/fallback" 2>/dev/null || true))"
            else
                log "auto: no GPU devices; selected CPU/libx264 (CPU fallback, not a GPU claim)"
            fi
        elif [ "$READY_MODE" = gpu ]; then
            EXP_MODE=gpu
            if [ "$ENCODER" = nvenc ]; then EXP_ENCODER=nvenc; else EXP_ENCODER="$ENCODER"; fi
        else
            EXP_MODE=unknown
            EXP_ENCODER=unknown
        fi
        ;;
esac
if [ "$READY_MODE" != "$EXP_MODE" ] || [ "$READY_ENCODER" != "$EXP_ENCODER" ]; then
    log "ERROR mode/encoder mismatch: requested final=$FINAL attempt=$LVI_MODE encoder=$LVI_ENCODER, ready mode=${READY_MODE:-unknown} encoder=${READY_ENCODER:-unknown} (expected $EXP_MODE/$EXP_ENCODER); refusing to continue"
    cleanup_children
    exit 3
fi
log "stack READY mode=$READY_MODE encoder=$READY_ENCODER final=$FINAL fallback=$FALLBACK socket=${READY_SOCK:-unknown}"

# --- start MWS in the original /moonlight-web working directory ---------------
log "starting MWS web-server from /moonlight-web (internal 8080)"
if ! start_session "$RUNTIME_DIR/mws.pgid" /bin/sh "$MWS_RUN"; then
    die "could not start MWS" 3
fi
MWS_LAUNCH=$LAST_LAUNCH
MWS_PGID=$LAST_PGID
log "MWS pid/pgid=$MWS_PGID launcher=$MWS_LAUNCH cwd=/moonlight-web"
if ! wait_http http://127.0.0.1:8080/ "$MWS_TIMEOUT"; then
    if [ -n "$MWS_PGID" ] && ! kill -0 "$MWS_PGID" 2>/dev/null; then
        log "MWS exited before HTTP ready"
    else
        log "MWS did not become ready on http://127.0.0.1:8080/"
    fi
    cleanup_children
    exit 5
fi
log "MWS HTTP ready"

# --- fresh demo setup/pair (once) or existing preserve ------------------------
if [ "$FRESH" = 1 ]; then
    log "setting up demo admin (demo/demo) via the existing HTTPS helper"
    SUNSHINE_URL="https://localhost:47990" SUNSHINE_CERT="$STATE_DIR/cert" \
        "$DEMO_SETUP" || die "demo admin setup failed; inspect $STATE_DIR and the Sunshine log" 6
    log "running normal PIN pairing (demo/demo)"
    "$PAIR_SCRIPT" \
        --mws "http://127.0.0.1:8080" \
        --sun "https://localhost:47990" \
        --sun-ca "$STATE_DIR/cert" \
        --user "$DEMO_USER" --password "$DEMO_PASSWORD" \
        --timeout 60 || die "PIN pairing failed; inspect the MWS/Sunshine logs" 6
    if ! _err=$(mws_state_reason 0); then
        die "MWS durable state ($MWS_DIR/data.json) is missing/invalid/incomplete after successful pair ($_err); refusing READY/reset/overwrite" 6
    fi
    _pair_tmp="$PAIR_MARKER.tmp"
    if ! {
        printf 'fresh_setup=1\n'
        printf 'user=%s\n' "$DEMO_USER"
        printf 'paired_at=%s\n' "$(date -u +%FT%TZ)"
        printf 'state=%s\n' "$STATE_DIR"
        printf 'mws=%s\n' "$MWS_DIR"
    } >"$_pair_tmp"; then
        rm -f "$_pair_tmp"
        die "failed to write pair marker ($PAIR_MARKER); refusing READY" 6
    fi
    if ! mv "$_pair_tmp" "$PAIR_MARKER"; then
        rm -f "$_pair_tmp"
        die "failed to install pair marker ($PAIR_MARKER); refusing READY" 6
    fi
    if [ ! -f "$PAIR_MARKER" ] || [ ! -s "$PAIR_MARKER" ]; then
        die "pair marker is missing/empty after write ($PAIR_MARKER); refusing READY" 6
    fi
    if ! _err=$(mws_state_reason 1); then
        die "pair/MWS durable state consistency failed after pair marker ($_err); refusing READY/reset/overwrite" 6
    fi
    _init_tmp="$INIT_MARKER.tmp"
    if ! {
        printf 'fresh_setup=1\n'
        printf 'mode=%s\n' "$READY_MODE"
        printf 'encoder=%s\n' "$READY_ENCODER"
        printf 'user=%s\n' "$DEMO_USER"
        printf 'initialized_at=%s\n' "$(date -u +%FT%TZ)"
        printf 'state=%s\n' "$STATE_DIR"
        printf 'mws=%s\n' "$MWS_DIR"
    } >"$_init_tmp"; then
        rm -f "$_init_tmp"
        die "failed to write init marker ($INIT_MARKER); refusing READY" 6
    fi
    if ! mv "$_init_tmp" "$INIT_MARKER"; then
        rm -f "$_init_tmp"
        die "failed to install init marker ($INIT_MARKER); refusing READY" 6
    fi
    if [ ! -f "$INIT_MARKER" ] || [ ! -s "$INIT_MARKER" ]; then
        die "init marker is missing/empty after write ($INIT_MARKER); refusing READY" 6
    fi
    log "demo/demo setup/pair complete; pair/init markers written"
else
    log "existing credentials/pair preserved; skipping demo setup/pair"
fi

if [ "$SSH_MODE" = "demo-shell" ]; then
    if ! start_ssh_demo; then
        log "SSH demo-shell failed to start; shutting down"
        log_ssh_launcher_tail
        cleanup_children
        exit 7
    fi
fi

# Ephemeral ready marker; persistent state remains under /data.
{
    printf 'mode=%s\n' "$READY_MODE"
    printf 'encoder=%s\n' "$READY_ENCODER"
    printf 'fresh_setup=%s\n' "$FRESH"
    printf 'state=%s\n' "$STATE_DIR"
    printf 'mws=%s\n' "$MWS_DIR"
    printf 'runtime_state=%s\n' "$RUNTIME_STATE"
} >"$READY_FILE"
log "LVI_READY fresh_setup=$FRESH state=$STATE_DIR mws=$MWS_DIR"

# --- supervise all enabled children; no silent restart, no double start ------
log "supervision active (stack=$STACK_PGID mws=$MWS_PGID ssh=${SSH_PGID:-disabled})"
while true; do
    _alive=1
    for _pgid in "$STACK_PGID" "$MWS_PGID" ${SSH_PGID:+"$SSH_PGID"}; do
        if ! kill -0 "$_pgid" 2>/dev/null; then _alive=0; break; fi
    done
    [ "$_alive" = 1 ] || break
    sleep 1
done

# Identify the actually-dead required child(ren) before cleanup; capture a wait
# status when the launcher PID is the direct child (== PGID).
_supervision_status() {
    _name=$1; _launch=$2; _pgid=$3
    if [ "$_launch" = "$_pgid" ]; then
        if wait "$_launch" 2>/dev/null; then _rc=0; else _rc=$?; fi
        log "supervision: $_name pgid=$_pgid launcher=$_launch wait_rc=$_rc"
    else
        log "supervision: $_name pgid=$_pgid launcher=$_launch wait_status_unavailable"
    fi
}
if [ -n "${SSH_PGID:-}" ] && ! kill -0 "$SSH_PGID" 2>/dev/null; then
    _supervision_status ssh "$SSH_LAUNCH" "$SSH_PGID"
    log "SSH demo-shell exited; terminating stack/MWS"
    cleanup_children
    exit 7
fi
if ! kill -0 "$STACK_PGID" 2>/dev/null; then
    _supervision_status stack "$STACK_LAUNCH" "$STACK_PGID"
    log "stack exited; terminating MWS"
elif ! kill -0 "$MWS_PGID" 2>/dev/null; then
    _supervision_status mws "$MWS_LAUNCH" "$MWS_PGID"
    log "MWS exited; terminating stack"
else
    log "supervision: unknown child exit; terminating all"
fi
cleanup_children
exit 1