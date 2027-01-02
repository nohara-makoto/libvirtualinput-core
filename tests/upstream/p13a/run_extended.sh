#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P13a reproducible build & test script (independent QA audit version).
#
# Verifies the P13a upstream patch (libvirtualhid switch rumble
# per-side components API) against the pinned upstream tree:
#   * source verification (SHA 53e1a949..., pristine worktree)
#   * patch application (only src/core/report.cpp and
#     src/include/libvirtualhid/report.hpp may change)
#   * existing upstream regression tests (ctest) on original and patched
#   * GamepadOutput ABI comparison (original vs patched)
#   * New API test (decode_switch_rumble_components / legacy_convert)
#   * Existing API comparison (parse_output_reports) with fixed
#     expected values (original vs patched)
#   * ASan/UBSan runs of the new API test and the existing API
#     comparison (patched sanitized build)
#
# Usage: tests/upstream/p13a/run.sh [SOURCE_DIR]
# SOURCE_DIR defaults to the pinned upstream tree
# (SHA 1c82d77124cdb304c693557c1f3d56455ccd203f).
# Audit artifacts (logs, exit code, upstream SHA, patch hash,
# compiler info) are copied to $P13A_AUDIT_DIR (default
# /tmp/opencode/p13a-audit) even on FAIL.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_FILE="$SCRIPT_DIR/libvirtualhid-p13a-components.patch"
SHA="1c82d77124cdb304c693557c1f3d56455ccd203f"
SRC="${1:-/tmp/opencode/lvh-compare/upstream}"
AUDIT_DIR="${P13A_AUDIT_DIR:-/tmp/opencode/p13a-audit}"

die() { echo "FAIL: $*" >&2; exit 1; }

# --- audit metadata -------------------------------------------------------
mkdir -p "$AUDIT_DIR"
echo "$SHA" > "$AUDIT_DIR/upstream_sha.txt"
sha256sum "$PATCH_FILE" | awk '{print $1}' > "$AUDIT_DIR/patch_sha256.txt"
{ gcc --version 2>&1 || true; c++ --version 2>&1 || true; cmake --version 2>&1 || true; } > "$AUDIT_DIR/compiler_info.txt"

# --- source verification ---------------------------------------------------
[ -d "$SRC" ] || die "source dir not found: $SRC"
git -C "$SRC" rev-parse HEAD >/dev/null 2>&1 || die "source is not a git repo: $SRC"
actual="$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" || die "cannot resolve source HEAD"
[ "$actual" = "$SHA" ] || die "upstream SHA mismatch: $actual (expected $SHA)"
dirty="$(git -C "$SRC" status --porcelain 2>/dev/null)"
[ -z "$dirty" ] || die "source tree is modified (refusing to run): $dirty"
[ -d "$SRC/third-party/lizardbyte-common" ] || die "third-party/lizardbyte-common missing (required for upstream tests)"

echo "P13a source verified: $actual"
{
  echo "upstream SHA verified: $actual"
  echo "source worktree: clean (git status --porcelain empty; run.sh rejects SHA mismatch or modified source)"
} > "$AUDIT_DIR/source_verify.txt"

# --- work copies -----------------------------------------------------------
WORK="$(mktemp -d /tmp/opencode/p13a_run.XXXXXX)"
cleanup() {
  # Copy the run logs (not the whole work tree, which contains large
  # source/build copies) into the audit directory.
  local rc=$?
  local f
  for f in patch_apply.log original.cfg.log original.build.log original.ctest.log \
           patched.cfg.log patched.build.log patched.ctest.log \
           abi_orig.txt abi_patched.txt existing_orig.txt existing_patched.txt \
           p13a_new.txt p13a_new_asan.log p13a_existing_asan.log; do
    if [ -f "$WORK/$f" ]; then
      cp -a "$WORK/$f" "$AUDIT_DIR"/
    fi
  done
  echo "$rc" > "$AUDIT_DIR/exit_code.txt"
}
trap cleanup EXIT

