#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Positive/negative fixtures for scripts/aio-package-check.py.
#
# A fake podman supplies canned image labels and dpkg/apt source output, so no
# image, stack, GPU, host publish or network is used.  Each case gets a temp
# repo with docs/aio-package-delta.txt (the checker reads it relative to CWD)
# and a fake podman on PATH.
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
CHECKER="$REPO/scripts/aio-package-check.py"
TMP=$(mktemp -d /tmp/aio-pkg-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

SHA=$(printf '1%.0s' $(seq 64))
HEX2=$(printf '2%.0s' $(seq 64))

make_case() {
  root=$1
  labels=$2
  query=$3
  delta=$4
  mkdir -p "$root/docs" "$root/bin"
  printf '%s\n' "$labels" > "$root/labels.json"
  printf '%s\n' "$query" > "$root/query.txt"
  printf '%s\n' "$delta" > "$root/docs/aio-package-delta.txt"
  cat > "$root/bin/podman" <<'EOS'
#!/bin/sh
if [ "$1" = "image" ]; then cat "$FAKE_LABELS"; exit 0; fi
if [ "$1" = "run" ]; then cat "$FAKE_QUERY"; exit 0; fi
exit 1
EOS
  chmod +x "$root/bin/podman"
}

BASE_QUERY='RECORDS 12
pkg1 1.0 ii
sudo 1.9.16 ii
extra1 2.0 ii
extra2 3.0 ii
extra3 4.0 ii
extra4 4.0 ii
extra5 5.0 ii
extra6 6.0 ii
extra7 7.0 ii
extra8 8.0 ii
extra9 9.0 ii
extra10 10.0 ii
SUDOVERSION 1.9.16
SOURCES
URIs: https://snapshot.debian.org/archive/debian/20261231T000000Z
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
Check-Valid-Until: no'

BASE_DELTA='pkg1	1.0	100	'"$SHA"'	https://snapshot.debian.org/package/pkg1
sudo	1.9.16	200	'"$HEX2"'	https://snapshot.debian.org/package/sudo'

run_case() {
  name=$1
  labels=$2
  query=$3
  delta=$4
  expect=$5
  root="$TMP/case"
  rm -rf "$root"
  make_case "$root" "$labels" "$query" "$delta"
  cd "$root" || exit 1
  if PATH="$root/bin:$PATH" FAKE_LABELS="$root/labels.json" \
     FAKE_QUERY="$root/query.txt" \
     python3 "$CHECKER" testimage --expect-count 12 >"$root/out" 2>&1; then
    if [ -n "$expect" ]; then
      bad "$name: checker unexpectedly passed"
    else
      ok "$name (positive)"
    fi
  else
    if [ -z "$expect" ]; then
      bad "$name: checker failed without a expected reason: $(tail -3 "$root/out" | tr '\n' ' ')"
    elif grep -qF -- "$expect" "$root/out"; then
      ok "$name (negative: $expect)"
    else
      bad "$name: failed but missing expected '$expect'; output: $(tail -4 "$root/out" | tr '\n' ' ')"
    fi
  fi
}

# Positive: 10 main + 2 delta = 12 installed, labels present and consistent.
run_case "positive valid ledger/labels" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" "$BASE_DELTA" ""

# Missing aio label must FAIL (the old checker did not).
run_case "missing aio label FAIL" \
  '{"org.libvirtualinput.main_packages":"10"}' "$BASE_QUERY" "$BASE_DELTA" \
  "aio_packages label missing"

# Missing main label must FAIL.
run_case "missing main label FAIL" \
  '{"org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" "$BASE_DELTA" \
  "main_packages label missing"

# Non-numeric label must FAIL.
run_case "non-numeric aio label FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"abc"}' "$BASE_QUERY" "$BASE_DELTA" \
  "aio_packages label missing/invalid"

# Stale label must FAIL (no --allow-label-mismatch in this harness).
run_case "stale aio label FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"11"}' "$BASE_QUERY" "$BASE_DELTA" \
  "aio_packages label 11 != runtime installed 12"

# Runtime count larger than main+delta must FAIL.
run_case "runtime count mismatch FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' \
  "$(printf '%s\n' "$BASE_QUERY" | sed '/^SUDOVERSION /i extra11 11.0 ii')" "$BASE_DELTA" \
  "runtime 13 != main 10 + delta 2 (12)"

# Held delta member is not cleanly installed (status hi, not ii).
run_case "held delta member FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' \
  "$(printf '%s\n' "$BASE_QUERY" | sed 's/^pkg1 1.0 ii$/pkg1 1.0 hi/')" "$BASE_DELTA" \
  "not cleanly installed with ledger version"

# Residual/config-only delta member is not installed (status rc).
run_case "residual delta member FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' \
  "$(printf '%s\n' "$BASE_QUERY" | sed 's/^pkg1 1.0 ii$/pkg1 1.0 rc/')" "$BASE_DELTA" \
  "not cleanly installed with ledger version"

# Wrong delta member version must FAIL.
run_case "delta member version mismatch FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" \
  'pkg1	2.0	100	'"$SHA"'	https://snapshot.debian.org/package/pkg1
sudo	1.9.16	200	'"$HEX2"'	https://snapshot.debian.org/package/sudo' \
  "delta member pkg1 not cleanly installed with ledger version"

# Duplicate delta package row must FAIL.
run_case "duplicate delta row FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" \
  "$BASE_DELTA
pkg1	1.0	100	'"$SHA"'	https://snapshot.debian.org/package/pkg1" \
  "duplicate delta package row"

# Malformed delta row (4 fields) must FAIL.
run_case "malformed delta row FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" \
  'pkg1	1.0	100	'"$SHA"'
sudo	1.9.16	200	'"$HEX2"'	https://snapshot.debian.org/package/sudo' \
  "expected 5 TSV fields"

# Invalid SHA-256 in the ledger must FAIL.
run_case "invalid ledger sha256 FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" \
  'pkg1	1.0	100	abc	https://snapshot.debian.org/package/pkg1
sudo	1.9.16	200	'"$HEX2"'	https://snapshot.debian.org/package/sudo' \
  "invalid sha256"

# Missing sudo ledger row must FAIL.
run_case "missing sudo row FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"11"}' "$BASE_QUERY" \
  'pkg1	1.0	100	'"$SHA"'	https://snapshot.debian.org/package/pkg1' \
  "ledger has no sudo row"

# Wrong sudo version in the ledger must FAIL.
run_case "sudo version mismatch FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' "$BASE_QUERY" \
  'pkg1	1.0	100	'"$SHA"'	https://snapshot.debian.org/package/pkg1
sudo	9.9.9	200	'"$HEX2"'	https://snapshot.debian.org/package/sudo' \
  "sudo version"

# Missing signed snapshot pin/source must FAIL.
run_case "missing source pin FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' \
  "$(printf '%s\nSOURCES\nURIs: https://example.com/no-snapshot\nSigned-By: /usr/share/keyrings/debian-archive-keyring.gpg\nCheck-Valid-Until: no' "$(printf '%s' "$BASE_QUERY" | sed '/^SOURCES$/,$d')")" "$BASE_DELTA" \
  "base apt sources missing signed-snapshot pin"

# Forbidden Wine/Emulators package must FAIL.
run_case "forbidden package FAIL" \
  '{"org.libvirtualinput.main_packages":"10","org.libvirtualinput.aio_packages":"12"}' \
  "$(printf '%s\n' "$BASE_QUERY" | sed '/^SUDOVERSION /i wine 1.0 ii')" "$BASE_DELTA" \
  "forbidden Wine/Emulators package present"

if [ "$fail" -eq 0 ]; then
  echo "PACKAGE_CHECK_TEST PASS"
else
  echo "PACKAGE_CHECK_TEST FAIL"
fi
exit "$fail"