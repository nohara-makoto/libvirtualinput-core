#!/bin/bash
# Runner for the SDL2/SDL3 enumeration regression cases.
# Builds the test tool/DS5 probe, rebuilds the p17 image (SDL3 runtime),
# and runs the container cases with test-only UHID/uinput device access.
# The product runtime remains non-privileged.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
BWAY="${VINPUT_BUILD_WAYLAND_DIR:-$ROOT/build-wayland}"
OUT="${VINPUT_SDL_ENUM_OUT:-/tmp/p17-sdl-enum-results}"
mkdir -p "$OUT"
chmod 777 "$OUT" 2>/dev/null || true
LVH_INC="${LVH_INC:-}"
LVH_LIB="${LVH_LIB:-}"
if [ -z "$LVH_INC" ] || [ -z "$LVH_LIB" ]; then
  echo "ERROR: set LVH_INC and LVH_LIB to a libvirtualhid build/headers" >&2
  echo "       (e.g. /tmp/opencode/lvh-p11-repro/src/include and" >&2
  echo "        /tmp/opencode/lvh-p11-repro/build/src/libvirtualhid.a)" >&2
  exit 77
fi
[ -f "$LVH_LIB" ] && [ -d "$LVH_INC" ] || { echo "ERROR: LVH_LIB/LVH_INC not found" >&2; exit 77; }
[ -x "$BWAY/uhid_switch_producer" ] || { echo "ERROR: build-wayland/uhid_switch_producer missing; build the Wayland target" >&2; exit 77; }
[ -x "$ROOT/target/debug/vinputd" ] && [ -x "$ROOT/target/debug/vinputctl" ] || { echo "ERROR: cargo build --locked missing" >&2; exit 77; }

gcc -O2 -Wall $(pkg-config --cflags sdl2) "$ROOT/tests/tools/sdl_enum_test.c" \
  -o "$BUILD/sdl_enum_test" $(pkg-config --libs sdl2)
c++ -std=c++23 -O2 -I "$LVH_INC" "$ROOT/tests/tools/uhid_ps_probe.cpp" "$LVH_LIB" \
  $(pkg-config --libs glib-2.0 gobject-2.0) \
  -lpthread -ldl -lX11 -lXtst -levdev -o "$BUILD/uhid_ps_probe"

podman build -t localhost/libvirtualinput-p17test:latest "$HERE" \
  >"$OUT/image_build.log" 2>&1 || { tail -20 "$OUT/image_build.log" >&2; exit 1; }

P17_INPUT_GROUP="$(getent group input 2>/dev/null | cut -d: -f3)"
ARGS=(--rm --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges
      --device /dev/uhid --device /dev/uinput
      --tmpfs /tmp:rw,exec,size=1g
      -v "$ROOT:/work:ro" -v "$OUT:/out" --entrypoint /bin/bash)
[ -n "${P17_INPUT_GROUP:-}" ] && ARGS+=(--group-add "$P17_INPUT_GROUP")
echo "[sdl_enum] running container cases (OUT=$OUT)"
set +e
podman run "${ARGS[@]}" localhost/libvirtualinput-p17test:latest \
  /work/tests/upstream/p17/sdl_enum_container.sh 2>&1 | tee "$OUT/run.log"
RC=${PIPESTATUS[0]}
echo "[sdl_enum] rc=$RC"
exit "$RC"
