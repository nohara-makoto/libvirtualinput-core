#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Negative/positive fixtures for scripts/aio-manifest-check.py.
#
# The real-repo positive check runs after CLEAN/REPRO are regenerated.  The
# synthetic fixtures prove the checker fails (with the expected reason) on
# missing rows, bad digests/sizes/modes, duplicates, malformed lines, extra
# paths, self-references and a missing self-exclusion comment.
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd)
CHECKER="$REPO/scripts/aio-manifest-check.py"
TMP=$(mktemp -d /tmp/aio-manifest-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

fake_sha=$(printf '1%.0s' $(seq 64))

make_repo() {
  root=$1
  mkdir -p "$root"
  printf 'alpha\n' > "$root/a"
  printf 'beta\n' > "$root/b"
  chmod 0644 "$root/a"
  chmod 0755 "$root/b"
  printf 'a\nb\nCLEAN-MANIFEST.sha256\nREPRO-MANIFEST.tsv\n' > "$root/tracked"
  sha_a=$(sha256sum "$root/a" | awk '{print $1}')
  size_a=$(stat -c %s "$root/a")
  sha_b=$(sha256sum "$root/b" | awk '{print $1}')
  size_b=$(stat -c %s "$root/b")
  cat > "$root/REPRO-MANIFEST.tsv" <<EOF
kind	name	path	digest_or_sha	size_bytes	note
# self-exclusion: REPRO-MANIFEST.tsv and CLEAN-MANIFEST.sha256 are not listed in this file; CLEAN-MANIFEST.sha256 excludes itself and includes REPRO-MANIFEST.tsv.
file	a	a	$sha_a	$size_a	alpha fixture
file	b	b	$sha_b	$size_b	beta fixture
EOF
  sha_r=$(sha256sum "$root/REPRO-MANIFEST.tsv" | awk '{print $1}')
  size_r=$(stat -c %s "$root/REPRO-MANIFEST.tsv")
  cat > "$root/CLEAN-MANIFEST.sha256" <<EOF
100644 $sha_a a
100755 $sha_b b
100644 $sha_r REPRO-MANIFEST.tsv
EOF
}

run_check() {
  root=$1
  python3 "$CHECKER" --root "$root" --tracked "$root/tracked"
}

neg() {
  name=$1
  expected=$2
  mutate_fn=$3
  rm -rf "$TMP/neg"
  cp -a "$TMP/repo" "$TMP/neg"
  if ! "$mutate_fn"; then
    bad "$name: mutation failed"
    return
  fi
  if python3 "$CHECKER" --root "$TMP/neg" --tracked "$TMP/neg/tracked" >"$TMP/neg.out" 2>&1; then
    bad "$name: checker unexpectedly passed"
  elif grep -qF -- "$expected" "$TMP/neg.out"; then
    ok "$name (negative: $expected)"
  else
    bad "$name: failed but missing expected '$expected'; output: $(tail -5 "$TMP/neg.out" | tr '\n' ' ')"
  fi
}

make_repo "$TMP/repo"

if run_check "$TMP/repo" >"$TMP/pos.out" 2>&1; then
  ok "synthetic positive case"
else
  bad "synthetic positive case failed: $(tail -10 "$TMP/pos.out" | tr '\n' ' ')"
fi

mut_missing_repro_b() {
  awk -F'\t' 'BEGIN{OFS="\t"} $3!="b"' "$TMP/neg/REPRO-MANIFEST.tsv" > "$TMP/neg/tmp" &&
    mv "$TMP/neg/tmp" "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_repro_digest() {
  awk -F'\t' -v old="$sha_b" -v new="$fake_sha" 'BEGIN{OFS="\t"} $3=="b" {$4=new} {print}' \
    "$TMP/neg/REPRO-MANIFEST.tsv" > "$TMP/neg/tmp" &&
    mv "$TMP/neg/tmp" "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_repro_size() {
  awk -F'\t' 'BEGIN{OFS="\t"} $3=="b" {$5=$5+1} {print}' \
    "$TMP/neg/REPRO-MANIFEST.tsv" > "$TMP/neg/tmp" &&
    mv "$TMP/neg/tmp" "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_repro_duplicate() {
  awk -F'\t' -v sha="$sha_b" -v size="$size_b" 'BEGIN{OFS="\t"} {print} $3=="b" {print "file\tb\tb", sha, size, "duplicate fixture"}' \
    "$TMP/neg/REPRO-MANIFEST.tsv" > "$TMP/neg/tmp" &&
    mv "$TMP/neg/tmp" "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_repro_self() {
  printf 'file\tREPRO-MANIFEST.tsv\tREPRO-MANIFEST.tsv\t%s\t%s\tself row\n' \
    "$sha_r" "$size_r" >> "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_clean_mode() {
  sed -i 's/^100755 /100644 /' "$TMP/neg/CLEAN-MANIFEST.sha256"
}

mut_clean_digest() {
  awk -v old="$sha_a" -v new="$fake_sha" 'BEGIN{OFS=" "} $3=="a" && $1=="100644" {$2=new} {print}' \
    "$TMP/neg/CLEAN-MANIFEST.sha256" > "$TMP/neg/tmp" &&
    mv "$TMP/neg/tmp" "$TMP/neg/CLEAN-MANIFEST.sha256"
}

mut_clean_malformed() {
  printf '100644 %s\n' "$sha_a" >> "$TMP/neg/CLEAN-MANIFEST.sha256"
}

mut_clean_extra() {
  printf '100644 %s zzz\n' "$sha_a" >> "$TMP/neg/CLEAN-MANIFEST.sha256"
}

mut_clean_missing_repro() {
  sed -i '/REPRO-MANIFEST.tsv/d' "$TMP/neg/CLEAN-MANIFEST.sha256"
}

mut_repro_malformed() {
  printf 'file\tx\tx\tsha\tsize\n' >> "$TMP/neg/REPRO-MANIFEST.tsv"
}

mut_no_self_comment() {
  sed -i '/# self-exclusion/d' "$TMP/neg/REPRO-MANIFEST.tsv"
}

neg "missing REPRO row" "REPRO coverage missing" mut_missing_repro_b
neg "wrong REPRO digest" "REPRO digest mismatch" mut_repro_digest
neg "wrong REPRO size" "REPRO size mismatch" mut_repro_size
neg "duplicate REPRO row" "duplicate path" mut_repro_duplicate
neg "REPRO manifest self-reference" "self-reference" mut_repro_self
neg "wrong CLEAN mode" "CLEAN mode mismatch" mut_clean_mode
neg "wrong CLEAN digest" "CLEAN digest mismatch" mut_clean_digest
neg "malformed CLEAN line" "CLEAN line" mut_clean_malformed
neg "extra CLEAN path" "CLEAN extra path" mut_clean_extra
neg "CLEAN missing REPRO" "CLEAN coverage missing" mut_clean_missing_repro
neg "malformed REPRO line" "REPRO line" mut_repro_malformed
neg "missing self-exclusion comment" "self-exclusion comment" mut_no_self_comment

# Real-repo positive check (after manifests are regenerated).
if python3 "$CHECKER" >"$TMP/real.out" 2>&1; then
  ok "real repo positive check"
else
  bad "real repo positive check failed: $(tail -20 "$TMP/real.out" | tr '\n' ' ')"
fi

if [ "$fail" -eq 0 ]; then
  echo "MANIFEST_CHECK_TEST PASS"
  exit 0
fi
echo "MANIFEST_CHECK_TEST FAIL"
exit 1