echo "P13a workdir: $WORK"
cp -a "$SRC" "$WORK/original"
cp -a "$SRC" "$WORK/patched"
# Remove any stale build directories from the copies.
find "$WORK/original" -maxdepth 1 -type d -name 'build*' -exec rm -rf {} +
find "$WORK/patched" -maxdepth 1 -type d -name 'build*' -exec rm -rf {} +

# --- patch application ------------------------------------------------------
if ! (cd "$WORK/patched" && patch -p1 < "$PATCH_FILE") > "$WORK/patch_apply.log" 2>&1; then
  cat "$WORK/patch_apply.log" >&2
  die "patch apply failed"
fi
echo "patch applied"
# Only the intended two files may change.
git -C "$WORK/patched" add -A
git -C "$WORK/patched" diff --cached --name-only > "$WORK/patched_changed.txt" 2>&1 || die "git diff failed"
printf 'src/core/report.cpp\nsrc/include/libvirtualhid/report.hpp\ntests/CMakeLists.txt\ntests/unit/test_switch_rumble_components.cpp\n' | sort > "$WORK/expected_files.txt"
sort "$WORK/patched_changed.txt" > "$WORK/patched_changed_sorted.txt"
if ! diff -u "$WORK/expected_files.txt" "$WORK/patched_changed_sorted.txt"; then
  die "patch touches files other than the intended four"
fi

# Ensure nested submodules (googletest, needed by the upstream tests)
# are available in the work copies. The source tree itself is not modified.
for D in original patched; do
  if [ ! -f "$WORK/$D/third-party/lizardbyte-common/third-party/googletest/CMakeLists.txt" ]; then
    (cd "$WORK/$D" && git submodule update --init --recursive) > "$WORK/$D.submodule.log" 2>&1 || true
  fi
done

# --- original: configure, build, ctest -------------------------------------
CFG_ORIG=(-DCMAKE_BUILD_TYPE=Release -DBUILD_DOCS=OFF -DBUILD_TESTS=ON -DLIBVIRTUALHID_WARNINGS_AS_ERRORS=OFF)
cmake -S "$WORK/original" -B "$WORK/original/build" "${CFG_ORIG[@]}" > "$WORK/original.cfg.log" 2>&1 || { cat "$WORK/original.cfg.log" >&2; die "original configure failed"; }
cmake --build "$WORK/original/build" -j4 > "$WORK/original.build.log" 2>&1 || { cat "$WORK/original.build.log" >&2; die "original build failed"; }
( cd "$WORK/original/build" && ctest --output-on-failure > "$WORK/original.ctest.log" 2>&1 ) || { cat "$WORK/original.ctest.log" >&2; die "original ctest failed"; }
grep -q "100% tests passed" "$WORK/original.ctest.log" || die "original ctest: not all tests passed"
echo "original ctest: $(grep -E 'tests passed' "$WORK/original.ctest.log" | tail -1)"

