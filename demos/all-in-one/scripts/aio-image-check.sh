#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# aio-image-check.sh — B3/B4 checks inside the built AIO image.
#
# Usage: aio-image-check.sh
#
# Verifies:
#   - package count 462 and the exact 30-package delta from the 432-package
#     main image (firefox-esr, freedoom, glmark2-wayland, woof-doom + libs,
#     sudo, and the 14-package OpenSSH closure for demo-shell)
#   - no Wine/Emulators packages or desktop entries/binaries
#   - independent GL (glmark2-wayland) and Vulkan (vkcube) executables,
#     desktop Exec resolution, Freedoom WADs, and the real vkcube
#     --wsi wayland advertisement
#   - menu labels/restored commands and the aio-menu-check fail-closed result
#   - the container is non-root (image USER 1000:1000)
#
# It does not launch a GPU/display or start the demo stack; runtime/rendering
# and real input/FF/gyro remain separate manual/acceptance items.

set -u
fail=0
ok() { printf 'PASS: %s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

count=$(dpkg-query -f '${Package}\n' -W | wc -l)
if [ "$count" = 462 ]; then
    ok "AIO package count 462 (432 base + 30 delta)"
else
    bad "AIO package count=$count (expected 448)"
fi

for p in \
    firefox-esr freedoom glmark2-data glmark2-wayland \
    libevent-2.1-7t64 libfluidsynth3 libinstpatch-1.0-2 libnspr4 \
    libopenal-data libopenal1 libsdl2-net-2.0-0 libxmp4 libyyjson0 \
    timgm6mb-soundfont woof-doom sudo \
    openssh-server openssh-client openssh-sftp-server libcbor0.10 libfido2-1 \
    libsystemd-shared libtext-charwidth-perl libtext-wrapi18n-perl libwrap0 \
    libwtmpdb0 runit-helper sensible-utils systemd ucf; do
    if dpkg-query -W "$p" >/dev/null 2>&1; then
        :
    else
        bad "missing 15-package delta member: $p"
    fi
done

# No Wine/Emulators legacy apps: no packages, desktop entries, or binaries.
for p in wine wine64 wine-stable wine32 wine32:i386 wine64:i386 \
         dosbox dosbox-x emulators gens mednafen snes9x mgba duckstation; do
    if dpkg-query -W "$p" >/dev/null 2>&1; then
        bad "unexpected Wine/Emulators package: $p"
    fi
done
for b in wine wine64 winecfg emulators dosbox snes9x mgba duckstation; do
    if command -v "$b" >/dev/null 2>&1; then
        bad "unexpected Wine/Emulators binary: $b"
    fi
done
for f in /usr/share/applications/*.desktop /usr/share/applications/t7g/*.desktop; do
    case "$f" in
        *wine*|*emulator*|*dosbox*|*snes9x*|*mgba*|*duckstation*)
            bad "unexpected Wine/Emulators desktop entry: $f"
            ;;
    esac
done

# B3: restored apps, independent GL/Vulkan, desktop/WAD/vkcube args, menu.
tmp_menu=$(mktemp /tmp/aio-menu-check.XXXXXX.xml) || { bad "mktemp failed"; tmp_menu=""; }
if [ -n "$tmp_menu" ]; then
    if python3 /usr/local/bin/labwc-menu-pipe.py full > "$tmp_menu" &&
       python3 /usr/local/bin/aio-menu-check.py --root / --menu "$tmp_menu"; then
        ok "B3 menu/apps/desktop/WAD/vkcube --wsi wayland (GL and Vulkan independent)"
    else
        bad "B3 menu/apps/desktop/WAD/vkcube check"
    fi
    rm -f "$tmp_menu"
else
    bad "B3 menu generation temp file"
fi

# B1: MWS durable-state schema helper present/compiles and entrypoint uses it.
if [ -x /usr/local/bin/aio-mws-state-check.py ]; then
    ok "MWS state-check helper present/executable"
else
    bad "MWS state-check helper missing/not executable"
fi
if python3 -c 'import py_compile; py_compile.compile("/usr/local/bin/aio-mws-state-check.py", cfile="/tmp/aio-mws-state-check.pyc", doraise=True)'; then
    ok "MWS state-check helper compiles"
else
    bad "MWS state-check helper compile"
fi
if grep -q "aio-mws-state-check.py" /usr/local/bin/aio-entrypoint.sh; then
    ok "entrypoint wires MWS state-check"
else
    bad "entrypoint does not wire MWS state-check"
fi

if [ "$(id -u)" = 1000 ]; then
    ok "runtime non-root uid 1000"
else
    bad "unexpected uid=$(id -u) (expected 1000)"
fi

if [ "$fail" -eq 0 ]; then
    echo "AIO_IMAGE_CHECK_OK"
    exit 0
fi
echo "AIO_IMAGE_CHECK_FAIL"
exit 1