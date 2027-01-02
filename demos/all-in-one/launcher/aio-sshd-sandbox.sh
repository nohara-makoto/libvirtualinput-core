#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# OPTIONAL disposable-sandbox SSH/SFTP launcher (not enabled by default).
#
# The standard image publishes only 8080 (MWS web UI); Sunshine admin is
# internal HTTPS 47990.  This optional launcher is started explicitly inside a
# disposable sandbox after the optional openssh-server package is installed with
# the documented rootless internal sudo procedure.  Default bind is
# 127.0.0.1:2222 inside the container (container-local; no host publish).  For
# the optional host-published case, start with AIO_SSH_BIND=0.0.0.0 and publish
# explicitly on the host loopback only (e.g. -p 127.0.0.1:2222:2222); never open
# a host port automatically.  Default SSH remains off and the standard
# quickstart is the single 8080 port.
#
# Security properties:
#   - public keys only; no root login, no password/remote/password auth,
#     no agent/TCP/X11 forwarding, no tunnels/gateway ports;
#   - SSH login is the dedicated aio-sftp guest (default; final image UID
#     1001/GID 1000, no sudo, no root login, empty password with
#     PermitEmptyPasswords no/PasswordAuthentication no); the standard demo
#     user vinput keeps its rootless sudo and is not replaced.  The locked
#     vinput account is not used for SSH public-key login;
#   - unique per-data-dir ed25519 host key (root-only), never a fixed/private
#     key shipped in the image; an existing host key is preserved;
#   - authorized keys live at /data/etc/ssh/authorized_keys, owned by the SSH
#     user (default aio-sftp; final image 1001:1000) mode 0600, so the user
#     can transfer/edit them; the script
#     appends supplied public keys without overwriting existing auth and without
#     duplicates; it never recursively chowns and does not touch host sshd,
#     host ports, or existing host auth;
#   - minimal standalone config under /run/aio-sshd (not /etc/ssh/sshd_config),
#     validated with sshd -t before exec; no secrets logged.
#
# Install/start procedure (inside the disposable sandbox, as vinput):
#   sudo apt-get update
#   sudo apt-get install -y --no-install-recommends openssh-server
#   # default: container-local 127.0.0.1:2222, no host publish
#   sudo AIO_SSH_AUTHORIZED_KEY=/path/to/key.pub \
#     /usr/local/bin/aio-sshd-sandbox.sh
#   # optional host-published case (explicit host loopback publish only):
#   sudo AIO_SSH_USER=aio-sftp AIO_SSH_BIND=0.0.0.0 \
#     AIO_SSH_AUTHORIZED_KEY=/path/to/key.pub \
#     /usr/local/bin/aio-sshd-sandbox.sh
#   # host side: add -p 127.0.0.1:2222:2222 to the run command (loopback only)
# The script must run as root (it manages /data host keys and starts sshd); the
# SSH user owns the authorized_keys file.  Stop it with Ctrl-C / container
# stop.  The formal SSH listener is a separate real acceptance item; this static
# fixture test uses fake sshd/ssh-keygen and no listener/network.
set -eu

PORT="${AIO_SSH_PORT:-2222}"
DATADIR="${AIO_SSH_DATA_DIR:-/data/etc/ssh}"
AUTHKEYS="${AIO_SSH_AUTHORIZED_KEYS:-$DATADIR/authorized_keys}"
KEYFILE="${AIO_SSH_HOST_KEY:-$DATADIR/ssh_host_ed25519_key}"
RUNDIR="${AIO_SSH_RUNDIR:-/run/aio-sshd}"
SSHPDIR="${AIO_SSH_SSHD_RUNDIR:-/run/sshd}"
INPUT_KEY="${AIO_SSH_AUTHORIZED_KEY:-}"
SSH_USER="${AIO_SSH_USER:-aio-sftp}"
BIND="${AIO_SSH_BIND:-127.0.0.1}"
SSHD="${AIO_SSH_SSHD:-/usr/sbin/sshd}"