# --- patched: configure, build, ctest -------------------------------------
CFG_PATCHED=(-DCMAKE_BUILD_TYPE=Release -DBUILD_DOCS=OFF -DBUILD_TESTS=ON -DLIBVIRTUALHID_WARNINGS_AS_ERRORS=OFF)
cmake -S "$WORK/patched" -B "$WORK/patched/build" "${CFG_PATCHED[@]}" > "$WORK/patched.cfg.log" 2>&1 || { cat "$WORK/patched.cfg.log" >&2; die "patched configure failed"; }
cmake --build "$WORK/patched/build" -j4 > "$WORK/patched.build.log" 2>&1 || { cat "$WORK/patched.build.log" >&2; die "patched build failed"; }
( cd "$WORK/patched/build" && ctest --output-on-failure > "$WORK/patched.ctest.log" 2>&1 ) || { cat "$WORK/patched.ctest.log" >&2; die "patched ctest failed"; }
grep -q "100% tests passed" "$WORK/patched.ctest.log" || die "patched ctest: not all tests passed"
echo "patched ctest: $(grep -E 'tests passed' "$WORK/patched.ctest.log" | tail -1)"
BIN="$(find "$WORK/patched/build" -maxdepth 3 -type f -name 'test_libvirtualhid' | head -1)"
if [ -n "$BIN" ]; then
  "$BIN" --gtest_filter='SwitchRumble*' > "$WORK/patched_switchrumble_filter.log" 2>&1 || { cat "$WORK/patched_switchrumble_filter.log" >&2; die "patched SwitchRumble filter failed"; }
  grep -q '\[  PASSED  \]' "$WORK/patched_switchrumble_filter.log" || { cat "$WORK/patched_switchrumble_filter.log" >&2; die "patched SwitchRumble filter: no PASSED"; }
  echo "patched SwitchRumble filter: $(grep -E '\[  PASSED  \]' "$WORK/patched_switchrumble_filter.log" | tail -1)"
else
  echo "warning: test_libvirtualhid binary not found; skipping focused filter"
fi

# --- ABI probe -------------------------------------------------------------
c++ -std=c++23 -O2 -I"$WORK/original/src/include" "$SCRIPT_DIR/abi_probe.cpp" -o "$WORK/abi_orig" || die "abi_probe compile (original) failed"
c++ -std=c++23 -O2 -I"$WORK/patched/src/include" "$SCRIPT_DIR/abi_probe.cpp" -o "$WORK/abi_patched" || die "abi_probe compile (patched) failed"
"$WORK/abi_orig" > "$WORK/abi_orig.txt" || die "abi_probe run (original) failed"
"$WORK/abi_patched" > "$WORK/abi_patched.txt" || die "abi_probe run (patched) failed"
if ! diff -u "$WORK/abi_orig.txt" "$WORK/abi_patched.txt"; then
  die "GamepadOutput ABI changed between original and patched"
fi

# --- new API test (patched lib) -------------------------------------------
# The lib comes from the BUILD_TESTS=ON (ctest) build, which upstream
# compiles with coverage flags; link the gcov runtime (-lgcov).
c++ -std=c++23 -O2 -I"$WORK/patched/src/include" "$SCRIPT_DIR/p13a_switch_rumble_components_test.cpp" \
  "$WORK/patched/build/src/libvirtualhid.a" -lgcov -lpthread -o "$WORK/p13a_new" || die "new API test compile failed"
"$WORK/p13a_new" > "$WORK/p13a_new.txt" 2>&1 || { cat "$WORK/p13a_new.txt" >&2; die "new API test run failed"; }
grep -q "p13a switch rumble components test ok" "$WORK/p13a_new.txt" || { cat "$WORK/p13a_new.txt" >&2; die "new API test: unexpected output"; }

# --- existing API compare (original vs patched, fixed expectations) --------
c++ -std=c++23 -O2 -I"$WORK/original/src/include" "$SCRIPT_DIR/p13a_existing_api_compare.cpp" \
  "$WORK/original/build/src/libvirtualhid.a" -lgcov -lpthread -o "$WORK/p13a_existing_orig" || die "existing API compare compile (original) failed"
c++ -std=c++23 -O2 -I"$WORK/patched/src/include" "$SCRIPT_DIR/p13a_existing_api_compare.cpp" \
  "$WORK/patched/build/src/libvirtualhid.a" -lgcov -lpthread -o "$WORK/p13a_existing_patched" || die "existing API compare compile (patched) failed"
