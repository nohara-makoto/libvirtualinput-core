#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# OPTIONAL explicit demo-shell SSH launcher (AIO_SSH_MODE=demo-shell).
#
# This is a separate, opt-in mode from the existing public-key-only SFTP
# launcher (aio-sshd-sandbox.sh).  The standard quickstart publishes only
# 8080 (MWS web UI); this launcher is started only when the operator explicitly
# selects AIO_SSH_MODE=demo-shell and optionally publishes host loopback
# 127.0.0.1:2222->2222.  It logs in as the standard demo user vinput (UID
# 1000, internal rootless sudo) with a shell/TTY, keeps SFTP available, and
# never allows root remote login.  The old SFTP-only public-key mode and its
# settings are unchanged.
#
# Demo password security:
#   - A password is set on vinput ONLY when AIO_SSH_DEMO_PASSWORD is explicitly
#     provided; it is set at runtime with chpasswd and never baked into the
#     image, a host credential, or a fixed private key.  The value is not
#     logged.  If the variable is unset, password auth is off.
#   - No real secret/host credential/private key/password hash is baked into
#     any layer.  The per-instance ed25519 host key is generated under
#     /data/etc/ssh on first start and preserved across restarts; removing it
#     regenerates it (clients see a host-key change).
#   - Authorized public keys for vinput can be supplied via
#     AIO_SSH_AUTHORIZED_KEY and are append/deduped without overwriting or
#     recursive chown; password auth remains opt-in.
#
# Runtime/config:
#   - standalone /run/aio-sshd/sshd_config, validated by sshd -t;
#   - PermitRootLogin no, PermitEmptyPasswords no,
#     KbdInteractiveAuthentication no, no agent/TCP/X11 forwarding/tunnels,
#     AllowUsers vinput, UsePAM no, SFTP internal-sftp, shell/TTY enabled;
#   - the container bind defaults to 0.0.0.0 inside the container (so the
#     documented loopback host publish reaches it); AIO_SSH_BIND=127.0.0.1
#     selects container-local-only.  The documented host publish example is
#     always 127.0.0.1:2222:2222.  Never open a host port automatically;
#     external/public/production use is forbidden.
#
# Run as root (the entrypoint invokes it through the standard profile's
# rootless internal sudo).  Non-root refuses with the sudo procedure.
set -eu

PORT="${AIO_SSH_PORT:-2222}"
DATADIR="${AIO_SSH_DATA_DIR:-/data/etc/ssh}"
KEYFILE="${AIO_SSH_HOST_KEY:-$DATADIR/ssh_host_ed25519_key}"
RUNDIR="${AIO_SSH_RUNDIR:-/run/aio-sshd}"
SSHPDIR="${AIO_SSH_SSHD_RUNDIR:-/run/sshd}"
INPUT_KEY="${AIO_SSH_AUTHORIZED_KEY:-}"
SSH_USER="${AIO_SSH_USER:-vinput}"
BIND="${AIO_SSH_BIND:-0.0.0.0}"  # container-local default; host publish stays loopback
SSHD="${AIO_SSH_SSHD:-/usr/sbin/sshd}"
DEMO_PASSWORD="${AIO_SSH_DEMO_PASSWORD:-}"

die() { printf 'aio-sshd-demo-shell: %s\n' "$*" >&2; exit "${2:-1}"; }
note() { printf 'aio-sshd-demo-shell: %s\n' "$*" >&2; }

[ "$(id -u)" -eq 0 ] || die "must run as root inside the container. As vinput run:
  sudo -n AIO_SSH_MODE=demo-shell AIO_SSH_DEMO_PASSWORD=demo $0" 2

[ -x "$SSHD" ] ||
  die "openssh-server/sshd is not installed/executable at $SSHD. As vinput run:
  sudo -n AIO_SSH_MODE=demo-shell AIO_SSH_DEMO_PASSWORD=demo $0
The demo-shell image builds it in; if using an older image, install openssh-server with the documented explicit opt-in procedure first." 1
command -v ssh-keygen >/dev/null 2>&1 ||
  die "ssh-keygen not found; install openssh-client/openssh-server" 1
command -v chpasswd >/dev/null 2>&1 ||
  die "chpasswd not found; install passwd" 1

id "$SSH_USER" >/dev/null 2>&1 || die "SSH user $SSH_USER not found" 1
SSH_UID="$(id -u "$SSH_USER")"
SSH_GID="$(id -g "$SSH_USER")"

case "$PORT" in
    ''|*[!0-9]*) die "invalid AIO_SSH_PORT=$PORT" 1 ;;
esac
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "invalid AIO_SSH_PORT=$PORT" 1
case "$BIND" in
    127.0.0.1|0.0.0.0) ;;
    *) die "AIO_SSH_BIND must be 127.0.0.1 or 0.0.0.0 (got $BIND)" 1 ;;
esac

# Set the disposable demo password only on explicit selection.  The value goes
# through a pipe to chpasswd and is never echoed or written to the image.
if [ -n "$DEMO_PASSWORD" ]; then
    printf 'vinput:%s\n' "$DEMO_PASSWORD" | chpasswd ||
        die "failed to set the demo password for vinput (check the shadow entry)" 1
    PW_AUTH=yes
    note "demo password set for vinput from AIO_SSH_DEMO_PASSWORD (value not logged)"
else
    PW_AUTH=no
    note "AIO_SSH_DEMO_PASSWORD not set; password auth disabled"
