#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P13b reproducible build & test script (independent QA audit version).
#
# Verifies the P13b Sunshine patch (Switch Pro rumble evdev-compat mode):
#   * source verification (Sunshine 63d35f7..., libvirtualhid 53e1a949...,
#     pristine worktrees)
#   * P13a patch applied to the Sunshine libvirtualhid submodule
#     (only src/core/report.cpp and src/include/libvirtualhid/report.hpp)
#   * Sunshine patch applied (only config.h/config.cpp,
#     virtualhid_input.cpp, test_virtualhid_input.cpp)
#   * build test_sunshine + sunshine executable
#   * VirtualHid/SwitchRumble unit tests (actual Sunshine code + feedback
#     queue, fake libvirtualhid backend)
#   * full test_sunshine suite, judged strictly by judge_full_suite.py
#     (only the 3 allow-listed env-dependent suite-setup failures are
#     tolerated and recorded as PASS_WITH_ALLOWED_ENV_SUITE_FAILURES;
#     see judge_full_suite.py and its self-tests)
#
# Usage: tests/upstream/p13b/run.sh [SUNSHINE_SRC_DIR]
# Without an argument, Sunshine is cloned from GitHub into the work dir.
# Audit artifacts are saved to $P13B_AUDIT_DIR (default
# /tmp/opencode/p13b-audit), including on FAIL (work dir is kept then).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUNSHINE_PATCH="$SCRIPT_DIR/sunshine-p13b-switch-rumble.patch"
P13A_PATCH="$SCRIPT_DIR/../p13a/libvirtualhid-p13a-components.patch"
SUNSHINE_SHA="63d35f702ee9e362e43263742981836ec0710384"
LVH_SHA="53e1a949fc0784af716b782ddfa6c647cafd1f05"
# Fresh audit dir per run (no recursive deletion of a user-supplied path).
if [ -n "${P13B_AUDIT_DIR:-}" ]; then
  AUDIT_DIR="$P13B_AUDIT_DIR"
else
  AUDIT_DIR="$(mktemp -d /tmp/opencode/p13b-audit.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create audit dir under /tmp/opencode" >&2; exit 1; }
fi
PASS=0

die() { echo "FAIL: $*" >&2; PASS=0; }

