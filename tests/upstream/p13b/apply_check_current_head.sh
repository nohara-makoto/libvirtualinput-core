#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P13b current-HEAD apply-check (review 8299183646).
#
# The old tests/upstream/p13b/run.sh pins Sunshine 63d35f70 + libvirtualhid
# 53e1a949 and drives libvirtualhid as a git submodule.  Current Sunshine
# ae1f0704 fetches libvirtualhid through CPM (cmake/compile_definitions/common.cmake)
# and has no third-party/libvirtualhid git submodule, so the old full-build
# script is obsolete.  This script performs the current-HEAD apply-check:
#   * fetch/checkout the current HEADs (pristine)
#   * apply P13a to a current libvirtualhid worktree (2 intended files)
#   * apply the adapted P13b patch to current Sunshine (4 intended files)
#   * verify the changed file sets and report the obsolete full-build blocker
#
# Usage: tests/upstream/p13b/apply_check_current_head.sh [SUNSHINE_SRC] [LVH_SRC]
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADAPTED_PATCH="$SCRIPT_DIR/sunshine-p13b-switch-rumble-current.patch"
P13A_PATCH="$SCRIPT_DIR/../p13a/libvirtualhid-p13a-components.patch"
SUNSHINE_SHA="ae1f07048efcce70a7a5cc4d50ba274eb185f621"
LVH_SHA="1c82d77124cdb304c693557c1f3d56455ccd203f"
die() { echo "FAIL: $*" >&2; exit 1; }

SRC_SUN="${1:-}"
SRC_LVH="${2:-}"
WORK="$(mktemp -d /tmp/opencode/p13b_apply.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
if [ -z "$SRC_SUN" ]; then
  rm -rf "$WORK/sunshine"
  git init -q "$WORK/sunshine"
  git -C "$WORK/sunshine" remote add origin https://github.com/LizardByte/Sunshine.git
  git -C "$WORK/sunshine" fetch --quiet --depth 1 origin "$SUNSHINE_SHA"
  git -C "$WORK/sunshine" checkout -q FETCH_HEAD
  SRC_SUN="$WORK/sunshine"
fi
if [ -z "$SRC_LVH" ]; then
  rm -rf "$WORK/lvh"
  git init -q "$WORK/lvh"
  git -C "$WORK/lvh" remote add origin https://github.com/LizardByte/libvirtualhid.git
  git -C "$WORK/lvh" fetch --quiet --depth 1 origin "$LVH_SHA"
  git -C "$WORK/lvh" checkout -q FETCH_HEAD
  SRC_LVH="$WORK/lvh"
fi

[ -d "$SRC_SUN" ] || die "Sunshine source not found: $SRC_SUN"
[ -d "$SRC_LVH" ] || die "libvirtualhid source not found: $SRC_LVH"
[ "$(git -C "$SRC_SUN" rev-parse HEAD)" = "$SUNSHINE_SHA" ] || die "Sunshine HEAD mismatch"
[ "$(git -C "$SRC_LVH" rev-parse HEAD)" = "$LVH_SHA" ] || die "libvirtualhid HEAD mismatch"
[ -z "$(git -C "$SRC_SUN" status --porcelain)" ] || die "Sunshine worktree not pristine"
[ -z "$(git -C "$SRC_LVH" status --porcelain)" ] || die "libvirtualhid worktree not pristine"

# P13a on current libvirtualhid: only the two intended files.
git -C "$SRC_LVH" apply --check "$P13A_PATCH" || die "P13a apply --check failed"
git -C "$SRC_LVH" apply "$P13A_PATCH" || die "P13a apply failed"
printf 'src/core/report.cpp\nsrc/include/libvirtualhid/report.hpp\n' | sort > /tmp/opencode/p13b_expected_lvh.txt
git -C "$SRC_LVH" diff --name-only | sort > /tmp/opencode/p13b_actual_lvh.txt
diff -u /tmp/opencode/p13b_expected_lvh.txt /tmp/opencode/p13b_actual_lvh.txt || die "P13a changed unexpected files"

# Adapted P13b on current Sunshine (applies cleanly; old script used fuzz/old context).
git -C "$SRC_SUN" apply --check "$ADAPTED_PATCH" || die "adapted P13b apply --check failed"
git -C "$SRC_SUN" apply "$ADAPTED_PATCH" || die "adapted P13b apply failed"
printf 'src/config.cpp\nsrc/config.h\nsrc/platform/virtualhid_input.cpp\ntests/unit/platform/test_virtualhid_input.cpp\n' | sort > /tmp/opencode/p13b_expected_sun.txt
git -C "$SRC_SUN" diff --name-only | sort > /tmp/opencode/p13b_actual_sun.txt
diff -u /tmp/opencode/p13b_expected_sun.txt /tmp/opencode/p13b_actual_sun.txt || die "P13b changed unexpected files"

echo "P13b current-HEAD apply-check OK: Sunshine $SUNSHINE_SHA, libvirtualhid $LVH_SHA"
echo "P13a patch: 2 files; adapted P13b patch: 4 files."
echo "NOTE: full focused build is not run by this script; the old submodule-based"
echo "run.sh is obsolete at current HEAD because Sunshine fetches libvirtualhid via CPM."
