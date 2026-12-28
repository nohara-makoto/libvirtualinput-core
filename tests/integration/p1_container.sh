#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# P1: T10 unprivileged OCI container.
set -euo pipefail
command -v docker >/dev/null 2>&1 || { echo "SKIP p1_container: docker not installed"; exit 77; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
BUILD="${VINPUT_BUILD_DIR:-$ROOT/build}"
CTX="$HERE/../container/ctx"
IMAGE="libvirtualinput-test:local"

rm -rf "$CTX"
mkdir -p "$CTX"
cp "$ROOT/target/debug/vinputd" "$CTX/"
cp "$ROOT/target/debug/vinputctl" "$CTX/"
cp "$BUILD/libvinput-preload.so" "$CTX/"
cp "$BUILD/evread" "$CTX/"
cp "$BUILD/jsread" "$CTX/"
cp "$BUILD/producer" "$CTX/"
cp "$HERE/../container/entrypoint.sh" "$CTX/"

docker build -t "$IMAGE" "$HERE/../container" >/dev/null

docker run --rm --network none --read-only \
  --cap-drop ALL --security-opt no-new-privileges \
  --user 1000:1000 \
  --tmpfs /run/vinput:rw,nosuid,nodev,mode=0700,uid=1000,gid=1000 \
  --tmpfs /tmp:rw,nosuid,nodev,mode=1777 \
  -e XDG_RUNTIME_DIR=/run/vinput \
  -e VINPUT_SOCKET=/run/vinput/control.sock \
  "$IMAGE"
rc=$?
rm -rf "$CTX"
exit "$rc"