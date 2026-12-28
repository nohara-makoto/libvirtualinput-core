#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P17e deploy-test host runner: starts the test image with systemd as
# PID 1 (--systemd=always), creates the unprivileged "tester" user, and
# runs deploy_test.sh inside a pam_systemd session (which starts the
# systemd --user instance). The test itself exercises the dist tarball
# install (install.sh --user --link-current) and the sample
# vinput-wayland.service lifecycle.
#
# Why this runner does not use cap-drop ALL / --read-only (unlike the
# container_test hardened run): a systemd PID-1 + logind/pam_systemd
# user manager inside rootless podman needs a writable cgroup/runtime
# hierarchy; with cap-drop ALL or a read-only rootfs the user manager
# exits before creating its private bus socket (see
# docs/p17-wayland-bridge.md, P17e section). The container still runs
# only as uid 1000 for all test processes and gets no host input
# devices. The strict cap-drop/read-only run is run_hardened_test.sh's
# container_test half.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
OUT="$SCRIPT_DIR/results/deploy"
mkdir -p "$OUT"
chmod 777 "$OUT"
NAME="p17deploy-$$"

podman build -f "$SCRIPT_DIR/Dockerfile" -t localhost/libvirtualinput-p17test:latest "$SCRIPT_DIR" >"$OUT/image_build.log" 2>&1 \
  || { tail -20 "$OUT/image_build.log" >&2; echo "FAIL: p17 image build"; exit 1; }

podman rm -f "$NAME" >/dev/null 2>&1 || true
podman run -d --name "$NAME" --systemd=always \
  -v "$ROOT:/work:ro" -v "$OUT:/work-out" \
  localhost/libvirtualinput-p17test:latest /usr/lib/systemd/systemd --log-level=info \
  >"$OUT/container-id.log" 2>&1 || { echo "FAIL: deploy container start"; cat "$OUT/container-id.log"; exit 1; }
cleanup() { podman rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

for _ in $(seq 1 60); do
  STATE=$(podman exec "$NAME" systemctl is-system-running 2>/dev/null || true)
  [ "$STATE" = "running" ] && break
  sleep 0.5
done
if [ "$STATE" != "running" ]; then
  echo "FAIL: systemd did not reach running state (state=$STATE)"
  podman logs "$NAME" 2>&1 | tail -20
  exit 1
fi
echo "systemd PID1 running"

podman exec "$NAME" useradd -m tester || { echo "FAIL: useradd tester"; exit 1; }

timeout 600 podman exec "$NAME" su tester -c 'bash /work/tests/upstream/p17/deploy_test.sh' 2>&1 | tee "$OUT/run.log"
RC=${PIPESTATUS[0]}
echo "deploy container rc=$RC"
if [ "$RC" -ne 0 ]; then
  podman logs "$NAME" 2>&1 | tail -30
fi
exit $RC
