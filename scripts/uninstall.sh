#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# libvirtualinput uninstaller (non-privileged, safe).
#
# Removes ONLY an installer-managed versioned directory, verified by its markers
# (.installed-entries + .artifact-id).  Refuses: unsafe/empty/reserved ids,
# symlinks, non-directories, missing/invalid markers, ANY file (at any depth)
# not listed in .installed-entries (protects user data), and a version that is
# in use (a process executing from it OR mapping its shared libraries).
# Uses the same per-base lock as install.sh.
#
# Constraint: full liveness detection is best-effort (no process accounting).
# If a consumer is not currently running, removal proceeds; operate on the
# assumption that the version is stopped.
#
# Usage: ./scripts/uninstall.sh [--user] [--prefix PREFIX] [DEPLOY_ID]
set -euo pipefail

DIST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_ID="$(cat "$DIST_ROOT/VERSION" 2>/dev/null || true)"

MODE="user"; PREFIX=""; DEPLOY_ID=""
while [ $# -gt 0 ]; do
    case "$1" in
        --user) MODE="user" ;;
        --prefix) PREFIX="${2:?--prefix needs an argument}"; MODE="prefix"; shift ;;
        --prefix=*) PREFIX="${1#--prefix=}"; MODE="prefix" ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) DEPLOY_ID="$1" ;;
    esac
    shift
done
[ -n "$DEPLOY_ID" ] || DEPLOY_ID="$DEFAULT_ID"
log() { echo "[uninstall] $*"; }
die() { echo "uninstall: ERROR: $*" >&2; exit 1; }

[ -n "$DEPLOY_ID" ] || die "no deploy id and no VERSION file"
case "$DEPLOY_ID" in
    *[!A-Za-z0-9._+-]*) die "unsafe deploy id '$DEPLOY_ID'" ;;
esac
case "$DEPLOY_ID" in
    .|..|current|/*) die "reserved/unsafe deploy id '$DEPLOY_ID'" ;;
esac

if [ "$MODE" = "prefix" ]; then
    [ -n "$PREFIX" ] || die "--prefix requires a path"
    BASE="$PREFIX/libvirtualinput"
else
    BASE="${VINPUT_INSTALL_BASE:-$HOME/.local/libvirtualinput}"
fi
TARGET="$BASE/$DEPLOY_ID"

[ -e "$TARGET" ] || { log "nothing to remove at $TARGET"; exit 0; }
[ -L "$TARGET" ] && die "refusing to remove symlink $TARGET"
[ -d "$TARGET" ] || die "refusing to remove non-directory $TARGET"
[ -f "$TARGET/.installed-entries" ] && [ -f "$TARGET/.artifact-id" ] \
    || die "$TARGET is not installer-managed (missing markers); refusing"

# Serialise with install.sh.
LOCK="$BASE/.install.lock"; waited=0
while ! mkdir "$LOCK" 2>/dev/null; do
    sleep 0.1; waited=$((waited+1)); [ "$waited" -gt 600 ] && die "timed out waiting for install lock"
done
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

# Validate managed entries are safe relative paths.
while IFS= read -r e; do
    [ -n "$e" ] || continue
    case "$e" in
        /*|*..*) die "unsafe entry in .installed-entries: '$e'" ;;
    esac
done < "$TARGET/.installed-entries"

# Refuse if ANY file (any depth) is not installer-managed (protect user data).
managed="$(mktemp)"; sed 's#^\./##' "$TARGET/.installed-entries" | sort > "$managed"
present="$(cd "$TARGET" && find . \( -type f -o -type l \) | sed 's#^\./##' | sort)"
extra="$(comm -13 "$managed" <(printf '%s\n' "$present") | grep -v -E '^\.(installed-entries|artifact-id)$' || true)"
rm -f "$managed"
[ -z "$extra" ] || die "non-managed files present in $TARGET: $(echo $extra)"

# Refuse if in use: executing from TARGET, or mapping its shared libraries.
canon_target="$(readlink -f "$TARGET" 2>/dev/null || echo "$TARGET")"
for exe in /proc/[0-9]*/exe; do
    tgt="$(readlink "$exe" 2>/dev/null || true)"
    case "$tgt" in "$canon_target"/*) die "version in use (exe) by pid $(basename "$(dirname "$exe")"); refusing" ;; esac
done
for maps in /proc/[0-9]*/maps; do
    if grep -qF "$canon_target/" "$maps" 2>/dev/null; then
        die "version in use (mapped libs) by pid $(basename "$(dirname "$maps")"); refusing"
    fi
done

rm -rf "$TARGET"
log "removed $TARGET"
if [ -L "$BASE/current" ] && [ "$(readlink "$BASE/current")" = "$DEPLOY_ID" ]; then
    # Keep a usable current pointer when another managed version remains.
    # Do not leave a dangling current symlink just because the active
    # version was removed.
    remaining="$(find "$BASE" -mindepth 1 -maxdepth 1 -type d \
        ! -name current ! -name .install.lock ! -name '.staging-*' \
        -printf '%f\n' | sort -V | tail -1 || true)"
    if [ -n "$remaining" ] && [ -f "$BASE/$remaining/VERSION" ]; then
        ln -sfn "$remaining" "$BASE/current.new"
        mv -Tf "$BASE/current.new" "$BASE/current"
        log "current -> $remaining (remaining version)"
    else
        rm -f "$BASE/current"
        log "removed current symlink (-> $DEPLOY_ID)"
    fi
fi
log "done"