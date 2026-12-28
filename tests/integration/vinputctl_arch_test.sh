#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Acceptance test for `vinputctl run --arch=multi|amd64|i386`.
#
# Root cause (Stage 8 WINE-3): including i386 preload entries in
# LD_PRELOAD breaks wineboot (kernel32.dll, status c0000135) under
# Wine 10.0, while amd64-only entries work. Callers whose whole process
# tree is single-arch (e.g. 64-bit Wine) must be able to select exactly
# that arch; the default stays multi-arch.
#
# Uses a fake distribution layout with empty .so placeholders; only the
# environment construction of `vinputctl run` is under test, so the
# child is `sh -c 'printf ...'` printing its inherited variables.
set -u
CTL="${VINPUTCTL:-./target/debug/vinputctl}"
[ -x "$CTL" ] || { echo "FAIL vinputctl not found at $CTL"; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/lib/i386"
for f in "$T/lib/libvinput-preload.so" "$T/lib/libvinput-udev.so" \
         "$T/lib/i386/libvinput-preload.so" "$T/lib/i386/libvinput-udev.so"; do
  printf '' > "$f"
done
export VINPUT_PRELOAD="$T/lib/libvinput-preload.so"
unset LD_PRELOAD LD_LIBRARY_PATH
fails=0
check() { # name condition(0=pass)
  if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails+1)); fi
}
run_env() { # extra vinputctl args...
  env -u LD_PRELOAD -u LD_LIBRARY_PATH "$CTL" run --scope=session --role=consumer "$@" -- \
    sh -c 'printf "PRE=%s\nLP=%s\n" "$LD_PRELOAD" "$LD_LIBRARY_PATH"' 2>/dev/null
}
# amd64: only amd64 entries, no i386 anywhere
OUT=$(run_env --arch=amd64); rc=$?
PRE=$(printf '%s\n' "$OUT" | sed -n 's/^PRE=//p'); LP=$(printf '%s\n' "$OUT" | sed -n 's/^LP=//p')
echo "amd64 rc=$rc PRE=$PRE LP=$LP"
[ $rc -eq 0 ]; check "amd64 run exits 0" $?
case "$PRE" in *"$T/lib/libvinput-preload.so"*) ok=0;; *) ok=1;; esac; check "amd64 PRE has amd64 preload" $ok
case "$PRE" in *i386*) ok=1;; *) ok=0;; esac; check "amd64 PRE has no i386 entry" $ok
case "$LP" in *i386*) ok=1;; *) ok=0;; esac; check "amd64 LP has no i386 dir" $ok
# i386: only i386 entries
OUT=$(run_env --arch=i386); rc=$?
PRE=$(printf '%s\n' "$OUT" | sed -n 's/^PRE=//p'); LP=$(printf '%s\n' "$OUT" | sed -n 's/^LP=//p')
echo "i386 rc=$rc PRE=$PRE LP=$LP"
case "$PRE" in *"$T/lib/i386/libvinput-preload.so"*) ok=0;; *) ok=1;; esac; check "i386 PRE has i386 preload" $ok
case "$PRE" in *"$T/lib/libvinput-preload.so"*) ok=1;; *) ok=0;; esac; check "i386 PRE has no amd64 entry" $ok
# multi (default): both arches present (backward compatible)
OUT=$(run_env); rc=$?
PRE=$(printf '%s\n' "$OUT" | sed -n 's/^PRE=//p')
echo "multi rc=$rc PRE=$PRE"
case "$PRE" in *i386/libvinput-preload.so*) ok=0;; *) ok=1;; esac; check "default PRE has i386 entry (multiarch preserved)" $ok
case "$PRE" in *"$T/lib/libvinput-preload.so"*) ok=0;; *) ok=1;; esac; check "default PRE has amd64 entry" $ok
# invalid arch rejected
OUT=$(run_env --arch=sparc 2>&1); rc=$?
[ $rc -eq 2 ]; check "invalid --arch rejected with exit 2" $?

# session-env.sh VINPUT_ARCH=amd64: no i386 in PRE/LP (Stage 9 regression)
SESSION_ENV="${SESSION_ENV:-examples/oci/session-env.sh}"
if [ -e "$SESSION_ENV" ]; then
  mkdir -p "$T/root/9.9/lib/i386"
  for f in libvinput-preload.so libvinput-udev.so; do printf '' > "$T/root/9.9/lib/$f"; printf '' > "$T/root/9.9/lib/i386/$f"; done
  OUT=$(VINPUT_PREFIX="$T/root" VINPUT_ARCH=amd64 sh -c ". $SESSION_ENV; printf 'PRE=%s\nLP=%s\n' "\$LD_PRELOAD" "\$LD_LIBRARY_PATH"")
  echo "session-env amd64: $OUT"
  case "$OUT" in *i386*) ok=1;; *) ok=0;; esac; check "session-env VINPUT_ARCH=amd64 has no i386" $ok
  case "$OUT" in *"$T/root/9.9/lib/libvinput-preload.so"*) ok=0;; *) ok=1;; esac; check "session-env amd64 absolute preload present" $ok
  # wine64 profile file must likewise stay amd64-only
  PROFILE="${WINE_PROFILE:-examples/wine/wine64-profile.sh}"
  if [ -e "$PROFILE" ]; then
    OUT=$(VINPUT_PREFIX="$T/root" sh -c ". $PROFILE; printf 'PRE=%s\n' "\$LD_PRELOAD"")
    case "$OUT" in *i386*) ok=1;; *) ok=0;; esac; check "wine64 profile has no i386 entry" $ok
  fi
fi
if [ $fails -eq 0 ]; then echo "ARCH-TEST PASS"; exit 0; else echo "ARCH-TEST FAIL ($fails)"; exit 1; fi
