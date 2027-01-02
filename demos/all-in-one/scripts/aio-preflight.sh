#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# aio-preflight.sh — static/rootless build preflight for the All-in-One image.
#
# Usage: scripts/aio-preflight.sh <image>
#
# Checks (no demo stack start, no host privileges/devices):
#   - image config: non-root 1000:1000, AIO entrypoint, exposed 8080, labels
#   - script syntax and reusable helpers present
#   - fresh /data skeleton ownership/writability, /home/vinput and
#     /moonlight-web/server symlinks, and the entrypoint preflight mode
#   - no copied MWS server state/credentials/keys/logs in the copied paths
#   - MWS binary ldd resolution, package counts (main 432 / MWS 78 basis)
#   - documented one-command run flags (CPU/libx264 default, no host devices)
#
# Exit 0 only if all checks pass; otherwise prints FAIL and exits 1.

set -u
IMG="${1:-}"
if [ -z "$IMG" ]; then
    echo "usage: $0 <image>" >&2
    exit 64
fi
fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }
run() { "$@" || bad "command failed: $*"; }

echo "=== AIO static preflight: $IMG ==="
podman image inspect "$IMG" >/dev/null 2>&1 || { echo "FAIL: image not found: $IMG"; exit 1; }

# --- image config -------------------------------------------------------------
USER_VAL=$(podman image inspect "$IMG" --format '{{.Config.User}}' 2>/dev/null)
ENTRY=$(podman image inspect "$IMG" --format '{{json .Config.Entrypoint}}' 2>/dev/null)
EXPOSE=$(podman image inspect "$IMG" --format '{{json .Config.ExposedPorts}}' 2>/dev/null)
MAIN_DIGEST=$(podman image inspect "$IMG" --format '{{index .Config.Labels "org.libvirtualinput.main_platform_digest"}}' 2>/dev/null)
MWS_DIGEST=$(podman image inspect "$IMG" --format '{{index .Config.Labels "org.libvirtualinput.mws_platform_digest"}}' 2>/dev/null)
[ "$USER_VAL" = "1000:1000" ] && ok "user 1000:1000" || bad "user=$USER_VAL (expected 1000:1000)"
case "$ENTRY" in
    *aio-entrypoint.sh*) ok "AIO entrypoint" ;;
    *) bad "entrypoint=$ENTRY" ;;
esac
case "$EXPOSE" in
    *8080/tcp*) ok "exposes 8080/tcp" ;;
    *) bad "exposed ports=$EXPOSE" ;;
esac
case "$MAIN_DIGEST" in
    sha256:*) ok "main platform digest label" ;;
    *) bad "main digest label missing" ;;
esac
case "$MWS_DIGEST" in
    sha256:*) ok "MWS platform digest label" ;;
    *) bad "MWS digest label missing" ;;
esac

# --- syntax / helper presence --------------------------------------------------
run podman run --rm --pull=never --entrypoint sh "$IMG" -c '
set -e
sh -n /usr/local/bin/aio-entrypoint.sh
sh -n /usr/local/bin/demo-setup-https.sh
sh -n /usr/local/bin/aio-preflight.sh
test -x /moonlight-web/web-server
test -d /moonlight-web/static
test -L /home/vinput
test -L /moonlight-web/server
test -x /usr/local/bin/stack-unified.sh
test -x /usr/local/bin/quickstart-pair.py
echo HELPER_OK'
[ $? -eq 0 ] && ok "scripts/helpers/syntax" || bad "script/helper check"

# --- fresh /data layout and symlinks in a transient rootless container ---------
WORK="${AIO_PREFLIGHT_WORK:-${TMPDIR:-/tmp}}"
mkdir -p "$WORK" || exit 1
TMP=$(mktemp -d "$WORK/aio-preflight.XXXXXX") || exit 1
VOL="aio-preflight-$$"
podman volume create "$VOL" >/dev/null || exit 1
trap 'podman volume rm -f "$VOL" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
# A fresh named volume copies the image /data skeleton (owned 1000) up; this
# also exercises the named-volume empty-init path without bind-mount UID noise.
# Preflight mode only: no stack/MWS/demo start.
    podman run \
    --user 1000:1000 \
    --cap-drop=ALL \
    --security-opt no-new-privileges \
    --read-only \
    --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" \
    -e LVI_AIO_PREFLIGHT=1 \
    --entrypoint /usr/local/bin/aio-entrypoint.sh \
    "$IMG" >"$WORK/aio-preflight.out" 2>&1
if [ $? -eq 0 ] && grep -q 'preflight OK' "$WORK/aio-preflight.out"; then
    ok "fresh /data layout + entrypoint preflight"
else
    bad "fresh /data layout/preflight"
    sed -n '1,80p' "$WORK/aio-preflight.out"
fi
# Layout/ownership assertions inside the same transient container.
podman run --rm --user 1000:1000 --read-only \
    --tmpfs /tmp:rw,exec,nosuid,nodev,size=256m \
    -v "$VOL:/data:rw" \
    --entrypoint /bin/sh "$IMG" -c '
