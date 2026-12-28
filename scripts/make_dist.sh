#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build and assemble a unified release distribution for libvirtualinput.
#
# Produces:
#   dist/libvirtualinput-<VERSION>-linux-amd64/   (staging tree)
#   dist/libvirtualinput-<VERSION>-linux-amd64.tar.gz
#
# Layout:
#   bin/     vinputd, vinputctl  (x86_64 musl static)
#   lib/     libvirtualinput.so.<VERSION>, .so.<MAJOR>, .so, .a,
#            libvinput-preload.so, libvinput-udev.so
#   include/ virtualinput.h
#   scripts/ install.sh, uninstall.sh
#   examples/ systemd, oci, kubernetes, sunshine-xorg (if present)
#   doc/     build/usage/distribution/api/security/compatibility ...
#   LICENSE README.md CHANGELOG.md
#   VERSION  BUILD-INFO.txt  MANIFEST.txt
#
# Usage: scripts/make_dist.sh [OUT_DIR]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT/dist}"
BUILD="$OUT/build"
BUILD32="$OUT/build32"
VERSION="$(sed -nE 's/^project\([^ ]+ VERSION ([0-9.]+).*/\1/p' "$ROOT/CMakeLists.txt" | head -1)"
: "${VERSION:?could not read VERSION from CMakeLists.txt}"
ARCH="amd64"
# Variant-distinguishing names: the Wayland build gets its own tarball
# name and deploy_id so both variants can be installed side by side
# under one prefix and selected by switching the `current` symlink.
if [ "${VI_DIST_WAYLAND:-OFF}" = "1" ] || [ "${VI_DIST_WAYLAND:-OFF}" = "ON" ]; then
    VARIANT="wayland"
    VARIANT_SUFFIX="-wayland"
elif [ "${VI_DIST_PUBLIC_CORE:-OFF}" = "1" ] || [ "${VI_DIST_PUBLIC_CORE:-OFF}" = "ON" ]; then
    VARIANT="public-core"
    VARIANT_SUFFIX="-public-core"
else
    VARIANT="standard"
    VARIANT_SUFFIX=""
fi
NAME="libvirtualinput-$VERSION-linux-$ARCH$VARIANT_SUFFIX"
STAGE="$OUT/$NAME"
: "${STAGE:?}"

log() { echo "[make_dist] $*"; }

rm -rf "$BUILD" "$STAGE"
mkdir -p "$BUILD" "$STAGE/lib" "$STAGE/include" "$STAGE/bin" "$STAGE/scripts" "$STAGE/doc"

# Optional Wayland bridge (vinput-wayland): VI_DIST_WAYLAND=1 enables the
# VINPUT_WAYLAND CMake option for the dist build only; default OFF keeps
# the Xorg-oriented dist unchanged.
log "building C (Release)"
cmake -S "$ROOT" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release -DVINPUT_WAYLAND="${VI_DIST_WAYLAND:-OFF}" >/dev/null
# Build only the core shared libraries needed for distribution; SDL2 test
# binaries are not shipped and are skipped to keep the dist build
# self-contained without optional test dependencies.
cmake --build "$BUILD" --target vinput_preload vinput_udev virtualinput virtualinput_static >/dev/null

log "building Rust (musl static, release)"
# shellcheck disable=SC1090
. "$HOME/.cargo/env"
# Public-core mode: remap developer source paths to placeholders so the built
# binaries do not leak the local checkout path. The actual source path is not
# edited; only the debug/path metadata recorded by rustc is remapped at build
# time. Offline build avoids any network dependency fetch.
RUSTFLAGS=""
if [ "${VARIANT}" = "public-core" ]; then
    DEV_HOME_PATTERN="${VI_DIST_DEV_HOME:-<dev-home>}"
    # Build-time path handling: disable debug info so source paths are not
    # recorded in binaries (no binary string editing). Combined with strip for
    # full removal of path metadata. Use CARGO_PROFILE_RELEASE_DEBUG because
    # -C debug=0 is not a rustc codegen option in this toolchain.
    export CARGO_PROFILE_RELEASE_DEBUG=0
    CARGO_OFFLINE="--offline"
else
    CARGO_OFFLINE=""
fi
cargo build --locked --release --target x86_64-unknown-linux-musl $CARGO_OFFLINE \
    -p vinputd -p vinputctl >/dev/null

