#!/usr/bin/env bash
# Static preflight for a Sunshine web dist directory.
# Usage: web-asset-preflight.sh DIST_DIR
set -euo pipefail

DIST=${1:-}
fail() { echo "FAIL: $*" >&2; exit 1; }
[ -n "$DIST" ] || fail "usage: $0 DIST_DIR"
[ -d "$DIST" ] || fail "missing dist directory: $DIST"
[ -s "$DIST/index.html" ] || fail "index.html missing or empty"

python3 - "$DIST" <<'PY'
import hashlib
import os
import re
import sys

root = sys.argv[1]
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
            # <base href="/"> is a document base, not a file asset.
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
    print("FAIL: referenced missing/empty: " + ", ".join(missing), file=sys.stderr)
    sys.exit(1)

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

files = []
for dirpath, _dirnames, filenames in os.walk(root):
    for name in filenames:
        full = os.path.join(dirpath, name)
        rel = os.path.relpath(full, root)
        if rel == "web-MANIFEST.sha256":
            continue
        with open(full, "rb") as f:
            digest = hashlib.sha256(f.read()).hexdigest()
        files.append((rel, digest, os.path.getsize(full)))
files.sort()
manifest = os.environ.get("WEB_MANIFEST_OUT") or os.path.join(root, "web-MANIFEST.sha256")
with open(manifest, "w", encoding="utf-8") as f:
    for rel, digest, _size in files:
        f.write(f"{digest}  {rel}\n")

print(
    f"PASS: {len(files)} files, index={os.path.getsize(index)} bytes, "
    f"locales={len(locales)}, images={len(images)}, js_css={len(js_css)}, "
    f"manifest={manifest}"
)
PY
