#!/usr/bin/env bash
# Static preflight / manifest ledger for a Sunshine web dist directory.
#
# Usage:
#   web-asset-preflight.sh DIST_DIR                 verify the existing manifest (default)
#   web-asset-preflight.sh --generate DIST_DIR       create the manifest if absent
#   web-asset-preflight.sh --force-generate DIST_DIR intentionally regenerate/overwrite
#
# Verify and generate are separate: default verify never writes the manifest and
# fails if a listed file changed or an unlisted file exists.  Generation never
# silently overwrites an existing manifest without --force-generate.
set -euo pipefail

MODE=verify
FORCE=0
args=()
for a in "$@"; do
    case "$a" in
        --generate) MODE=generate ;;
        --force-generate) MODE=generate; FORCE=1 ;;
        -h|--help)
            sed -n '2,16p' "$0"
            exit 0
            ;;
        --) break ;;
        *) args+=("$a") ;;
    esac
done
DIST=${args[0]:-}
if [ -z "$DIST" ]; then
    echo "usage: $0 [--generate|--force-generate] DIST_DIR" >&2
    exit 64
fi
if [ ! -d "$DIST" ]; then
    echo "FAIL: missing dist directory: $DIST" >&2
    exit 1
fi
if [ ! -s "$DIST/index.html" ]; then
    echo "FAIL: index.html missing or empty" >&2
    exit 1
fi

MANIFEST="$DIST/web-MANIFEST.sha256"
python3 - "$DIST" "$MODE" "$FORCE" "$MANIFEST" <<'PY'
import hashlib
import os
import re
import sys

root, mode, force_s, manifest_path = sys.argv[1:5]
force = force_s == "1"


def fail(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# Static asset checks (same coverage as the previous preflight).
index = os.path.join(root, "index.html")
with open(index, encoding="utf-8") as f:
    html = f.read()

refs = set()
for pattern in (r'src="([^"]+)"', r'href="([^"]+)"', r'srcset="([^"]+)"'):
    for match in re.finditer(pattern, html, re.I):
        for part in match.group(1).split(","):
            url = part.strip().split(" ")[0]
            if not url or url.startswith(("http://", "https://", "//", "data:", "#")):
                continue
            if url == "/" or url.endswith("/"):
                continue
            refs.add(url)

missing = []
for url in sorted(refs):
    clean = url.split("?", 1)[0].split("#", 1)[0]
    path = clean.lstrip("/") if clean.startswith("/") else clean
    full = os.path.join(root, path)
    if not os.path.isfile(full) or os.path.getsize(full) == 0:
        missing.append(url)
if missing:
    fail("referenced missing/empty: " + ", ".join(missing))

locale_dir = os.path.join(root, "assets", "locale")
locales = sorted(
    name for name in os.listdir(locale_dir)
    if name.endswith(".json") and os.path.isfile(os.path.join(locale_dir, name))
) if os.path.isdir(locale_dir) else []
if not os.path.isfile(os.path.join(locale_dir, "en.json")) or os.path.getsize(os.path.join(locale_dir, "en.json")) == 0:
    fail("assets/locale/en.json missing or empty")
if len(locales) < 20:
    fail(f"too few locale files: {len(locales)}")

image_dir = os.path.join(root, "images")
images = sorted(
    name for name in os.listdir(image_dir)
    if os.path.isfile(os.path.join(image_dir, name))
) if os.path.isdir(image_dir) else []
if not os.path.isfile(os.path.join(image_dir, "sunshine.ico")) or os.path.getsize(os.path.join(image_dir, "sunshine.ico")) == 0:
    fail("images/sunshine.ico missing or empty")
if len(images) < 10:
    fail(f"too few image files: {len(images)}")

assets_dir = os.path.join(root, "assets")
assets = sorted(
    name for name in os.listdir(assets_dir)
    if os.path.isfile(os.path.join(assets_dir, name))
) if os.path.isdir(assets_dir) else []
js_css = [name for name in assets if name.endswith((".js", ".css"))]
if len(js_css) < 20:
    fail(f"too few hashed JS/CSS assets: {len(js_css)}")

# All regular files except the manifest itself.
files = []
for dirpath, _dirnames, filenames in os.walk(root):
    for name in filenames:
        full = os.path.join(dirpath, name)
        rel = os.path.relpath(full, root)
        if rel == os.path.basename(manifest_path):
            continue
        if not os.path.isfile(full):
            continue
        files.append((rel, sha256_file(full), os.path.getsize(full)))
files.sort()
actual_rels = {rel for rel, _digest, _size in files}

if mode == "generate":
    if os.path.exists(manifest_path) and not force:
        fail(f"manifest already exists: {manifest_path} (use --force-generate to overwrite intentionally)")
    with open(manifest_path, "w", encoding="utf-8") as f:
        for rel, digest, _size in files:
            f.write(f"{digest}  {rel}\n")
    print(
        f"GENERATED: {len(files)} files, index={os.path.getsize(index)} bytes, "
        f"locales={len(locales)}, images={len(images)}, js_css={len(js_css)}, "
        f"manifest={manifest_path}"
    )
    raise SystemExit(0)

# Verify mode: exact coverage, hashes and no unlisted/extra files.
if not os.path.isfile(manifest_path):
    fail(f"manifest missing: {manifest_path} (generate with --generate)")

listed = {}
with open(manifest_path, encoding="utf-8") as f:
    for lineno, raw in enumerate(f, 1):
        line = raw.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            fail(f"manifest line {lineno}: expected '<sha256>  <path>'")
        digest, rel = parts[0], parts[1].strip()
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            fail(f"manifest line {lineno}: invalid sha256 {digest!r}")
        if rel in listed:
            fail(f"manifest line {lineno}: duplicate path {rel!r}")
        listed[rel] = digest

for rel, digest in sorted(listed.items()):
    full = os.path.join(root, rel)
    if not os.path.isfile(full):
        fail(f"manifest-listed file missing: {rel}")
    actual = sha256_file(full)
    if actual != digest:
        fail(f"modified file: {rel} (manifest={digest} actual={actual})")

extra = sorted(actual_rels - set(listed))
if extra:
    shown = ", ".join(extra[:20])
    if len(extra) > 20:
        shown += f" ... (+{len(extra) - 20} more)"
    fail(f"files not in manifest (use --force-generate or remove them): {shown}")

print(
    f"PASS: verified {len(listed)} files against {manifest_path}; "
    f"index={os.path.getsize(index)} bytes, locales={len(locales)}, "
    f"images={len(images)}, js_css={len(js_css)}"
)
PY