# C artifacts
cp -a "$BUILD"/libvirtualinput.so* "$STAGE/lib/"
cp -a "$BUILD"/libvirtualinput.a "$STAGE/lib/"
if [ -x "$BUILD"/vinput-wayland ]; then
    cp -a "$BUILD"/vinput-wayland "$STAGE/bin/"
fi
cp -a "$BUILD"/libvinput-preload.so "$STAGE/lib/"
cp -a "$BUILD"/libvinput-udev.so "$STAGE/lib/"
cp -a "$ROOT/include/virtualinput.h" "$STAGE/include/"

# i386 client libraries (glibc 32-bit) under lib/i386/ (distinct from amd64).
log "building C i386 client libs (Release, -m32)"
rm -rf "$BUILD32"
cmake -S "$ROOT" -B "$BUILD32" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS=-m32 -DCMAKE_EXE_LINKER_FLAGS=-m32 \
    -DCMAKE_SHARED_LINKER_FLAGS=-m32 >/dev/null
cmake --build "$BUILD32" --target vinput_preload vinput_udev virtualinput >/dev/null
mkdir -p "$STAGE/lib/i386"
cp -a "$BUILD32"/libvinput-preload.so "$STAGE/lib/i386/"
cp -a "$BUILD32"/libvinput-udev.so "$STAGE/lib/i386/"
cp -a "$BUILD32"/libvirtualinput.so* "$STAGE/lib/i386/"

# Rust artifacts (musl static)
cp -a "$ROOT/target/x86_64-unknown-linux-musl/release/vinputd" "$STAGE/bin/"
cp -a "$ROOT/target/x86_64-unknown-linux-musl/release/vinputctl" "$STAGE/bin/"

# Installer
cp -a "$ROOT/scripts/install.sh" "$STAGE/scripts/"
cp -a "$ROOT/scripts/uninstall.sh" "$STAGE/scripts/"
chmod +x "$STAGE/scripts/install.sh" "$STAGE/scripts/uninstall.sh"

# Examples (optional; excluded in public-core mode).
if [ "${VARIANT}" != "public-core" ] && [ -d "$ROOT/examples" ]; then
    cp -a "$ROOT/examples" "$STAGE/examples"
    # Never ship the (gitignored, host-specific) NVIDIA userspace staging
    # tree for the manual GPU profile inside the distribution tarball.
    rm -rf "$STAGE/examples/oci/gpu/.nvidia-staging"
    rm -rf "$STAGE/examples/sunshine-patched/out"
    # Never ship the gitignored, locally built patched Sunshine binary in
    # the distribution tarball: it is a build artifact (and the OCI build
    # supplies it from the pinned source/patches at image build time).
    rm -f "$STAGE/examples/oci/wayland-candidate/sunshine-p13ext"
# Build-only staged artifacts (gitignored; never part of the release tree).
rm -rf "$STAGE/examples/oci/wayland-candidate/sunshine-p13ext-assets"
rm -rf "$STAGE/examples/oci/wayland-candidate/nvidia-staging"
rm -f "$STAGE/examples/oci/wayland-candidate/10_nvidia.json"
rm -f "$STAGE/examples/oci/wayland-candidate/nvidia_icd.json"
# The unified image must not contain NVIDIA ICD/vendor fragments in any
# layer, including the source-distribution examples tree.
rm -f "$STAGE/examples/oci/gpu/10_nvidia.json"
rm -f "$STAGE/examples/oci/gpu/nvidia_icd.json"
fi

# Documentation, licenses and public notices.
cp -a "$ROOT/LICENSE" "$STAGE/LICENSE"
cp -a "$ROOT/README.md" "$STAGE/README.md"
cp -a "$ROOT/README.ja.md" "$STAGE/README.ja.md"
cp -a "$ROOT/CHANGELOG.md" "$STAGE/CHANGELOG.md"
cp -a "$ROOT/THIRD-PARTY-NOTICES.md" "$STAGE/THIRD-PARTY-NOTICES.md"
cp -a "$ROOT/SECURITY.md" "$STAGE/SECURITY.md"
cp -a "$ROOT/licenses" "$STAGE/licenses"
if [ "${VARIANT}" = "public-core" ]; then
    # Public-core doc set: excludes internal diagnostics and OCI experiment docs
    # (compatibility.md / public-release-audit.md contain internal env info).
    for d in api build usage security distribution quick-start supported-environments cabi-example unprivileged-oci sunshine-light moonlight-light known-limitations roadmap branch-strategy public-compatibility-summary; do
        [ -f "$ROOT/docs/$d.md" ] && cp -a "$ROOT/docs/$d.md" "$STAGE/doc/"
    done
