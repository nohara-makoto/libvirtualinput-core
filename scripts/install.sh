#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# libvirtualinput user-space installer (non-privileged, immutable versioned dirs).
#
# Model: each deploy id maps to ONE immutable directory <base>/<deploy-id>/.
#   - Same artifact (same MANIFEST hash) already installed -> verify + exit 0,
#     no changes (idempotent).
#   - Different artifact under the same deploy id -> REFUSE (never overwrite).
#   - New deploy id -> stage, verify MANIFEST, then atomic rename into place.
#   - `current` is switched only with --link-current, as the last step.
# No --force overwrite.  A per-base lock serialises concurrent installs.
#
# Usage: ./scripts/install.sh [--user] [--prefix PREFIX] [--link-current]
set -euo pipefail

DIST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_ID="$(cat "$DIST_ROOT/VERSION" 2>/dev/null || true)"

MODE="user"; PREFIX=""; LINK_CURRENT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --user) MODE="user" ;;
        --prefix) PREFIX="${2:?--prefix needs an argument}"; MODE="prefix"; shift ;;
        --prefix=*) PREFIX="${1#--prefix=}"; MODE="prefix" ;;
        --link-current) LINK_CURRENT=1 ;;
        -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
        *) echo "install: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done
log() { echo "[install] $*"; }
die() { echo "install: ERROR: $*" >&2; exit 1; }
link_current() {
    [ "$LINK_CURRENT" = 1 ] || { log "current not changed (use --link-current)"; return 0; }
    local cur="$BASE/current"
    if [ -L "$cur" ] && [ "$(readlink "$cur")" = "$DEPLOY_ID" ]; then log "current already -> $DEPLOY_ID"; return 0; fi
    ln -sfn "$DEPLOY_ID" "$BASE/current.new"
    mv -Tf "$BASE/current.new" "$cur"
    log "current -> $DEPLOY_ID"
}

# --- validate deploy id: safe single path component, not reserved ---
[ -n "$DEPLOY_ID" ] || die "VERSION file missing or empty"
case "$DEPLOY_ID" in
    *[!A-Za-z0-9._+-]*) die "unsafe deploy id '$DEPLOY_ID'" ;;
esac
case "$DEPLOY_ID" in
    .|..|current|*[!A-Za-z0-9._+-]*) die "reserved/unsafe deploy id '$DEPLOY_ID'" ;;
esac
[ "$DEPLOY_ID" != "current" ] || die "reserved deploy id 'current'"

# --- mandatory MANIFEST verification in the source (staging) tree ---
[ -f "$DIST_ROOT/MANIFEST.txt" ] || die "MANIFEST.txt missing"
( cd "$DIST_ROOT" && sha256sum -c MANIFEST.txt >/dev/null 2>&1 ) || die "source MANIFEST verification failed"
ARTIFACT_ID="$(sha256sum "$DIST_ROOT/MANIFEST.txt" | awk '{print $1}')"

if [ "$MODE" = "prefix" ]; then
    [ -n "$PREFIX" ] || die "--prefix requires a path"
    BASE="$PREFIX/libvirtualinput"
else
    BASE="${VINPUT_INSTALL_BASE:-$HOME/.local/libvirtualinput}"
fi
TARGET="$BASE/$DEPLOY_ID"

mkdir -p "$BASE"
# --- serialise concurrent installs ---
LOCK="$BASE/.install.lock"; waited=0
while ! mkdir "$LOCK" 2>/dev/null; do
    sleep 0.1; waited=$((waited+1))
    [ "$waited" -gt 600 ] && die "timed out waiting for install lock"
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

# --- idempotent / immutable handling ---
if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
    [ -L "$TARGET" ] && die "refusing to replace symlink $TARGET"
    old_id="$(cat "$TARGET/.artifact-id" 2>/dev/null || true)"
    if [ "$old_id" = "$ARTIFACT_ID" ]; then
        ( cd "$TARGET" && sha256sum -c MANIFEST.txt >/dev/null 2>&1 ) \
            && { log "already installed (unchanged): $DEPLOY_ID"; [ "$LINK_CURRENT" = 1 ] && link_current; exit 0; } \
            || die "installed MANIFEST mismatch at $TARGET"
    fi
    die "different artifact already installed at $TARGET (id ${old_id:-none}); use a new deploy id"
fi

# --- stage, verify, atomic rename ---
STAGE="$BASE/.staging-$DEPLOY_ID-$$"
rm -rf "$STAGE"; mkdir -p "$STAGE"
( cd "$DIST_ROOT" && find . -mindepth 1 -maxdepth 1 -print0 ) |
while IFS= read -r -d '' e; do cp -a "$DIST_ROOT/$e" "$STAGE/"; done
echo "$ARTIFACT_ID" > "$STAGE/.artifact-id"
( cd "$STAGE" && find . \( -type f -o -type l \) | sort ) > "$STAGE/.installed-entries"
( cd "$STAGE" && sha256sum -c MANIFEST.txt >/dev/null 2>&1 ) || { rm -rf "$STAGE"; die "staged MANIFEST verification failed"; }
mv "$STAGE" "$TARGET" || { rm -rf "$STAGE"; die "atomic rename failed"; }
log "installed $DEPLOY_ID -> $TARGET (artifact $ARTIFACT_ID)"

link_current
log "done"