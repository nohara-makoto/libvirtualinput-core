#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P17e hardened OCI runner (reproducible): runs the P17 container_test
# under strict isolation flags, then the deploy/systemd test.
#
# Strict flags for container_test:
#   --cap-drop ALL --security-opt no-new-privileges --read-only
#   --tmpfs /tmp:rw,exec,size=1g, uid 1000, no host devices passed.
# The container itself records `id` and the absence of /dev/input/event*
# nodes into run.log (container_test.sh fails if real input nodes are
# present); this runner additionally records the exact flags and podman
# version into results/container/hardened_env.txt.
#
# The deploy half (run_deploy_test.sh) uses a systemd PID-1 container;
# see that script for why cap-drop/read-only cannot be applied there.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$SCRIPT_DIR/results/container" "$SCRIPT_DIR/results/deploy"
{
  echo "date: $(date -u +%FT%TZ)"
  echo "podman: $(podman --version 2>&1)"
  echo "flags: --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,exec,size=1g"
  echo "image: localhost/libvirtualinput-p17test:latest"
} > "$SCRIPT_DIR/results/container/hardened_env.txt"

export PODMAN_EXTRA_ARGS="--cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:rw,exec,size=1g"
echo "=== hardened container_test ==="
bash "$SCRIPT_DIR/run_wayland_test.sh" || { echo "FAIL: hardened container_test"; exit 1; }

echo "=== deploy test (dist + systemd service) ==="
bash "$SCRIPT_DIR/run_deploy_test.sh" || { echo "FAIL: deploy test"; exit 1; }

echo "PASS: p17 hardened runner (container_test strict OCI + deploy/systemd)"