else
    for d in api build usage security distribution compatibility p5-stage3-results p2-sdl-enumeration release-criteria architecture quick-start supported-environments cabi-example unprivileged-oci sunshine-light moonlight-light known-limitations roadmap branch-strategy public-release-audit public-compatibility-summary; do
        [ -f "$ROOT/docs/$d.md" ] && cp -a "$ROOT/docs/$d.md" "$STAGE/doc/"
    done
fi

# Version + build info
COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
SHORT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
DIRTY="$(git -C "$ROOT" status --porcelain 2>/dev/null | grep -q . && echo yes || echo no)"
DEPLOY_ID="$VERSION-$SHORT$VARIANT_SUFFIX"
[ "$DIRTY" = "yes" ] && DEPLOY_ID="$DEPLOY_ID-dirty"
echo "$DEPLOY_ID" > "$STAGE/VERSION"
GLIBC_MIN="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}' || echo unknown)"
# ELF ABI inspection (actual, not assumed).
BROKER_ELF="$(file -b "$STAGE/bin/vinputd" 2>/dev/null | tr -d '\n')"
BROKER_NEEDED="$(readelf -d "$STAGE/bin/vinputd" 2>/dev/null | grep -c NEEDED || true)"
CLIENT_NEEDED="$(readelf -d "$STAGE/lib/libvirtualinput.so.0.1.0" 2>/dev/null | grep NEEDED | awk '{print $NF}' | tr '\n' ' ')"
cat > "$STAGE/BUILD-INFO.txt" <<EOF
version=$VERSION
deploy_id=$DEPLOY_ID
arch=$ARCH
git_commit=$COMMIT
git_dirty=$DIRTY
broker=vinputd (musl static-pie, CPU arch $ARCH)
broker_elf=$BROKER_ELF
broker_needed_count=$BROKER_NEEDED
client_libc=glibc (libvirtualinput.so / libvinput-preload.so / libvinput-udev.so)
client_build_glibc=$GLIBC_MIN
client_needed=$CLIENT_NEEDED
variant=$VARIANT
gcc_version=$(gcc --version 2>/dev/null | head -1 || echo unknown)
cmake_version=$(cmake --version 2>/dev/null | head -1 || echo unknown)
rustc_version=$(rustc --version 2>/dev/null || echo unknown)
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

# Public-core mode: strip ELF binaries and sanitize developer-specific paths
# from text files. Internal diagnostics / OCI experiment docs are excluded above.
if [ "${VARIANT}" = "public-core" ]; then
    echo "sanitized=1" >> "$STAGE/BUILD-INFO.txt"
    echo "stripped=1" >> "$STAGE/BUILD-INFO.txt"
    echo "exclusions=internal-evidence-docs,pycache,examples" >> "$STAGE/BUILD-INFO.txt"
    # Strip all ELF executables and shared libraries (keep dynamic ABI symbols/SONAME).
    find "$STAGE/bin" "$STAGE/lib" -type f \( -name '*.so*' -o -perm -u+x \) -print0 2>/dev/null | xargs -0 strip --strip-all 2>/dev/null || true
    # Sanitize developer home/build paths in shipped text files.
    # The specific home path is an example; any developer-specific path is replaced.
    DEV_HOME_PATTERN="${VI_DIST_DEV_HOME:-<dev-home>}"
    { grep -rlI "$DEV_HOME_PATTERN" "$STAGE" 2>/dev/null || true; } | while read -r f; do
        sed -i "s#$DEV_HOME_PATTERN#<build-user>#g" "$f"
    done
fi

# Manifest (sha256sum -c compatible; version is in the directory name)
( cd "$STAGE" && find . -type f -o -type l | grep -v '^\./MANIFEST.txt$' | sort | while read -r f; do
    printf '%s  %s\n' "$(sha256sum "$f" | awk '{print $1}')" "$f"
  done ) > "$STAGE/MANIFEST.txt"

# Re-write BUILD-INFO now that MANIFEST exists is unnecessary; BUILD-INFO is above.
log "assembled $STAGE (deploy_id=$DEPLOY_ID)"
( cd "$OUT" && tar czf "$NAME.tar.gz" "$NAME" )
log "wrote $OUT/$NAME.tar.gz"
log "artifacts:"
( cd "$STAGE" && find . -type f -o -type l | sort )
echo "$STAGE"