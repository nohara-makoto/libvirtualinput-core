#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Static fixture test for launcher/aio-sshd-sandbox.sh.
#
# Runs inside a disposable container (fixed image, network none, --rm) with fake
# sshd/ssh-keygen.  It does not start a real SSH listener, install openssh-server,
# use the host network, or touch /data or /home/vinput on the host.  The formal
# SSH listener is a separate real acceptance item and is not claimed here.
#
# Host example:
#   podman run --rm --pull=never --network none --entrypoint /bin/sh --user 0 \
#     -v "$PWD:/repo:ro" \
#     -v "$PWD/tests/mocks/aio_sshd_fixture:/fakebin:ro" \
#     localhost/libvirtualinput-aio:fixed-8293814597 \
#     /repo/tests/aio_sshd_fixture_test.sh /repo
#
# The same script also runs as uid 1000 for the non-root refusal case.
set -u

REPO=${1:-/repo}
SCRIPT="$REPO/launcher/aio-sshd-sandbox.sh"
FAKEBIN=/fakebin
TMP=$(mktemp -d /tmp/aio-sshd-fixture.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }
expect_rc() {
  # expect_rc <expected> <description> <command...>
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
  # Non-root refusal: the script must print the rootless internal sudo procedure
  # and exit 2 before touching anything.
  expect_rc 1 "non-root refuses and prints sudo procedure" \
    env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_AUTHORIZED_KEY=/nonexistent "$SCRIPT"
  if grep -q 'must run as root' "$TMP/out" && grep -q 'sudo apt-get install' "$TMP/out"; then
    ok "non-root message includes the internal sudo install/start procedure"
  else
    bad "non-root message missing the sudo procedure"
  fi
  if [ "$fail" -eq 0 ]; then echo "SSH_FIXTURE_NONROOT PASS"; else echo "SSH_FIXTURE_NONROOT FAIL"; fi
  exit "$fail"
fi

# Root fixture cases.
# Root fixture cases: create the dedicated SSH guest used by the final image
# (the base image has vinput but not aio-sftp).
if ! id aio-sftp >/dev/null 2>&1; then
  useradd -u 1001 -g 1000 -M -d /home/aio-sftp -s /bin/sh aio-sftp
  passwd -d aio-sftp >/dev/null 2>&1 || true
fi
mkdir -p "$TMP/data" "$TMP/run" "$TMP/nosshd" "$TMP/inputdir"
chmod 0755 "$TMP" "$TMP/data" "$TMP/run" "$TMP/nosshd"

# Minimal PATH for the missing-sshd case: utilities + fake ssh-keygen, no sshd.
for tool in install id mkdir chown chmod touch mktemp grep cat rm sh; do
  p=$(command -v "$tool" 2>/dev/null || true)
  [ -n "$p" ] && ln -sf "$p" "$TMP/nosshd/$tool"
done
ln -sf "$FAKEBIN/fake-ssh-keygen" "$TMP/nosshd/ssh-keygen"
chmod 0755 "$TMP/nosshd"

# Fake bin with the names the launcher looks up (sshd, ssh-keygen).
mkdir -p "$TMP/fakebin"
ln -sf "$FAKEBIN/fake-sshd" "$TMP/fakebin/sshd"
ln -sf "$FAKEBIN/fake-ssh-keygen" "$TMP/fakebin/ssh-keygen"

# Missing-sshd case: PATH has utilities + fake ssh-keygen but no sshd.
expect_rc 1 "missing sshd prints install procedure" \
  env PATH="$TMP/nosshd" AIO_SSH_SSHD=/nonexistent/sshd \
  AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_AUTHORIZED_KEY="$TMP/input.pub" \
  "$SCRIPT"
if grep -q 'sshd is not installed' "$TMP/out" && grep -q 'sudo apt-get install' "$TMP/out"; then
  ok "missing-sshd message includes the internal sudo install/start procedure"
else
  bad "missing-sshd message missing the install procedure"
fi

# Existing authorized_keys: one valid line, owned by vinput, 0600.
EXISTING='ssh-ed25519 AAAAREALexisting user@example'
printf '%s\n' "$EXISTING" > "$TMP/data/authorized_keys"
chown 1001:1000 "$TMP/data/authorized_keys"
chmod 0600 "$TMP/data/authorized_keys"

# A file/dir that must not be recursively chowned or changed.
mkdir -p "$TMP/data/keep"
printf 'keep\n' > "$TMP/data/keep/file"
chown 1000:1000 "$TMP/data/keep" "$TMP/data/keep/file"
chmod 0750 "$TMP/data/keep"
chmod 0640 "$TMP/data/keep/file"
KEEP_BEFORE=$(stat -c '%u:%g %a' "$TMP/data/keep" "$TMP/data/keep/file")

# Input: duplicate of the existing line + a new valid line.
cat > "$TMP/input.pub" <<EOF
$EXISTING
ssh-ed25519 AAAANEWFIRST new-user@example
EOF
chmod 0644 "$TMP/input.pub"

export PATH="$TMP/fakebin:/usr/bin:/bin"
export FAKE_SSHD_DMARKER="$TMP/marker"
export FAKE_KEYGEN_COUNT="$TMP/keygen-count"
: > "$FAKE_KEYGEN_COUNT"

expect_rc 0 "root happy path starts with fake sshd" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_AUTHORIZED_KEY="$TMP/input.pub" \
  AIO_SSH_RUNDIR="$TMP/run" AIO_SSH_SSHD_RUNDIR="$TMP/run" \
  AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  "$SCRIPT"

if [ -f "$TMP/marker" ]; then ok "fake sshd -D marker created (launcher reached exec)"; else bad "fake sshd -D marker missing"; fi

if [ "$(wc -l < "$TMP/data/authorized_keys")" -eq 2 ]; then
  ok "authorized_keys has 2 lines (existing + one new)"
else
  bad "authorized_keys line count=$(wc -l < "$TMP/data/authorized_keys") (expected 2)"
fi
if grep -qxF -- "$EXISTING" "$TMP/data/authorized_keys"; then
  ok "existing authorized_keys line preserved"
else
  bad "existing authorized_keys line was overwritten/lost"
fi
if [ "$(grep -cF -- "$EXISTING" "$TMP/data/authorized_keys")" -eq 1 ]; then
  ok "duplicate input line was not appended"
else
  bad "duplicate input line was appended more than once"
fi
if grep -qxF -- 'ssh-ed25519 AAAANEWFIRST new-user@example' "$TMP/data/authorized_keys"; then
  ok "new public key appended once"
else
  bad "new public key missing"
fi

AUTH_OWNER=$(stat -c '%u:%g %a' "$TMP/data/authorized_keys")
if [ "$AUTH_OWNER" = "1001:1000 600" ]; then
  ok "authorized_keys owner/mode 1001:1000 0600 (aio-sftp)"
else
  bad "authorized_keys owner/mode=$AUTH_OWNER (expected 1001:1000 0600)"
fi

KEY_OWNER=$(stat -c '%u:%g %a' "$TMP/data/ssh_host_ed25519_key")
if [ "$KEY_OWNER" = "0:0 600" ]; then
  ok "host key owner/mode 0:0 0600"
else
  bad "host key owner/mode=$KEY_OWNER (expected 0:0 0600)"
fi

DATA_OWNER=$(stat -c '%u:%g %a' "$TMP/data")
if [ "$DATA_OWNER" = "0:1000 750" ]; then
  ok "data dir owner/mode 0:1000 0750 (targeted, not recursive)"
else
  bad "data dir owner/mode=$DATA_OWNER (expected 0:1000 0750)"
fi

if [ "$(stat -c '%u:%g %a' "$TMP/data/keep" "$TMP/data/keep/file")" = "$KEEP_BEFORE" ]; then
  ok "non-target keep dir/file unchanged (no recursive chown/chmod)"
else
  bad "non-target keep dir/file changed: before=$KEEP_BEFORE after=$(stat -c '%u:%g %a' "$TMP/data/keep" "$TMP/data/keep/file")"
fi

if grep -q 'chown -R' "$SCRIPT"; then
  bad "script contains recursive chown -R"
else
  ok "script has no recursive chown -R"
fi

CONFIG="$TMP/run/sshd_config"
if [ -f "$CONFIG" ] && [ "$(stat -c '%u:%g %a' "$CONFIG")" = "0:0 600" ]; then
  ok "standalone config root:root 0600"
else
  bad "standalone config missing or wrong owner/mode"
fi
for req in \
  "Port 2222" \
  "ListenAddress 127.0.0.1" \
  "HostKey $TMP/data/ssh_host_ed25519_key" \
  "AuthorizedKeysFile $TMP/run/authorized_keys" \
  "PermitRootLogin no" \
  "PasswordAuthentication no" \
  "AllowAgentForwarding no" \
  "AllowTcpForwarding no" \
  "X11Forwarding no" \
  "AllowUsers aio-sftp" \
  "UsePAM no" \
  "Subsystem sftp internal-sftp" \
  "ForceCommand internal-sftp -d /data/incoming -u 0002" \
  "PermitTTY no"; do
  if grep -qxF -- "$req" "$CONFIG" 2>/dev/null; then
    ok "config contains: $req"
  else
    bad "config missing: $req"
  fi
done

RUNTIME_AUTH="$TMP/run/authorized_keys"
if [ -f "$RUNTIME_AUTH" ] &&
   [ "$(stat -c '%u:%g %a' "$RUNTIME_AUTH")" = "0:0 644" ] &&
   cmp -s "$RUNTIME_AUTH" "$TMP/data/authorized_keys"; then
  ok "runtime authorized_keys root:root 0644 and matches persistent"
else
  bad "runtime authorized_keys missing/wrong owner/mode/content"
fi

# Host key reuse and duplicate-only input: no new key generation, auth unchanged.
KEY_BEFORE=$(sha256sum "$TMP/data/ssh_host_ed25519_key" | awk '{print $1}')
AUTH_BEFORE=$(sha256sum "$TMP/data/authorized_keys" | awk '{print $1}')
cat > "$TMP/input-dup-only.pub" <<EOF
$EXISTING
ssh-ed25519 AAAAREALexisting user@example
EOF
chmod 0644 "$TMP/input-dup-only.pub"
expect_rc 0 "duplicate-only input starts (no new key)" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_AUTHORIZED_KEY="$TMP/input-dup-only.pub" \
  AIO_SSH_RUNDIR="$TMP/run" AIO_SSH_SSHD_RUNDIR="$TMP/run" \
  AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  "$SCRIPT"
KEY_AFTER=$(sha256sum "$TMP/data/ssh_host_ed25519_key" | awk '{print $1}')
AUTH_AFTER=$(sha256sum "$TMP/data/authorized_keys" | awk '{print $1}')
GENCOUNT=$(cat "$TMP/keygen-count" 2>/dev/null || echo 0)
if [ "$KEY_BEFORE" = "$KEY_AFTER" ]; then ok "existing host key preserved (reused)"; else bad "host key changed on duplicate-only run"; fi
if [ "$AUTH_BEFORE" = "$AUTH_AFTER" ]; then ok "authorized_keys unchanged on duplicate-only input"; else bad "authorized_keys changed on duplicate-only input"; fi
if [ "$GENCOUNT" -eq 1 ]; then ok "host key generated once across runs (count=$GENCOUNT)"; else bad "host key generation count=$GENCOUNT (expected 1)"; fi

# Invalid input fails closed before modifying auth.
BEFORE_INVALID=$(sha256sum "$TMP/data/authorized_keys" | awk '{print $1}')
cat > "$TMP/input-invalid.pub" <<EOF
ssh-ed25519 AAAANEWFIRST new-user@example
not-a-public-key
EOF
chmod 0644 "$TMP/input-invalid.pub"
expect_rc 1 "invalid key line fails closed" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_AUTHORIZED_KEY="$TMP/input-invalid.pub" \
  AIO_SSH_RUNDIR="$TMP/run" AIO_SSH_SSHD_RUNDIR="$TMP/run" \
  AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  "$SCRIPT"
AFTER_INVALID=$(sha256sum "$TMP/data/authorized_keys" | awk '{print $1}')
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

# No input key: existing auth preserved, launcher starts.
expect_rc 0 "no input key starts with existing auth" \
  env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_RUNDIR="$TMP/run" AIO_SSH_SSHD_RUNDIR="$TMP/run" \
  AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  "$SCRIPT"
if grep -qxF -- "$EXISTING" "$TMP/data/authorized_keys" && grep -qxF -- 'ssh-ed25519 AAAANEWFIRST new-user@example' "$TMP/data/authorized_keys"; then
  ok "existing auth preserved with no input key"
else
  bad "existing auth changed with no input key"
fi

# Optional host-published bind: explicit 0.0.0.0 in the container config,
# with the host side still an explicit loopback publish (documented, not done
# here).  The fake sshd expects the bind/user.
mkdir -p "$TMP/run0"
expect_rc 0 "AIO_SSH_BIND=0.0.0.0 starts with explicit bind" \
  env AIO_SSH_BIND=0.0.0.0 AIO_SSH_DATA_DIR="$TMP/data" \
  AIO_SSH_RUNDIR="$TMP/run0" AIO_SSH_SSHD_RUNDIR="$TMP/run0" \
  AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
  FAKE_EXPECT_BIND=0.0.0.0 FAKE_SSHD_DMARKER="$TMP/marker0" \
  "$SCRIPT"
if [ -f "$TMP/marker0" ] &&
   grep -qxF 'ListenAddress 0.0.0.0' "$TMP/run0/sshd_config" &&
   grep -qxF 'AllowUsers aio-sftp' "$TMP/run0/sshd_config"; then
  ok "0.0.0.0 bind config/marker (host publish remains explicit/loopback)"
else
  bad "0.0.0.0 bind config/marker missing"
fi

# Banner wording/display check: the host publish example
# is always the loopback 127.0.0.1:<port>:<port> (never the container bind),
# and /data/incoming is described as a start directory (not chroot/"root").
mkdir -p "$TMP/runbanner"
if env AIO_SSH_DATA_DIR="$TMP/data" AIO_SSH_RUNDIR="$TMP/runbanner" \
     AIO_SSH_SSHD_RUNDIR="$TMP/runbanner" AIO_SSH_SSHD="$FAKEBIN/fake-sshd" \
     "$SCRIPT" >"$TMP/banner.out" 2>&1; then
  ok "banner capture run starts (rc=0)"
else
  bad "banner capture run failed (rc=$?)"
fi
if grep -qF 'publish explicitly with -p 127.0.0.1:2222:2222' "$TMP/banner.out" 2>/dev/null; then
  ok "banner host example is fixed loopback 127.0.0.1:2222:2222"
else
  bad "banner host example is not the fixed loopback 127.0.0.1:2222:2222"
fi
if ! grep -qF -- '-p 0.0.0.0:2222:2222' "$TMP/banner.out" 2>/dev/null; then
  ok "banner never advertises a 0.0.0.0 host publish example"
else
  bad "banner advertises 0.0.0.0 host publish example"
fi
if grep -qF 'SFTP start directory /data/incoming' "$TMP/banner.out" 2>/dev/null &&
   grep -qF 'not chroot' "$TMP/banner.out" 2>/dev/null; then
  ok "banner describes /data/incoming as start directory (not chroot)"
else
  bad "banner does not describe /data/incoming as a non-chroot start directory"
fi
if ! grep -qiE 'SFTP (handover )?root /data/incoming|SFTP root' "$TMP/banner.out" 2>/dev/null; then
  ok "banner does not call /data/incoming an SFTP root/chroot"
else
  bad "banner still calls /data/incoming an SFTP root/chroot"
fi

# Same banner check for the explicit 0.0.0.0 container bind: the host example
# must still be loopback-only.
mkdir -p "$TMP/runbanner0"
if env AIO_SSH_BIND=0.0.0.0 AIO_SSH_DATA_DIR="$TMP/data" \
     AIO_SSH_RUNDIR="$TMP/runbanner0" AIO_SSH_SSHD_RUNDIR="$TMP/runbanner0" \
     AIO_SSH_SSHD="$FAKEBIN/fake-sshd" FAKE_EXPECT_BIND=0.0.0.0 \
     "$SCRIPT" >"$TMP/banner0.out" 2>&1; then
  ok "0.0.0.0 banner capture run starts (rc=0)"
else
  bad "0.0.0.0 banner capture run failed (rc=$?)"
fi
if grep -qF 'publish explicitly with -p 127.0.0.1:2222:2222' "$TMP/banner0.out" 2>/dev/null &&
   ! grep -qF -- '-p 0.0.0.0:2222:2222' "$TMP/banner0.out" 2>/dev/null; then
  ok "0.0.0.0 container bind still shows loopback-only host example"
else
  bad "0.0.0.0 banner host example is not loopback-only"
fi

if [ "$fail" -eq 0 ]; then
  echo "SSH_FIXTURE_ROOT PASS"
  exit 0
fi
echo "SSH_FIXTURE_ROOT FAIL"
exit 1