#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Static fixture test for launcher/aio-sshd-demo-shell.sh (AIO_SSH_MODE=demo-shell).
#
# Runs inside a disposable container (fixed image, network none, --rm) with fake
# sshd/ssh-keygen/chpasswd.  It does not start a real SSH listener, install a
# package, use the host network, or touch /data or /home/vinput on the host.
# The formal localhost SSH listener is a separate real acceptance item.
#
# Host example (root fixture):
#   podman run --rm --pull=never --network none --entrypoint /bin/sh \
#     -v "$PWD:/repo:ro" \
#     -v "$PWD/tests/mocks/aio_sshd_demo_fixture:/fakebin:ro" \
#     localhost/libvirtualinput-aio:fixed-8293814597 \
#     /repo/tests/aio_sshd_demo_shell_fixture_test.sh /repo
set -u

REPO=${1:-/repo}
SCRIPT="$REPO/launcher/aio-sshd-demo-shell.sh"
TMP=$(mktemp -d /tmp/aio-demo-shell.XXXXXX) || exit 1
FAKEBIN="$TMP/fakebin"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }
expect_rc() {
  expected=$1
  desc=$2
  shift 2
  "$@" >"$TMP/out" 2>&1
  rc=$?
  if [ "$rc" -eq "$expected" ]; then
    ok "$desc (rc=$rc)"
  else
    bad "$desc (expected rc=$expected, got rc=$rc; output: $(tr '\n' ' ' < "$TMP/out"))"
  fi
}

if [ "$(id -u)" -ne 0 ]; then
  expect_rc 2 "non-root refuses and prints sudo procedure" \
    env AIO_SSH_DEMO_PASSWORD=demo "$SCRIPT"
  if grep -q 'must run as root' "$TMP/out" && grep -q 'sudo -n AIO_SSH_MODE=demo-shell' "$TMP/out"; then
    ok "non-root message includes the internal sudo procedure"
  else
    bad "non-root message missing the sudo procedure"
  fi
  if [ "$fail" -eq 0 ]; then echo "DEMO_SHELL_FIXTURE_NONROOT PASS"; else echo "DEMO_SHELL_FIXTURE_NONROOT FAIL"; fi
  exit "$fail"
fi

id vinput >/dev/null 2>&1 || useradd -u 1000 -g 1000 -M -d /home/vinput -s /bin/sh vinput
mkdir -p "$TMP/data" "$TMP/run" "$TMP/nosshd" "$TMP/fakebin"
chmod 0755 "$TMP" "$TMP/data" "$TMP/run" "$TMP/nosshd"

# Minimal PATH for the missing-sshd case.
for tool in install id mkdir chown chmod touch mktemp grep cat rm sh printf env; do
  p=$(command -v "$tool" 2>/dev/null || true)
  [ -n "$p" ] && ln -sf "$p" "$TMP/nosshd/$tool"
done
ln -sf "$FAKEBIN/fake-ssh-keygen" "$TMP/nosshd/ssh-keygen"
chmod 0755 "$TMP/nosshd"

# Fake sshd: -t validates (exit 0); -D creates a marker and exits.
cat > "$FAKEBIN/fake-sshd" <<'EOF'
#!/bin/sh
case "$1" in
  -t) exit 0 ;;
  -D) touch "${FAKE_SSHD_DMARKER:-/tmp/aio-demo-sshd-marker}" ;;
  *) exit 0 ;;
esac
EOF

# Fake ssh-keygen: validate -l on a plausible ed25519 line; create a dummy key
# pair on generation.  No real key material is needed for the static test.
cat > "$FAKEBIN/fake-ssh-keygen" <<'EOF'
#!/bin/sh
if [ "$1" = "-l" ]; then
  file=""
  while [ $# -gt 0 ]; do
    if [ "$1" = "-f" ]; then shift; file=$1; break; fi
    shift
  done
  line=$(head -1 "${file:-/dev/null}" 2>/dev/null || true)
  case "$line" in
    "ssh-ed25519 AAA"*" "*) exit 0 ;;
    *) exit 1 ;;
  esac
