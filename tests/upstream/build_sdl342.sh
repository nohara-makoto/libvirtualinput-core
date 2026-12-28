#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3d: build a FIXED SDL3.4.2 (for the CorrectSensorData branch).
# Upstream: https://github.com/libsdl-org/SDL tag release-3.4.2 (zlib license).
# Prints the build dir on success.
set -euo pipefail
VER="3.4.2"
DEST="${1:-${TMPDIR:-/tmp}/vinput-sdl342}"
LIB="$DEST/build/libSDL3.so.0.4.2"
if [ -f "$LIB" ]; then echo "$DEST"; exit 0; fi
rm -rf "$DEST"; mkdir -p "$DEST"
curl -sL "https://github.com/libsdl-org/SDL/archive/refs/tags/release-${VER}.tar.gz" -o "$DEST/sdl.tar.gz"
tar xzf "$DEST/sdl.tar.gz" -C "$DEST"
SRC="$DEST/SDL-release-${VER}"
cmake -S "$SRC" -B "$SRC/build" -DCMAKE_BUILD_TYPE=Release -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF -DSDL_SHARED=ON -DSDL_STATIC=OFF
cmake --build "$SRC/build" -j"$(nproc)"
echo "$SRC"