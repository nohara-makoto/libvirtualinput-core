#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P10 Stage 3f: build the UNMODIFIED libvirtualhid pinned commit and its
# gamepad_adapter example.  No patches are applied to upstream.
#
# Upstream: https://github.com/LizardByte/libvirtualhid
# Commit:   70f98435ba1381d397507d7bfe7497413c3dc3a6 (PR #114 merge)
# License:  MIT / LizardByte SAL (mixed); see upstream LICENSE.  This script
#           only builds the upstream tree; it does not vendor or relicense it.
#
# Usage: build_libvirtualhid.sh [DEST_DIR]
# Prints the path to the built gamepad_adapter binary on success.
set -euo pipefail
SHA="70f98435ba1381d397507d7bfe7497413c3dc3a6"
DEST="${1:-${TMPDIR:-/tmp}/vinput-lvh}"
ADAPTER="$DEST/build/examples/gamepad_adapter"
if [ -x "$ADAPTER" ]; then
    # Reuse only if the cached tree is the pinned commit and clean.
    if [ -d "$DEST/.git" ] && [ "$(git -C "$DEST" rev-parse HEAD 2>/dev/null)" = "$SHA" ] \
       && [ -z "$(git -C "$DEST" status --porcelain 2>/dev/null)" ]; then
        echo "$ADAPTER"; exit 0
    fi
    echo "cached adapter $DEST is not the pinned clean commit; rebuilding" >&2
fi
rm -rf "$DEST"
git clone --quiet https://github.com/LizardByte/libvirtualhid.git "$DEST"
cd "$DEST"
git fetch --quiet origin "$SHA"
git checkout --quiet "$SHA"
git submodule update --init --recursive --depth 1
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=ON \
  -DLIBVIRTUALHID_BUILD_TOOLS=OFF -DLIBVIRTUALHID_ENABLE_XTEST=OFF
cmake --build build --target gamepad_adapter -j"$(nproc)"
echo "$ADAPTER"