fi
if [ "$1" = "-q" ]; then
  key=""
  while [ $# -gt 0 ]; do
    if [ "$1" = "-f" ]; then shift; key=$1; break; fi
    shift
  done
  [ -n "$key" ] || exit 1
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NNTEAAAAIBM dummy-fixture-key\n' > "$key"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NNTEAAAAIBM dummy-fixture-key.pub\n' > "$key.pub"
  exit 0
fi
exit 0
EOF

# Fake chpasswd: consume stdin (never log it) and record that it ran.
cat > "$FAKEBIN/fake-chpasswd" <<'EOF'
#!/bin/sh
cat >/dev/null
touch "${FAKE_CHPASSWD_MARKER:-/tmp/aio-demo-chpasswd-marker}"
exit 0
EOF

chmod 0755 "$FAKEBIN/fake-sshd" "$FAKEBIN/fake-ssh-keygen" "$FAKEBIN/fake-chpasswd"
ln -sf fake-chpasswd "$FAKEBIN/chpasswd"
ln -sf fake-ssh-keygen "$FAKEBIN/ssh-keygen"

# Missing-sshd case: utilities + fake ssh-keygen, no sshd.
expect_rc 1 "missing sshd prints install procedure" \
  env PATH="$TMP/nosshd" AIO_SSH_SSHD=/nonexistent/sshd \
  AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_DEMO_PASSWORD=demo \
  "$SCRIPT"
if grep -q 'sshd is not installed' "$TMP/out" && grep -q 'sudo -n AIO_SSH_MODE=demo-shell' "$TMP/out"; then
  ok "missing-sshd message includes the opt-in procedure"
else
  bad "missing-sshd message missing the procedure"
fi

export PATH="$FAKEBIN:/usr/bin:/bin"
export FAKE_SSHD_DMARKER="$TMP/marker"
export FAKE_CHPASSWD_MARKER="$TMP/chpasswd-marker"

# Root happy path: explicit demo password, loopback bind, no authorized key.
expect_rc 0 "root happy path starts with fake sshd (demo password)" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_RUNDIR="$TMP/run" \
  AIO_SSH_SSHD_RUNDIR="$TMP/run" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  AIO_SSH_DEMO_PASSWORD=demo-test-only \
  AIO_SSH_PORT=2222 AIO_SSH_BIND=127.0.0.1 \
  "$SCRIPT"

if [ -f "$TMP/marker" ]; then ok "fake sshd -D marker created (launcher reached exec)"; else bad "fake sshd -D marker missing"; fi
if [ -f "$TMP/chpasswd-marker" ]; then ok "demo password was applied through chpasswd"; else bad "chpasswd was not invoked"; fi
if grep -q 'demo-test-only' "$TMP/out" 2>/dev/null; then bad "demo password leaked in output"; else ok "demo password not logged"; fi

CONFIG="$TMP/run/sshd_config"
for req in \
  "Port 2222" \
  "ListenAddress 127.0.0.1" \
  "HostKey $TMP/data/ssh_host_ed25519_key" \
  "PidFile $TMP/run/sshd.pid" \
  "PermitRootLogin no" \
  "PasswordAuthentication yes" \
  "KbdInteractiveAuthentication no" \
  "PermitEmptyPasswords no" \
  "AllowAgentForwarding no" \
  "AllowTcpForwarding no" \
  "X11Forwarding no" \
  "PermitTunnel no" \
  "GatewayPorts no" \
  "AllowUsers vinput" \
  "UsePAM no" \
  "Subsystem sftp internal-sftp" \
  "PermitTTY yes" \
  "PrintMotd no" \
  "LogLevel VERBOSE"; do
  if grep -qxF -- "$req" "$CONFIG" 2>/dev/null; then
    ok "config contains: $req"
  else
    bad "config missing: $req"
  fi
done
if grep -q 'ForceCommand' "$CONFIG"; then
  bad "demo-shell config must not force SFTP-only (shell/TTY expected)"
else
  ok "demo-shell config has no ForceCommand (shell/TTY allowed)"
fi
if grep -q 'AuthorizedKeysFile' "$CONFIG"; then
  bad "demo-shell config unexpectedly has AuthorizedKeysFile without input key"
else
  ok "demo-shell config omits AuthorizedKeysFile when no key input"
fi

KEY_OWNER=$(stat -c '%u:%g %a' "$TMP/data/ssh_host_ed25519_key" 2>/dev/null || echo missing)
if [ "$KEY_OWNER" = "0:0 600" ]; then
  ok "host key owner/mode 0:0 600"
else
  bad "host key owner/mode=$KEY_OWNER (expected 0:0 600)"
fi
if grep -q 'chown -R' "$SCRIPT"; then
  bad "script contains recursive chown -R"
else
  ok "script has no recursive chown -R"
fi
if grep -q 'demo-test-only' "$SCRIPT"; then
  bad "script embeds a demo password"
else
  ok "script embeds no demo password"
fi

# Unset password and no authorized key: fail closed before starting.
rm -f "$TMP/marker2" "$TMP/chpasswd-marker2"
expect_rc 1 "unset password and no key fails closed" \
  env AIO_SSH_DATA_DIR="$TMP/data2" AIO_SSH_RUNDIR="$TMP/run2" \
  AIO_SSH_SSHD_RUNDIR="$TMP/run2" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  AIO_SSH_DEMO_PASSWORD='' \
  "$SCRIPT"
if grep -q 'no credentials' "$TMP/out"; then
  ok "no-credentials error is explicit"
else
  bad "no-credentials error message missing"
fi
if [ -f "$TMP/data2/ssh_host_ed25519_key" ]; then
  bad "host key generated before credential validation"
else
  ok "no host key generated before credential validation"
fi

# Authorized-key path: append/dedupe, vinput-owned 0600, host key reused.
mkdir -p "$TMP/data3" "$TMP/run3"
EXISTING='ssh-ed25519 AAAAREALexisting user@example'
printf '%s\n' "$EXISTING" > "$TMP/data3/authorized_keys"
chown 1000:1000 "$TMP/data3/authorized_keys"
chmod 0600 "$TMP/data3/authorized_keys"
KEY_BEFORE=$(sha256sum "$TMP/data3/ssh_host_ed25519_key" 2>/dev/null | awk '{print $1}' || true)
cat > "$TMP/input.pub" <<EOF
$EXISTING
ssh-ed25519 AAAANEWFIRST new-user@example
EOF
chmod 0644 "$TMP/input.pub"
expect_rc 0 "authorized-key path starts with fake sshd" \
  env AIO_SSH_DATA_DIR="$TMP/data3" AIO_SSH_RUNDIR="$TMP/run3" \
  AIO_SSH_SSHD_RUNDIR="$TMP/run3" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  AIO_SSH_AUTHORIZED_KEY="$TMP/input.pub" \
  AIO_SSH_DEMO_PASSWORD=demo-test-only \
  "$SCRIPT"
if [ "$(wc -l < "$TMP/data3/authorized_keys")" -eq 2 ]; then
  ok "authorized_keys has 2 lines (existing + one new)"
else
  bad "authorized_keys line count=$(wc -l < "$TMP/data3/authorized_keys") (expected 2)"
fi
if grep -qxF -- "$EXISTING" "$TMP/data3/authorized_keys"; then
  ok "existing authorized_keys line preserved"
else
  bad "existing authorized_keys line overwritten/lost"
fi
if [ "$(grep -cF -- "$EXISTING" "$TMP/data3/authorized_keys")" -eq 1 ]; then
  ok "duplicate input line was not appended"
else
  bad "duplicate input line was appended more than once"
fi
AUTH_OWNER=$(stat -c '%u:%g %a' "$TMP/data3/authorized_keys" 2>/dev/null || echo missing)
if [ "$AUTH_OWNER" = "1000:1000 600" ]; then
  ok "authorized_keys owner/mode 1000:1000 0600 (vinput)"
else
  bad "authorized_keys owner/mode=$AUTH_OWNER (expected 1000:1000 0600)"
fi
if grep -qxF "AuthorizedKeysFile $TMP/run3/authorized_keys" "$TMP/run3/sshd_config" 2>/dev/null; then
  ok "config includes runtime AuthorizedKeysFile"
else
  bad "config missing runtime AuthorizedKeysFile"
fi
if grep -q 'PasswordAuthentication yes' "$TMP/run3/sshd_config" 2>/dev/null; then
  ok "config keeps demo password auth alongside authorized keys"
else
  bad "config missing PasswordAuthentication yes"
fi
if [ -n "$KEY_BEFORE" ]; then
  KEY_AFTER=$(sha256sum "$TMP/data3/ssh_host_ed25519_key" | awk '{print $1}')
  if [ "$KEY_BEFORE" = "$KEY_AFTER" ]; then ok "existing host key preserved (reused)"; else bad "host key changed"; fi
else
  ok "host key generated for the authorized-key case"
fi

# Invalid input fails closed before modifying auth.
BEFORE_INVALID=$(sha256sum "$TMP/data3/authorized_keys" | awk '{print $1}')
cat > "$TMP/input-invalid.pub" <<'EOF'
ssh-ed25519 AAAANEWFIRST new-user@example
not-a-public-key
EOF
chmod 0644 "$TMP/input-invalid.pub"
expect_rc 1 "invalid key line fails closed" \
  env AIO_SSH_DATA_DIR="$TMP/data3" AIO_SSH_RUNDIR="$TMP/run4" \
  AIO_SSH_SSHD_RUNDIR="$TMP/run4" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  AIO_SSH_AUTHORIZED_KEY="$TMP/input-invalid.pub" \
  AIO_SSH_DEMO_PASSWORD=demo-test-only \
  "$SCRIPT"
AFTER_INVALID=$(sha256sum "$TMP/data3/authorized_keys" | awk '{print $1}')
if [ "$BEFORE_INVALID" = "$AFTER_INVALID" ]; then
  ok "authorized_keys unchanged after invalid input (fail closed)"
else
  bad "authorized_keys changed after invalid input"
fi
if grep -q 'invalid public key line' "$TMP/out"; then
  ok "invalid-key error is explicit"
else
  bad "invalid-key error message missing"
fi

# Explicit 0.0.0.0 container bind: host example remains loopback-only.
mkdir -p "$TMP/run5"
expect_rc 0 "default 0.0.0.0 container bind starts with fake sshd" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_RUNDIR="$TMP/run5" \
  AIO_SSH_SSHD_RUNDIR="$TMP/run5" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  AIO_SSH_DEMO_PASSWORD=demo-test-only \
  "$SCRIPT"
if grep -qxF 'ListenAddress 0.0.0.0' "$TMP/run5/sshd_config" 2>/dev/null; then
  ok "0.0.0.0 container bind config"
else
  bad "0.0.0.0 bind config missing"
fi
if grep -qF -- '-p 127.0.0.1:2222:2222' "$TMP/out" 2>/dev/null &&
   ! grep -qF -- '-p 0.0.0.0:2222:2222' "$TMP/out" 2>/dev/null; then
  ok "banner host example is loopback-only even for 0.0.0.0 container bind"
else
  bad "banner host example is not loopback-only"
fi

if [ "$fail" -eq 0 ]; then
  echo "DEMO_SHELL_FIXTURE_ROOT PASS"
  exit 0
fi
echo "DEMO_SHELL_FIXTURE_ROOT FAIL"
exit 1