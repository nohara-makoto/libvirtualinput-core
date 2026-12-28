#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run the RC3 distro matrix. Each distro gets a fresh work dir, the RC3
# wayland tarball is extracted, and the check runs as uid 1000 with a read-only
# rootfs, cap-drop ALL, no-new-privileges, no network, tmpfs /tmp and /run.
#
# Alpine: minimal alpine:3.20 lacks bash, and the installer's shebang is
# /usr/bin/env bash, so the minimal image FAILS at install. The matrix uses a
# local test image localhost/alpine:3.20-bash (alpine + bash) for the Alpine
# row and records the minimal-image bash dependency separately.
#
# Environment: RC3_TARBALL (default: the artifacts RC3 wayland tarball),
# LOGDIR (default: <artifacts>/logs/distro), RUNTIME (default: podman).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
ARTS="${RC3_ARTIFACTS:-$ROOT/../artifacts/v0.1.0-rc3}"
TARBALL="${RC3_TARBALL:-$ARTS/dist/libvirtualinput-0.1.0-linux-amd64-wayland.tar.gz}"
LOGDIR="${LOGDIR:-$ARTS/logs/distro}"
RUNTIME="${RUNTIME:-podman}"
mkdir -p "$LOGDIR"
IMAGES="${IMAGES:-docker.io/debian:12 docker.io/debian:13 docker.io/ubuntu:24.04 docker.io/almalinux:9 localhost/alpine:3.20-bash}"
fail=0
for img in $IMAGES; do
  name="$(printf '%s' "$img" | tr '/:' '__')"
  W="$(mktemp -d "${TMPDIR:-/tmp}/distro-matrix.XXXXXX")"
  mkdir -p "$W/prefix" "$W/run"; chmod 755 "$W"; chmod 777 "$W/prefix" "$W/run"
  tar xzf "$TARBALL" -C "$W"
  D="$(find "$W" -mindepth 1 -maxdepth 1 -type d | head -1)"
  mv "$D" "$W/dist"
  cp "$HERE/distro_check.sh" "$W/distro_check.sh"
  echo "===== $img ====="
  timeout 300 "$RUNTIME" run --rm --user 1000 --read-only --cap-drop ALL \
    --security-opt no-new-privileges --network none \
    --tmpfs /tmp:exec --tmpfs /run:exec \
    -v "$W":/work:rw -w /tmp \
    "$img" /bin/sh /work/distro_check.sh > "$LOGDIR/$name.log" 2>&1
  rc=$?
  echo "rc=$rc log=$LOGDIR/$name.log"
  grep -E '^(PASS|FAIL|SKIP|INFO)' "$LOGDIR/$name.log" | sed 's/^/  /'
  [ "$rc" -eq 0 ] || fail=1
  rm -rf "$W"
done
echo "MATRIX_RESULT: $([ "$fail" -eq 0 ] && echo ALL_PASS || echo SOME_FAIL)"
exit "$fail"