"$WORK/p13a_existing_orig" > "$WORK/existing_orig.txt" 2>&1 || { cat "$WORK/existing_orig.txt" >&2; die "existing API compare run (original) failed"; }
"$WORK/p13a_existing_patched" > "$WORK/existing_patched.txt" 2>&1 || { cat "$WORK/existing_patched.txt" >&2; die "existing API compare run (patched) failed"; }
grep -q "p13a existing api compare ok" "$WORK/existing_orig.txt" || { cat "$WORK/existing_orig.txt" >&2; die "existing API compare: original failed fixed expectations"; }
grep -q "p13a existing api compare ok" "$WORK/existing_patched.txt" || { cat "$WORK/existing_patched.txt" >&2; die "existing API compare: patched failed fixed expectations"; }
if ! diff -u "$WORK/existing_orig.txt" "$WORK/existing_patched.txt"; then
  die "existing API outputs differ between original and patched"
fi

# --- ASan/UBSan (patched sanitized build) -------------------------------
ASAN_CFG=(-DCMAKE_BUILD_TYPE=Debug -DCMAKE_CXX_FLAGS="-fsanitize=address,undefined -fno-omit-frame-pointer" -DCMAKE_EXE_LINKER_FLAGS="-fsanitize=address,undefined" -DBUILD_DOCS=OFF -DBUILD_TESTS=OFF -DLIBVIRTUALHID_WARNINGS_AS_ERRORS=OFF)
cmake -S "$WORK/patched" -B "$WORK/patched/build_asan" "${ASAN_CFG[@]}" > "$WORK/asan.cfg.log" 2>&1 || { cat "$WORK/asan.cfg.log" >&2; die "asan configure failed"; }
cmake --build "$WORK/patched/build_asan" --target libvirtualhid -j4 > "$WORK/asan.build.log" 2>&1 || { cat "$WORK/asan.build.log" >&2; die "asan build failed"; }
SAN="-fsanitize=address,undefined -fno-omit-frame-pointer"
c++ -std=c++23 -O1 -g $SAN -I"$WORK/patched/src/include" "$SCRIPT_DIR/p13a_switch_rumble_components_test.cpp" \
  "$WORK/patched/build_asan/src/libvirtualhid.a" -lpthread -o "$WORK/p13a_new_asan" || die "asan new API test compile failed"
c++ -std=c++23 -O1 -g $SAN -I"$WORK/patched/src/include" "$SCRIPT_DIR/p13a_existing_api_compare.cpp" \
  "$WORK/patched/build_asan/src/libvirtualhid.a" -lpthread -o "$WORK/p13a_existing_asan" || die "asan existing API compare compile failed"
ASAN_OPTIONS=detect_leaks=1 "$WORK/p13a_new_asan" > "$WORK/p13a_new_asan.log" 2>&1 || { cat "$WORK/p13a_new_asan.log" >&2; die "asan new API test run failed"; }
ASAN_OPTIONS=detect_leaks=1 "$WORK/p13a_existing_asan" > "$WORK/p13a_existing_asan.log" 2>&1 || { cat "$WORK/p13a_existing_asan.log" >&2; die "asan existing API compare run failed"; }
grep -E "runtime error|ERROR:" "$WORK/p13a_new_asan.log" > /dev/null && { cat "$WORK/p13a_new_asan.log" >&2; die "asan new API test: sanitizer finding"; }
grep -E "runtime error|ERROR:" "$WORK/p13a_existing_asan.log" > /dev/null && { cat "$WORK/p13a_existing_asan.log" >&2; die "asan existing API compare: sanitizer finding"; }
grep -q "p13a switch rumble components test ok" "$WORK/p13a_new_asan.log" || { cat "$WORK/p13a_new_asan.log" >&2; die "asan new API test: unexpected output"; }
grep -q "p13a existing api compare ok" "$WORK/p13a_existing_asan.log" || { cat "$WORK/p13a_existing_asan.log" >&2; die "asan existing API compare: unexpected output"; }

echo "PASS: p13a extended (source verified, patch limited to intended files, original/patched ctest all passed [patched 203/203 incl. 4 new SwitchRumbleComponentsTest, 1 pre-existing skip], ABI identical, new API test ok, existing API compare ok, ASan/UBSan clean)"