set -e
for d in /data/home /data/sunshine /data/mws /data/apps /data/steam; do
    test -d "$d"
    test -w "$d"
done
test "$(readlink /home/vinput)" = "/data/home"
test "$(readlink /moonlight-web/server)" = "/data/mws"
test ! -e /data/sunshine/cert
test ! -e /data/sunshine/pkey
test ! -e /data/mws/server.db
echo LAYOUT_OK' >"$WORK/aio-layout.out" 2>&1
if [ $? -eq 0 ] && grep -q LAYOUT_OK "$WORK/aio-layout.out"; then
    ok "layout/symlinks/fresh-data assertions"
else
    bad "layout/symlinks/fresh-data assertions"
    cat "$WORK/aio-layout.out"
fi

# --- no copied server state/credentials/keys/logs in the copied paths -----------
podman run --rm --pull=never --entrypoint /bin/sh "$IMG" -c '
set -e
bad=0
# The copied application/static must not carry server state or key material.
find /moonlight-web/static -maxdepth 3 \( -name "*.pem" -o -name "*.key" -o -name "*.p12" -o -name "*.log" -o -name "cert*" -o -name "pkey*" \) -print | grep . && bad=1
test ! -e /data/sunshine/cert
test ! -e /data/sunshine/pkey
test ! -e /data/mws/server.db
exit $bad' >"$WORK/aio-hygiene.out" 2>&1
if [ $? -eq 0 ]; then ok "no copied server state/keys/logs in copied paths"; else bad "copied state/keys/logs"; cat "$WORK/aio-hygiene.out"; fi

# --- MWS 78-package subset / ldd / base payload --------------------------------
MWS_PLATFORM="sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f"
if podman run --rm --pull=never --entrypoint /bin/sh \
    "ghcr.io/nohara-makoto/libvirtualinput-demo-web@$MWS_PLATFORM" -c '
set -e
dpkg-query -f "${Package}\n" -W 2>/dev/null | wc -l' >"$WORK/aio-mws-pkgs.out" 2>&1; then
    MWS_PKGS=$(tr -d ' \n' <"$WORK/aio-mws-pkgs.out")
    if [ "${MWS_PKGS:-0}" -eq 78 ]; then
        ok "MWS platform package count = 78"
    else
        bad "MWS package count=$MWS_PKGS (expected 78)"
    fi
else
    bad "MWS 78-package count check failed (image not available locally?)"
    cat "$WORK/aio-mws-pkgs.out"
fi
podman run --rm --pull=never --entrypoint /bin/sh "$IMG" -c '
set -e
ldd /moonlight-web/web-server > /tmp/ldd.txt 2>&1 || true
if grep -q "not found" /tmp/ldd.txt; then
    echo "LDD_MISSING"
    grep "not found" /tmp/ldd.txt
    exit 1
fi
MAIN_PKGS=$(dpkg-query -f "${Package}\n" -W 2>/dev/null | wc -l)
echo "MAIN_PACKAGES=$MAIN_PKGS"
test "$MAIN_PKGS" -ge 432
echo LDD_OK' >"$WORK/aio-ldd.out" 2>&1
if [ $? -eq 0 ] && grep -q LDD_OK "$WORK/aio-ldd.out"; then
    ok "MWS ldd resolves; main package count >= 432"
    grep 'MAIN_PACKAGES=' "$WORK/aio-ldd.out"
else
    bad "MWS ldd/package count"
    cat "$WORK/aio-ldd.out"
fi

# --- restored apps, menu entries, generator-absence fallback, patched scripts --
podman run --rm --pull=never --entrypoint /bin/sh "$IMG" -c '
set -e
fail=0
for p in /usr/games/woof \
         /usr/share/games/doom/freedoom1.wad /usr/share/games/doom/freedoom2.wad \
         /usr/bin/glmark2-wayland /usr/bin/vkcube /usr/bin/firefox-esr \
         /usr/local/bin/gamepad_tester /usr/bin/thunar /usr/bin/xfce4-terminal; do
    if [ ! -e "$p" ]; then echo "MISSING $p"; fail=1; fi