fi

# Credentials are validated before any per-instance host key is created.
HAVE_AUTH=0
if [ -n "$INPUT_KEY" ]; then
    HAVE_AUTH=1
elif [ -s "$DATADIR/authorized_keys" ]; then
    HAVE_AUTH=1
fi
if [ "$PW_AUTH" = no ] && [ "$HAVE_AUTH" = 0 ]; then
    die "no credentials: set AIO_SSH_DEMO_PASSWORD (demo-only) or provide AIO_SSH_AUTHORIZED_KEY" 1
fi

# Per-instance data/host key.  The image contains no SSH host key or user
# credential; /data/etc/ssh is created/preserved at runtime.
if [ -d "$DATADIR" ]; then
    chown root:root "$DATADIR" || die "cannot chown $DATADIR" 1
    chmod 0700 "$DATADIR" || die "cannot chmod $DATADIR" 1
else
    install -d -o root -g root -m 0700 "$DATADIR" ||
        die "cannot create $DATADIR" 1
fi
[ -L "$KEYFILE" ] && die "host key must be a regular file, not a symlink: $KEYFILE"
if [ ! -f "$KEYFILE" ]; then
    ssh-keygen -q -t ed25519 -N '' -f "$KEYFILE" ||
        die "host key generation failed in $DATADIR" 1
fi
chown root:root "$KEYFILE" "${KEYFILE}.pub" 2>/dev/null || true
chmod 0600 "$KEYFILE"
chmod 0644 "${KEYFILE}.pub" 2>/dev/null || true

# Optional vinput authorized_keys (public-key path alongside the demo password).
AUTHKEYS="$DATADIR/authorized_keys"
HAVE_AUTH=0
if [ -n "$INPUT_KEY" ]; then
    [ -r "$INPUT_KEY" ] || die "authorized key file not readable: $INPUT_KEY" 1
    touch "$AUTHKEYS" || die "cannot create $AUTHKEYS" 1
    chown "$SSH_UID:$SSH_GID" "$AUTHKEYS" || die "cannot chown $AUTHKEYS" 1
    chmod 0600 "$AUTHKEYS" || die "cannot chmod $AUTHKEYS" 1
    valid="$(mktemp)" || die "mktemp failed" 1
    check="$(mktemp)" || die "mktemp failed" 1
    trap 'rm -f "$valid" "$check"' EXIT HUP INT TERM
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        printf '%s\n' "$line" > "$check"
        if ! ssh-keygen -l -f "$check" >/dev/null 2>&1; then
            die "invalid public key line in $INPUT_KEY (refusing to start)" 1
        fi
        printf '%s\n' "$line" >> "$valid"
    done < "$INPUT_KEY"
    while IFS= read -r line || [ -n "$line" ]; do
        if grep -qxF -- "$line" "$AUTHKEYS"; then
            continue
        fi
        printf '%s\n' "$line" >> "$AUTHKEYS"
    done < "$valid"
    chown "$SSH_UID:$SSH_GID" "$AUTHKEYS" || die "cannot chown $AUTHKEYS" 1
    chmod 0600 "$AUTHKEYS" || die "cannot chmod $AUTHKEYS" 1
    HAVE_AUTH=1
elif [ -s "$AUTHKEYS" ]; then
    HAVE_AUTH=1
fi

install -d -o root -g root -m 0755 "$SSHPDIR" "$RUNDIR" ||
    die "cannot create runtime directories" 1
AUTHOPT=""
if [ "$HAVE_AUTH" = 1 ]; then
    install -m 0644 -o root -g root "$AUTHKEYS" "$RUNDIR/authorized_keys" ||
        die "cannot install runtime authorized keys" 1
    AUTHOPT="AuthorizedKeysFile $RUNDIR/authorized_keys"
fi

CONFIG="$RUNDIR/sshd_config"
PIDFILE="$RUNDIR/sshd.pid"
cat > "$CONFIG" <<EOF
# Managed by aio-sshd-demo-shell.sh (AIO_SSH_MODE=demo-shell).
# Standalone config; the old SFTP-only launcher keeps its own settings.
Port $PORT
ListenAddress $BIND
HostKey $KEYFILE
PidFile $PIDFILE
PermitRootLogin no
PasswordAuthentication $PW_AUTH
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AllowAgentForwarding no
AllowTcpForwarding no
X11Forwarding no
PermitTunnel no
GatewayPorts no
AllowUsers $SSH_USER
UsePAM no
Subsystem sftp internal-sftp
PermitTTY yes
PrintMotd no
LogLevel VERBOSE
$AUTHOPT
EOF
chown root:root "$CONFIG" || die "cannot chown $CONFIG" 1
chmod 0600 "$CONFIG" || die "cannot chmod $CONFIG" 1

"$SSHD" -t -f "$CONFIG" || die "generated sshd config failed sshd -t" 1

note "demo SSH shell on $BIND:$PORT inside the container; host publish example: -p 127.0.0.1:$PORT:$PORT (host loopback only; do not open a host port automatically). user=$SSH_USER shell/TTY=yes password_auth=$PW_AUTH authorized_keys=$([ "$HAVE_AUTH" = 1 ] && echo yes || echo no) root_login=no forwarding=no. Host key: $KEYFILE; data: $DATADIR. External/public/production use is forbidden."
exec "$SSHD" -D -e -f "$CONFIG"