# The work area lives under /tmp/opencode; create it if missing and fail
# loudly if the work dir cannot be created. The audit dir is reset so no
# stale results from a previous run can be mixed into this run's evidence.
mkdir -p /tmp/opencode 2>/dev/null || { echo "FAIL: cannot create /tmp/opencode" >&2; exit 1; }
WORK="$(mktemp -d /tmp/opencode/p13b_run.XXXXXX 2>/dev/null)" || { echo "FAIL: cannot create work dir under /tmp/opencode" >&2; exit 1; }
[ -d "$WORK" ] || { echo "FAIL: work dir $WORK was not created" >&2; exit 1; }
case "$AUDIT_DIR" in
  /tmp/opencode/*) ;;
  *) echo "FAIL: AUDIT_DIR must be under /tmp/opencode: $AUDIT_DIR" >&2; exit 1 ;;
esac
mkdir -p "$AUDIT_DIR" || { echo "FAIL: cannot create audit dir $AUDIT_DIR" >&2; exit 1; }
if [ -n "$(ls -A "$AUDIT_DIR" 2>/dev/null)" ]; then
  echo "FAIL: audit dir $AUDIT_DIR is not new/empty (refusing to reuse or delete it)" >&2; exit 1
fi

{ gcc --version && c++ --version && cmake --version; } > "$AUDIT_DIR/compiler_info.txt" 2>&1 || { die "compiler_info capture failed"; exit 1; }
sha256sum "$SUNSHINE_PATCH" | awk '{print $1}' > "$AUDIT_DIR/sunshine_patch_sha256.txt" || { die "sunshine patch hash failed"; exit 1; }
sha256sum "$P13A_PATCH" | awk '{print $1}' > "$AUDIT_DIR/p13a_patch_sha256.txt" || { die "P13a patch hash failed"; exit 1; }
echo "$SUNSHINE_SHA" > "$AUDIT_DIR/sunshine_sha.txt" || { die "writing sunshine_sha.txt failed"; exit 1; }
echo "$LVH_SHA" > "$AUDIT_DIR/libvirtualhid_sha.txt" || { die "writing libvirtualhid_sha.txt failed"; exit 1; }

cleanup() {
  trap - EXIT
  local rc=$?
  local copy_fail=0
  local f
  for f in configure.log build_tests.log build_sunshine.log \
           switchrumble_tests.log virtualhid_tests.log full_suite.log \
           full_suite_verdict.txt judge_selftests.log \
           deps_prepare.log patch_sunshine.log patch_lvh.log \
           submodule_init.log lvh_changed.txt sun_changed.txt; do
    if [ -f "$WORK/$f" ]; then
      cp -a "$WORK/$f" "$AUDIT_DIR"/ 2>/dev/null || copy_fail=1
    fi
  done
  if [ "$copy_fail" -ne 0 ]; then
    echo "FAIL: evidence copy to $AUDIT_DIR failed" >&2
    if [ "$PASS" = 1 ]; then
      echo "1" > "$AUDIT_DIR/exit_code.txt" 2>/dev/null || true
      exit 1
    fi
  fi
  echo "$rc" > "$AUDIT_DIR/exit_code.txt"
  if [ "$PASS" = 1 ]; then
    rm -rf "$WORK"
  else
    echo "work dir kept for diagnosis: $WORK" >&2
  fi
}
trap cleanup EXIT

# --- source tree ----------------------------------------------------------
if [ $# -ge 1 ]; then
  SRC="$1"
  [ -d "$SRC" ] || { die "source dir not found: $SRC"; exit 1; }
  git clone --quiet "$SRC" "$WORK/sunshine" || { die "local clone failed"; exit 1; }
  (cd "$WORK/sunshine" && git checkout --quiet "$SUNSHINE_SHA") || { die "checkout failed"; exit 1; }
else
  git clone --quiet https://github.com/LizardByte/Sunshine.git "$WORK/sunshine" \
    || { die "clone failed"; exit 1; }
  (cd "$WORK/sunshine" && git fetch --quiet origin "$SUNSHINE_SHA" && git checkout --quiet "$SUNSHINE_SHA") \
    || { die "checkout failed"; exit 1; }
fi
SUN="$WORK/sunshine"

verify_clean_sha() {
  local dir="$1" expect="$2" label="$3"
  local actual dirty
  actual="$(git -C "$dir" rev-parse HEAD 2>/dev/null)" || { die "$label is not a git repo: $dir"; return 1; }
  [ "$actual" = "$expect" ] || { die "$label SHA mismatch: $actual (expected $expect)"; return 1; }
  dirty="$(git -C "$dir" status --porcelain 2>/dev/null)" || { die "$label git status failed (cannot confirm pristine tree)"; return 1; }
  [ -z "$dirty" ] || { die "$label tree is modified (refusing to run): $dirty"; return 1; }
  return 0
}

verify_clean_sha "$SUN" "$SUNSHINE_SHA" "Sunshine" || exit 1

# --- submodules -----------------------------------------------------------
(cd "$SUN" && git submodule update --init --depth 1 \
  third-party/build-deps third-party/Simple-Web-Server third-party/libdisplaydevice \
  third-party/glad third-party/wayland-protocols third-party/wlr-protocols \
  third-party/plasma-wayland-protocols third-party/libvirtualhid \
  third-party/lizardbyte-common third-party/moonlight-common-c) \
  > "$WORK/submodule_init.log" 2>&1 || { die "submodule init failed"; exit 1; }
(cd "$SUN/third-party/moonlight-common-c" && git submodule update --init --depth 1) >> "$WORK/submodule_init.log" 2>&1 || true
(cd "$SUN/third-party/lizardbyte-common" && git submodule update --init --depth 1 third-party/googletest) >> "$WORK/submodule_init.log" 2>&1 || true
(cd "$SUN/third-party/libvirtualhid" && git submodule update --init --depth 1 third-party/lizardbyte-common) >> "$WORK/submodule_init.log" 2>&1 || true
(cd "$SUN/third-party/libvirtualhid/third-party/lizardbyte-common" && git submodule update --init --depth 1 third-party/googletest) >> "$WORK/submodule_init.log" 2>&1 || true

verify_clean_sha "$SUN/third-party/libvirtualhid" "$LVH_SHA" "libvirtualhid submodule" || exit 1
echo "P13b sources verified: Sunshine $SUNSHINE_SHA, libvirtualhid $LVH_SHA"

# Verify that a tree differs from its pinned HEAD in exactly the expected
# paths: tracked diff and full porcelain status (covers untracked and
# deleted files) must both equal the expected set, and git commands
# themselves must succeed.
check_changed_files() {
  local dir="$1" expected_file="$2" actual_file="$3" status_file="$4" label="$5"
  git -C "$dir" diff --name-only > "$actual_file.raw" 2>/dev/null || { die "$label: git diff failed"; return 1; }
  sort "$actual_file.raw" > "$actual_file"
  git -C "$dir" status --porcelain > "$status_file.raw" 2>/dev/null || { die "$label: git status failed"; return 1; }
  # Porcelain format: XY<space>path (renames: old -> new); keep the path part.
  sed -e 's/^...//' -e 's/.* -> //' "$status_file.raw" | sort > "$status_file"
  if ! diff -u "$expected_file" "$actual_file"; then
    die "$label: tracked diff differs from the expected file set"; return 1
  fi
  if ! diff -u "$expected_file" "$status_file"; then
    die "$label: git status differs from the expected file set (untracked/deleted/unexpected changes)"; return 1
  fi
  return 0
}

# Remove stale build dirs from the copy (never touch the source tree).
find "$SUN" -maxdepth 1 -type d -name 'build*' -exec rm -rf {} +

# --- local build dependencies (only if system dev files are missing) -----
export PKG_CONFIG_PATH="${PKG_CONFIG_PATH:-}"
export CPATH=""
export LIBRARY_PATH=""
prepare_local_deps() {
  if pkg-config --exists libcurl miniupnpc 2>/dev/null && [ -f /usr/include/va/va.h ]; then
    return 0
  fi
  local deps="$WORK/deps" debs="$WORK/debs"
  mkdir -p "$deps" "$debs"
  (cd "$debs" && apt-get download \
    libcurl4-openssl-dev libminiupnpc-dev libidn2-dev libkrb5-dev krb5-multidev \
    libpsl-dev libssh2-1-dev librtmp-dev libnghttp2-dev libnghttp3-dev libssl-dev \
    libgnutls28-dev nettle-dev libtasn1-6-dev libp11-kit-dev libva-dev libnuma-dev) \
    > "$WORK/deps_prepare.log" 2>&1 || { die "apt-get download of dev packages failed (see deps_prepare.log)"; return 1; }
  local d
  for d in "$debs"/*.deb; do dpkg-deb -x "$d" "$deps" || true; done
  find "$deps" -name '*.pc' -type f -exec sed -i 's|^prefix=/usr$|prefix='"$deps"'/usr|' {} + 2>/dev/null || true
  rm -f "$deps"/usr/lib/x86_64-linux-gnu/*.a
  # Point dangling .so symlinks at the system runtime libraries.
  local l tgt base
  for l in "$deps"/usr/lib/x86_64-linux-gnu/*.so; do
    [ -L "$l" ] && [ ! -e "$l" ] || continue
    base="$(basename "$(readlink "$l")")"
    tgt="/usr/lib/x86_64-linux-gnu/$base"
    [ -e "$tgt" ] && ln -sf "$tgt" "$l"
  done
  export PKG_CONFIG_PATH="$deps/usr/lib/x86_64-linux-gnu/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export CPATH="$deps/usr/include:$deps/usr/include/x86_64-linux-gnu"
  export LIBRARY_PATH="$deps/usr/lib/x86_64-linux-gnu"
  return 0
}
prepare_local_deps || exit 1

# npm is only needed to configure the web-ui target; the test build does
# not use it. Provide a stub when absent so configure can proceed.
if ! command -v npm >/dev/null 2>&1; then
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\necho "stub npm (test-only build)" >&2\nexit 0\n' > "$WORK/bin/npm"
  chmod +x "$WORK/bin/npm"
  export PATH="$WORK/bin:$PATH"
fi

# --- P13a patch on the libvirtualhid submodule ---------------------------
if ! (cd "$SUN/third-party/libvirtualhid" && patch -p1 < "$P13A_PATCH") > "$WORK/patch_lvh.log" 2>&1; then
  cat "$WORK/patch_lvh.log" >&2; die "P13a patch apply failed"; exit 1
fi
printf 'src/core/report.cpp\nsrc/include/libvirtualhid/report.hpp\n' > "$WORK/lvh_expected.txt"
check_changed_files "$SUN/third-party/libvirtualhid" "$WORK/lvh_expected.txt" "$WORK/lvh_changed.txt" "$WORK/lvh_status.txt" "libvirtualhid submodule" || exit 1
lvh_head_now="$(git -C "$SUN/third-party/libvirtualhid" rev-parse HEAD 2>/dev/null)" || { die "libvirtualhid HEAD resolution failed after patch"; exit 1; }
[ "$lvh_head_now" = "$LVH_SHA" ] || { die "libvirtualhid HEAD moved by patch: $lvh_head_now"; exit 1; }

# --- Sunshine patch -------------------------------------------------------
if ! (cd "$SUN" && patch -p1 < "$SUNSHINE_PATCH") > "$WORK/patch_sunshine.log" 2>&1; then
  cat "$WORK/patch_sunshine.log" >&2; die "Sunshine patch apply failed"; exit 1
fi
printf 'src/config.cpp\nsrc/config.h\nsrc/platform/virtualhid_input.cpp\ntests/unit/platform/test_virtualhid_input.cpp\nthird-party/libvirtualhid\n' | sort > "$WORK/sun_expected.txt"
check_changed_files "$SUN" "$WORK/sun_expected.txt" "$WORK/sun_changed.txt" "$WORK/sun_status.txt" "Sunshine" || exit 1

# --- configure & build ----------------------------------------------------
cmake -S "$SUN" -B "$SUN/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_DOCS=OFF \
  -DBUILD_TESTS=ON -DSUNSHINE_ENABLE_TRAY=OFF -DSUNSHINE_ENABLE_CUDA=OFF \
  -DCUDA_FAIL_ON_MISSING=OFF -DSUNSHINE_ENABLE_VAAPI=OFF \
  -DSUNSHINE_ENABLE_VULKAN=OFF -DSUNSHINE_ENABLE_X11=OFF \
  -DSUNSHINE_ENABLE_WAYLAND=OFF -DSUNSHINE_ENABLE_KWIN=OFF \
  -DSUNSHINE_ENABLE_PORTAL=OFF > "$WORK/configure.log" 2>&1 \
  || { cat "$WORK/configure.log" >&2; die "configure failed"; exit 1; }

cmake --build "$SUN/build" --target test_sunshine -j4 > "$WORK/build_tests.log" 2>&1 \
  || { cat "$WORK/build_tests.log" >&2; die "test_sunshine build failed"; exit 1; }
cmake --build "$SUN/build" --target sunshine -j4 > "$WORK/build_sunshine.log" 2>&1 \
  || { cat "$WORK/build_sunshine.log" >&2; die "sunshine build failed"; exit 1; }

# --- tests ----------------------------------------------------------------
(cd "$WORK" && "$SUN/build/tests/test_sunshine" --gtest_filter='*SwitchRumble*') > "$WORK/switchrumble_tests.log" 2>&1 \
  || { cat "$WORK/switchrumble_tests.log" >&2; die "SwitchRumble tests failed"; exit 1; }
SR_RUNS=$(grep -c '\[ RUN' "$WORK/switchrumble_tests.log" || true)
SR_PASSED=$(grep -oE '\[  PASSED  \] [0-9]+ tests' "$WORK/switchrumble_tests.log" | grep -oE '[0-9]+' | tail -1)
[ -n "${SR_RUNS:-}" ] && [ "$SR_RUNS" = "${SR_PASSED:-}" ] \
  || { cat "$WORK/switchrumble_tests.log" >&2; die "SwitchRumble tests: RUN=$SR_RUNS PASSED=$SR_PASSED"; exit 1; }
! grep -q '\[  FAILED  \]' "$WORK/switchrumble_tests.log" \
  || { cat "$WORK/switchrumble_tests.log" >&2; die "SwitchRumble tests: failures present"; exit 1; }

(cd "$WORK" && "$SUN/build/tests/test_sunshine" --gtest_filter='*VirtualHid*') > "$WORK/virtualhid_tests.log" 2>&1 \
  || { cat "$WORK/virtualhid_tests.log" >&2; die "VirtualHid tests failed"; exit 1; }
VH_RUNS=$(grep -c '\[ RUN' "$WORK/virtualhid_tests.log" || true)
VH_PASSED=$(grep -oE '\[  PASSED  \] [0-9]+ tests' "$WORK/virtualhid_tests.log" | grep -oE '[0-9]+' | tail -1)
[ -n "${VH_RUNS:-}" ] && [ "$VH_RUNS" = "${VH_PASSED:-}" ] \
  || { cat "$WORK/virtualhid_tests.log" >&2; die "VirtualHid tests: RUN=$VH_RUNS PASSED=$VH_PASSED"; exit 1; }
! grep -q '\[  FAILED  \]' "$WORK/virtualhid_tests.log" \
  || { cat "$WORK/virtualhid_tests.log" >&2; die "VirtualHid tests: failures present"; exit 1; }

# Judge self-tests first: the verdict logic itself must reject abnormal
# logs (unknown suite failures, truncation, signal/timeout exits, ...).
python3 "$SCRIPT_DIR/run_judge_selftests.py" > "$WORK/judge_selftests.log" 2>&1 \
  || { cat "$WORK/judge_selftests.log" >&2; die "judge self-tests failed"; exit 1; }

# Full suite: judged strictly by judge_full_suite.py from the log plus the
# real exit code (timeout guards against hangs; see the judge for the
# allow-listed env-dependent suite failures and the distinct
# PASS_WITH_ALLOWED_ENV_SUITE_FAILURES verdict).
(cd "$WORK" && timeout 900 "$SUN/build/tests/test_sunshine") > "$WORK/full_suite.log" 2>&1
suite_rc=$?
python3 "$SCRIPT_DIR/judge_full_suite.py" "$WORK/full_suite.log" "$suite_rc" \
  > "$WORK/full_suite_verdict.txt" 2>&1
judge_rc=$?
cat "$WORK/full_suite_verdict.txt"
[ "$judge_rc" -eq 0 ] || { die "full suite judged FAIL (see full_suite_verdict.txt)"; exit 1; }

# --- evidence verification --------------------------------------------------
# Metadata files are written directly to AUDIT_DIR; logs are verified in
# $WORK here and copied to AUDIT_DIR by the EXIT trap.
for f in sunshine_sha.txt libvirtualhid_sha.txt sunshine_patch_sha256.txt \
         p13a_patch_sha256.txt compiler_info.txt; do
  if [ ! -s "$AUDIT_DIR/$f" ]; then
    die "required evidence missing or empty: $f"; exit 1
  fi
done
for f in patch_lvh.log patch_sunshine.log configure.log build_tests.log \
         build_sunshine.log switchrumble_tests.log virtualhid_tests.log \
         full_suite.log full_suite_verdict.txt judge_selftests.log; do
  if [ ! -s "$WORK/$f" ]; then
    die "required log missing or empty: $f"; exit 1
  fi
done

# Explicitly save evidence into AUDIT_DIR and verify the copies; a copy
# failure must not be reported as success.
for f in patch_lvh.log patch_sunshine.log configure.log build_tests.log \
         build_sunshine.log switchrumble_tests.log virtualhid_tests.log \
         full_suite.log full_suite_verdict.txt judge_selftests.log \
         deps_prepare.log submodule_init.log lvh_changed.txt sun_changed.txt; do
  if [ -f "$WORK/$f" ]; then
    cp -a "$WORK/$f" "$AUDIT_DIR/$f" || { die "evidence copy failed: $f"; exit 1; }
    if [ ! -s "$AUDIT_DIR/$f" ] && [ -s "$WORK/$f" ]; then
      die "evidence copy empty but source non-empty: $f"; exit 1
    fi
  fi
done

PASS=1
echo "PASS: p13b (sources verified, P13a+Sunshine patches limited to intended files, SwitchRumble $SR_RUNS/$SR_PASSED, VirtualHid $VH_RUNS/$VH_PASSED, full suite judged $(grep '^VERDICT=' "$WORK/full_suite_verdict.txt" | cut -d= -f2))"
exit 0