done
for f in /usr/share/applications/t7g/*.desktop; do
    exe=$(sed -n "s/^Exec=//p" "$f" | head -1 | awk "{print \$1}")
    case "$exe" in
        /usr/local/bin/aio-consumer-run) test -x "$exe" || { echo "NO WRAPPER $f"; fail=1; } ;;
        *) command -v "$exe" >/dev/null 2>&1 || test -x "$exe" || { echo "NO EXE $f: $exe"; fail=1; } ;;
    esac
done
# patched runtime files and entrypoint contract
test -x /usr/local/bin/demo-cert.sh
test -x /usr/local/bin/aio-mws-run.sh
grep -q "cd /moonlight-web" /usr/local/bin/aio-mws-run.sh
grep -q "LVI_RUNTIME_STATE" /usr/local/bin/stack-unified.sh
grep -q "aio-sunshine-conf-merge.sh" /usr/local/bin/stack-unified.sh
test -x /usr/local/bin/aio-sunshine-conf-merge.sh
grep -q "managed-by: aio-entrypoint" /usr/local/bin/aio-sunshine-conf-merge.sh
grep -q "aio-merge-menu.py" /usr/local/bin/session-unified.sh
grep -q "labwc-menu-generator" /usr/local/bin/labwc-menu-pipe.py
grep -q "LVI_MODE" /usr/local/bin/aio-entrypoint.sh
grep -q "LVI_ENCODER" /usr/local/bin/aio-entrypoint.sh
grep -q "LVI_FINAL_MODE" /usr/local/bin/aio-entrypoint.sh
grep -q "mode/encoder mismatch" /usr/local/bin/aio-entrypoint.sh
grep -q "before stack start" /usr/local/bin/aio-entrypoint.sh
grep -q "aio-init-complete" /usr/local/bin/aio-entrypoint.sh
grep -q "pair.ok" /usr/local/bin/aio-entrypoint.sh
if grep -q "cd /moonlight-web/server" /usr/local/bin/aio-entrypoint.sh; then echo "OLD MWS CWD"; fail=1; fi
if grep -q "\${ _timeout" /usr/local/bin/aio-entrypoint.sh; then echo "BAD SUBSTITUTION"; fail=1; fi
# menu helper with generator absent: static items + restored games/GL/Vulkan
python3 /usr/local/bin/labwc-menu-pipe.py full > /tmp/menu.xml
for label in Terminal Files "Web Browser" "Gamepad Test" \
             "Woof! Freedoom Phase 1" "glmark2 Wayland" vkcube; do
    grep -Fq "label=\"$label\"" /tmp/menu.xml || { echo "MISSING MENU $label"; fail=1; }
done
exit $fail
' >"$WORK/aio-apps-menu.out" 2>&1
if [ $? -eq 0 ]; then
    ok "restored apps/menu entries/generator-absence fallback/static items/patched scripts"
    cat "$WORK/aio-apps-menu.out"
else
    bad "apps/menu/patched scripts"
    cat "$WORK/aio-apps-menu.out"
fi

# --- real demo certificate generation-only in a temporary dir (no stack) ------
podman run --rm --pull=never --entrypoint /bin/sh "$IMG" -c '
set -e
d=$(mktemp -d)
/usr/local/bin/demo-cert.sh "$d" >/dev/null
openssl x509 -in "$d/cert" -noout -ext basicConstraints | grep -q "CA:FALSE"
openssl x509 -in "$d/cert" -noout -ext extendedKeyUsage | grep -Eq "serverAuth|TLS Web Server Authentication"
openssl x509 -in "$d/cert" -noout -ext subjectAltName | grep -q "DNS:localhost"
openssl x509 -in "$d/cert" -noout -ext subjectAltName | grep -q "IP Address:127.0.0.1"
certpub=$(openssl x509 -in "$d/cert" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum)
keypub=$(openssl pkey -in "$d/pkey" -pubout -outform DER | sha256sum)
[ "$certpub" = "$keypub" ]
openssl verify -CAfile "$d/cert" -partial_chain "$d/cert" >/dev/null
[ "$(stat -c %a "$d/pkey")" = 600 ]
if /usr/local/bin/demo-cert.sh "$d" >/dev/null 2>&1; then echo "OVERWRITE ALLOWED"; exit 1; fi
echo CERT_GEN_OK
' >"$WORK/aio-cert.out" 2>&1
if [ $? -eq 0 ]; then ok "real cert generate-only/SAN/CA:FALSE/key match/0600/no-overwrite"; cat "$WORK/aio-cert.out"; else bad "certificate generation validation"; cat "$WORK/aio-cert.out"; fi

# --- B3/B4 image check: independent GL/Vulkan, 15-package delta, no Wine/Emulators,
#     restored apps/desktop/WAD/vkcube args, menu, non-root -----------------
podman run --rm --pull=never --entrypoint /usr/local/bin/aio-image-check.sh "$IMG" \
    >"$WORK/aio-image-check.out" 2>&1
if [ $? -eq 0 ]; then
    ok "B3/B4 image check (independent GL+Vulkan, 15-package delta, no Wine/Emulators, menu/apps/desktop/WAD/vkcube args, non-root)"
    cat "$WORK/aio-image-check.out"
else
    bad "B3/B4 image check"
    cat "$WORK/aio-image-check.out"
fi

# --- documented run contract -------------------------------------------------
cat <<'EOF'
INFO: documented run (CPU/libx264 default, loopback, one published port):
  podman run --rm --name lvi-demo \
    --cap-drop=ALL --security-opt no-new-privileges \
    -p 127.0.0.1:18080:8080 \
    -v libvirtualinput-data:/data \
    <AIO-image>
No host device nodes, privileged mode, host networking, or rootful podman.
EOF
[ "$fail" -eq 0 ] && { echo "AIO_PREFLIGHT_PASS"; exit 0; } || { echo "AIO_PREFLIGHT_FAIL"; exit 1; }