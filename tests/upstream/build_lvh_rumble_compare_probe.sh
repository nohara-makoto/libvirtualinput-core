#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11 audit: rebuild lvh_rumble_compare_probe from the pinned upstream
# libvirtualhid SHA (53e1a949) without modifying upstream.
#
# Usage: build_lvh_rumble_compare_probe.sh [DEST_DIR]
# Prints the path to the built probe binary on success.
set -euo pipefail

SHA="53e1a949fc0784af716b782ddfa6c647cafd1f05"
DEST="${1:-${TMPDIR:-/tmp}/vinput-lvh-probe}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PROBE_SRC="$ROOT/tests/upstream/lvh_rumble_compare_probe.cpp"
UP="$DEST/upstream"
PROBE="$DEST/build/lvh_rumble_compare_probe"

if [ -x "$PROBE" ]; then
    # Validate the cache: upstream SHA, clean source tree, and
    # probe source hash.
    cache_ok=1
    [ "$(git -C "$UP" rev-parse HEAD 2>/dev/null)" = "$SHA" ] || cache_ok=0
    [ -z "$(git -C "$UP" status --porcelain 2>/dev/null)" ] || cache_ok=0
    stamp="$DEST/probe_src.sha256"
    if [ ! -f "$stamp" ]; then
        # A missing stamp invalidates the cache.
        cache_ok=0
    else
        cur="$(sha256sum "$PROBE_SRC" 2>/dev/null | cut -d' ' -f1)"
        [ "$cur" = "$(cat "$stamp")" ] || cache_ok=0
    fi
    if [ "$cache_ok" != 1 ]; then
        echo "cached probe at $PROBE is invalid (upstream SHA mismatch, dirty source tree, or probe source changed); rebuilding" >&2
    else
        echo "$PROBE"; exit 0
    fi
fi
rm -rf "$DEST"
git clone --quiet https://github.com/LizardByte/libvirtualhid.git "$UP"
cd "$UP"
git fetch --quiet origin "$SHA"
git checkout --quiet "$SHA"
git submodule update --init --quiet
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=OFF \
  -DLIBVIRTUALHID_BUILD_TOOLS=OFF -DLIBVIRTUALHID_ENABLE_XTEST=OFF \
  -DLIBVIRTUALHID_WARNINGS_AS_ERRORS=OFF
cmake --build build --target libvirtualhid -j"$(nproc)"
mkdir -p "$DEST/build"
LIBS="$(pkg-config --libs libevdev 2>/dev/null || echo -levdev)"
c++ -std=c++23 -O2 "$PROBE_SRC" \
  -I "$UP/src/include" "$UP/build/src/libvirtualhid.a" \
  -lpthread $LIBS -o "$PROBE"
sha256sum "$PROBE_SRC" | cut -d' ' -f1 > "$DEST/probe_src.sha256"
echo "$PROBE"