die() { printf 'aio-sshd-sandbox: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "must run as root inside the container. As vinput run:
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends openssh-server
  sudo AIO_SSH_AUTHORIZED_KEY=/path/to/key.pub $0"

[ -x "$SSHD" ] ||
  die "openssh-server/sshd is not installed/executable at $SSHD. Inside the disposable sandbox as vinput run:
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends openssh-server
  sudo AIO_SSH_AUTHORIZED_KEY=/path/to/key.pub $0"
command -v ssh-keygen >/dev/null 2>&1 ||
  die "ssh-keygen not found; install openssh-server/openssh-client"

id "$SSH_USER" >/dev/null 2>&1 ||
  die "SSH user $SSH_USER not found (final image creates aio-sftp; fixture creates it)"
SSH_UID="$(id -u "$SSH_USER")"
SSH_GID="$(id -g "$SSH_USER")"

# The data directory is traversable by the SSH user group so the user can edit
# authorized keys, but host keys stay root-only.  This is a targeted
# chown/chmod on the directory, not a recursive chown.
install -d -o root -g "$SSH_GID" -m 0750 "$DATADIR"
chown root:"$SSH_GID" "$DATADIR"
chmod 0750 "$DATADIR"

# Unique per-data-dir host key; preserve an existing one.  No fixed/private key
# is shipped in the image.
[ -L "$KEYFILE" ] && die "host key must be a regular file, not a symlink: $KEYFILE"
if [ ! -f "$KEYFILE" ]; then
  ssh-keygen -q -t ed25519 -N '' -f "$KEYFILE"
fi
chown root:root "$KEYFILE" "${KEYFILE}.pub" 2>/dev/null || true
chmod 0600 "$KEYFILE"
chmod 0644 "${KEYFILE}.pub" 2>/dev/null || true

# Authorized keys: SSH-user-owned 0600.  Never overwrite; append validated,
# de-duplicated public keys.  No recursive chown.
[ -L "$AUTHKEYS" ] && die "authorized_keys must be a regular file, not a symlink: $AUTHKEYS"
touch "$AUTHKEYS" || die "cannot create $AUTHKEYS"
chown "$SSH_UID:$SSH_GID" "$AUTHKEYS"
chmod 0600 "$AUTHKEYS"

if [ -n "$INPUT_KEY" ]; then
  [ -r "$INPUT_KEY" ] || die "authorized key file not readable: $INPUT_KEY"
  valid="$(mktemp)" || die "mktemp failed"
  check="$(mktemp)" || die "mktemp failed"
  trap 'rm -f "$valid" "$check"' EXIT HUP INT TERM
  # Two-pass: validate every non-comment line before modifying auth, so an
  # invalid line fails closed without partially changing authorized_keys.
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) continue ;;
    esac
    printf '%s\n' "$line" > "$check"
    if ! ssh-keygen -l -f "$check" >/dev/null 2>&1; then
      die "invalid public key line in $INPUT_KEY (options-prefixed/invalid keys are not supported); refusing to start"
    fi
    printf '%s\n' "$line" >> "$valid"
  done < "$INPUT_KEY"
  while IFS= read -r line || [ -n "$line" ]; do
    if grep -qxF -- "$line" "$AUTHKEYS"; then
      continue
    fi
    printf '%s\n' "$line" >> "$AUTHKEYS"
  done < "$valid"
  chown "$SSH_UID:$SSH_GID" "$AUTHKEYS"
  chmod 0600 "$AUTHKEYS"
else
  if [ ! -s "$AUTHKEYS" ]; then
    printf 'aio-sshd-sandbox: warning: no authorized keys configured yet; add one as the SSH user to %s or set AIO_SSH_AUTHORIZED_KEY\n' "$AUTHKEYS" >&2
  fi
fi

install -d -o root -g root -m 0755 "$SSHPDIR" "$RUNDIR"
# StrictModes-safe runtime copy: sshd reads this root:root 0644 file under the
# root:root 0755 /run/aio-sshd, not the vinput-owned /data ancestor.  The
# persistent /data/etc/ssh/authorized_keys remains the user-editable source;
# restart the launcher to pick up edits made after the last start.
RUNTIME_AUTHKEYS="$RUNDIR/authorized_keys"
install -m 0644 -o root -g root "$AUTHKEYS" "$RUNTIME_AUTHKEYS" ||
  die "cannot install runtime authorized keys $RUNTIME_AUTHKEYS"
CONFIG="$RUNDIR/sshd_config"
PIDFILE="$RUNDIR/sshd.pid"
cat > "$CONFIG" <<EOF
# Managed by aio-sshd-sandbox.sh; standalone config, not /etc/ssh/sshd_config.
Port $PORT
ListenAddress $BIND
HostKey $KEYFILE
AuthorizedKeysFile $RUNTIME_AUTHKEYS
PidFile $PIDFILE
PermitRootLogin no
PasswordAuthentication no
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
# Start directory only: internal-sftp -d sets the initial cwd, it is not a chroot.
ForceCommand internal-sftp -d /data/incoming -u 0002
PermitTTY no
LogLevel VERBOSE
EOF
chown root:root "$CONFIG"
chmod 0600 "$CONFIG"

"$SSHD" -t -f "$CONFIG" || die "generated sshd config failed sshd -t"
printf 'aio-sshd-sandbox: optional SSH/SFTP on %s:%s inside the container; publish explicitly with -p 127.0.0.1:%s:%s (host loopback only, independent of the container bind). Public keys only; no root login/password/forwarding; SFTP start directory /data/incoming (not chroot), umask 0002, no shell/TTY. Host key: %s; persistent authorized keys: %s; runtime sshd-readable copy: %s (restart after editing the persistent file)\n' \
  "$BIND" "$PORT" "$PORT" "$PORT" "$KEYFILE" "$AUTHKEYS" "$RUNTIME_AUTHKEYS" >&2
exec "$SSHD" -D -e -f "$CONFIG"