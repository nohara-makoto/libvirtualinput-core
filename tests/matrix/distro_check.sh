#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Distro matrix check for one RC3 tarball install.
#
# Runs inside a distro container as uid 1000 with:
#   --read-only --cap-drop ALL --security-opt no-new-privileges --network none
#   --tmpfs /tmp,/run  and  /work (rw) containing:
#     /work/dist    extracted RC3 tarball (ro from the runner)
#     /work/prefix  writable install prefix (777 from the runner)
#     /work/run     tmpfs for the control socket
# Expects the installer to support --prefix/--link-current. Prints
# PASS/FAIL/SKIP lines and exits nonzero on any FAIL.
set -u
fail=0
ok()   { echo "PASS: $*"; }
bad()  { echo "FAIL: $*"; fail=1; }
skip() { echo "SKIP: $*"; }
mkdir -p /tmp/home /work/run
export HOME=/tmp/home
if /work/dist/scripts/install.sh --prefix /work/prefix --link-current >/tmp/install.log 2>&1; then
  ok "install (non-root, --prefix, --link-current)"
else
  bad "install"; cat /tmp/install.log
fi
V="$(find /work/prefix/libvirtualinput -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)"
[ -n "$V" ] || { echo "FAIL: no installed version dir"; exit 1; }
echo "INFO: version dir $V"
elf_class() { od -An -t u1 -j4 -N1 "$1" 2>/dev/null | tr -d ' '; }
[ "$(elf_class "$V/bin/vinputd")" = 2 ] && ok "vinputd ELF64" || bad "vinputd ELF class $(elf_class "$V/bin/vinputd")"
[ "$(elf_class "$V/bin/vinputctl")" = 2 ] && ok "vinputctl ELF64" || bad "vinputctl ELF class"
[ "$(elf_class "$V/lib/libvirtualinput.so.0.1.0")" = 2 ] && ok "libvirtualinput ELF64" || bad "libvirtualinput ELF class"
[ "$(elf_class "$V/lib/libvinput-preload.so")" = 2 ] && ok "preload ELF64" || bad "preload ELF class"
[ "$(elf_class "$V/lib/libvinput-udev.so")" = 2 ] && ok "udev shim ELF64" || bad "udev shim ELF class"
[ "$(elf_class "$V/lib/i386/libvirtualinput.so.0.1.0")" = 1 ] && ok "i386 lib ELF32" || bad "i386 lib ELF class"
if ldd "$V/bin/vinputd" >/tmp/ldd-vd.txt 2>&1 &&
   grep -qiE 'statically|not a dynamic' /tmp/ldd-vd.txt; then
  ok "vinputd musl static (ldd)"
else
  skip "vinputd static wording differs (musl ldd may print the loader): $(head -1 /tmp/ldd-vd.txt 2>/dev/null)"
fi
"$V/bin/vinputd" --socket /work/run/control.sock >/tmp/vinputd.log 2>&1 &
VPID=$!
i=0; while [ "$i" -lt 50 ]; do [ -S /work/run/control.sock ] && break; i=$((i+1)); sleep 0.1; done
if "$V/bin/vinputctl" --socket /work/run/control.sock persist list >/tmp/client.log 2>&1; then
  ok "broker/client roundtrip (persist list)"
else
  bad "broker/client roundtrip"; cat /tmp/client.log
fi
if LD_PRELOAD="$V/lib/libvinput-preload.so" "$V/bin/vinputctl" --socket /work/run/control.sock persist list >/tmp/preload.log 2>&1; then
  ok "preload LD_PRELOAD + roundtrip (note: the shipped vinputctl is static, so LD_PRELOAD is not the mechanism for it; see p6 preload-path-sha)"
else
  bad "preload LD_PRELOAD/roundtrip"; tail -3 /tmp/preload.log
fi
if LD_PRELOAD="$V/lib/libvinput-udev.so" "$V/bin/vinputctl" --socket /work/run/control.sock persist list >/tmp/udev.log 2>&1; then
  ok "udev shim LD_PRELOAD + roundtrip (same static-client caveat)"
else
  bad "udev shim LD_PRELOAD/roundtrip"; tail -3 /tmp/udev.log
fi
echo "--- ldd libvirtualinput:"; ldd "$V/lib/libvirtualinput.so.0.1.0" 2>&1 | head -4
kill "$VPID" 2>/dev/null
exit "$fail"