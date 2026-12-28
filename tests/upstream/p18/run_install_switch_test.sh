#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P18b host runner for install_switch_test.sh: plain uid-1000 container
# (no systemd needed), repo mounted read-only, RC tarballs taken from
# release/ (persistent storage) inside the image.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
OUT="$SCRIPT_DIR/results/install-switch"
mkdir -p "$OUT"
chmod 777 "$OUT"
timeout 600 podman run --rm --user 1000:1000 \
  --cap-drop ALL --security-opt no-new-privileges --read-only \
  --tmpfs /tmp:rw,exec,size=1g \
  -v "$ROOT:/work:ro" -v "$OUT:/work-out" \
  --entrypoint bash localhost/libvirtualinput-p17test:latest \
  /work/tests/upstream/p18/install_switch_test.sh 2>&1 | tee "$OUT/run.log"
RC=${PIPESTATUS[0]}
echo "install-switch rc=$RC"
exit $RC
