#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P17 host runner: builds the sway container image (cached), builds the
# host-side DS5 helpers used by the simultaneous HIDAPI section (into the
# gitignored build/ tree), and runs container_test.sh inside the image
# (non-privileged uid 1000, headless sway).
#
# Extra podman flags can be injected for hardened runs, e.g. via
# run_hardened_test.sh:
#   PODMAN_EXTRA_ARGS="--cap-drop ALL --security-opt no-new-privileges ..."
# Word splitting of PODMAN_EXTRA_ARGS is intentional.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
mkdir -p "$SCRIPT_DIR/results/container"
chmod 777 "$SCRIPT_DIR/results/container"

build_ds5_helpers() {
  local LVH_INC="${LVH_INC:-/tmp/opencode/p13b/sunshine/third-party/libvirtualhid/src/include}"
  local LVH_LIB="${LVH_LIB:-/tmp/opencode/p13b/sunshine/build/third-party/libvirtualhid/src/libvirtualhid.a}"
  mkdir -p "$ROOT/build"
  if [ -f "$LVH_LIB" ] && [ -d "$LVH_INC" ]; then
    c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
      $(pkg-config --libs glib-2.0 gobject-2.0) \
      -lpthread -ldl -lX11 -lXtst -levdev -o "$ROOT/build/uhid_ps_probe" \
      || { echo "FAIL: uhid_ps_probe build"; exit 1; }
    gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/upstream/p15/sdl_state_check.c" \
      -o "$ROOT/build/sdl2_state_check" $(pkg-config --libs sdl2) \
      || { echo "FAIL: sdl2_state_check build"; exit 1; }
    echo "built DS5 helpers into build/ (uhid_ps_probe, sdl2_state_check)"
  else
    echo "NOTE: libvirtualhid not found at LVH_LIB=$LVH_LIB LVH_INC=$LVH_INC;"
    echo "      the DS5 simultaneous section will FAIL in the container."
  fi
}
build_ds5_helpers

podman build -f "$SCRIPT_DIR/Dockerfile" -t localhost/libvirtualinput-p17test:latest "$SCRIPT_DIR" >"$SCRIPT_DIR/results/container/image_build.log" 2>&1 \
  || { tail -20 "$SCRIPT_DIR/results/container/image_build.log" >&2; echo "FAIL: p17 image build"; exit 1; }
# Test-only device access for the P17 container: vinputd creates virtual
# uinput devices and the producers use UHID.  The product image/runtime
# remains non-privileged and does not require these devices; this is the
# external test harness.  input group membership is needed for the
# root:input device nodes (0660) in this environment.
P17_TEST_DEV_ARGS=""
P17_INPUT_GROUP="$(getent group input 2>/dev/null | cut -d: -f3)"
[ -n "${P17_INPUT_GROUP:-}" ] && P17_TEST_DEV_ARGS="$P17_TEST_DEV_ARGS --group-add $P17_INPUT_GROUP"
[ -e /dev/uhid ] && P17_TEST_DEV_ARGS="$P17_TEST_DEV_ARGS --device /dev/uhid"
[ -e /dev/uinput ] && P17_TEST_DEV_ARGS="$P17_TEST_DEV_ARGS --device /dev/uinput"

# shellcheck disable=SC2086
timeout 900 podman run --rm --user 1000:1000 $P17_TEST_DEV_ARGS ${PODMAN_EXTRA_ARGS:-} \
  -v "$ROOT:/work:ro" -v "$SCRIPT_DIR/results/container:/work-out" \
  --entrypoint bash localhost/libvirtualinput-p17test:latest /work/tests/upstream/p17/container_test.sh 2>&1 | tee "$SCRIPT_DIR/results/container/run.log"
RC=${PIPESTATUS[0]}
echo "container rc=$RC"
exit $RC
