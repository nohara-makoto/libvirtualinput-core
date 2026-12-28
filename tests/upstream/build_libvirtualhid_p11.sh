#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P11: build the UNMODIFIED libvirtualhid pinned commit (53e1a949) so
# the P11 upstream comparison adapter (probe) can be reproduced.
# No patches are applied to upstream.
#
# Upstream: https://github.com/LizardByte/libvirtualhid
# Commit:   53e1a949fc0784af716b782ddfa6c647cafd1f05
# License:  MIT / LizardByte SAL (mixed); see upstream LICENSE.
#
# Usage: build_libvirtualhid_p11.sh [DEST_DIR]
# Prints the path to the built gamepad_adapter binary on success.
set -euo pipefail

SHA="53e1a949fc0784af716b782ddfa6c647cafd1f05"
DEST="${1:-${TMPDIR:-/tmp}/vinput-lvh-p11}"
ADAPTER="$DEST/build/examples/gamepad_adapter"
if [ -x "$ADAPTER" ]; then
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
# 53e1a949 fails to build with GCC14 -Werror=unused-parameter;
# build without -Werror (upstream sources are not modified).
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF -DBUILD_EXAMPLES=ON \
  -DLIBVIRTUALHID_BUILD_TOOLS=OFF -DLIBVIRTUALHID_ENABLE_XTEST=OFF \
  -DLIBVIRTUALHID_WARNINGS_AS_ERRORS=OFF
cmake --build build --target gamepad_adapter -j"$(nproc)"
echo "$ADAPTER"
