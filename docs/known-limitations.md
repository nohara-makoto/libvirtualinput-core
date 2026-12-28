# Known Limitations

This is a product/integration limitation list, not a security guarantee. Core
v0.1.0 is an independent input virtualization foundation; desktop/OCI/Steam
items are preview/experimental unless explicitly stated.

## Core / platform

- No kernel HID/USB/evdev device creation; libvirtualinput is userspace and
  cannot replace kernel drivers.
- `LD_PRELOAD`/shim scope is limited; it is **not a complete security sandbox**
  and can be bypassed/disabled by privileged/malicious hosts, incompatible
  loaders, statically linked programs, or code avoiding interposed paths.
- Full udev/logind/system-wide virtualization, desktop integration, and automatic
  input redirection are out of scope for Core v0.1.0. SDL2/SDL3 enumeration may
  need a real `/dev/input` or a complete udev shim.
- amd64/i386 client coverage and musl static broker/CLI are supported as
  documented; glibc-shared preload/client compatibility under musl/Alpine must
  be checked separately. Minimal images may lack bash/coreutils/libc pieces.
- i386 has separate client libraries; the broker is amd64. Some 32-bit edge
  cases/test coverage are documented separately; not every kernel/distro/
  container/security-profile combination is guaranteed; test with your target.

## Desktop / streaming (preview/experimental)

- Xorg integration is reference/evaluation; a final `p5_xorg` rerun is required
  before product declaration. Wayland/Labwc desktop is RC3/preview; human
  Moonlight acceptance is required before stable promotion.
- The Core wayland variant/`vinput-wayland` bridge maturity is separate from the
  OCI desktop image maturity. The image is preview/experimental.
- Sunshine/Moonlight/Steam/Proton/Wine/emulator real-world compatibility,
  audio sync, input latency/loss, FF/motion behavior, and game-specific behavior
  are not formally guaranteed. P13c L4 (real communication) and Moonlight
  real delivery via `-0` are BLOCKED/MANUAL; normal Web UI PIN + GUI/CLI is the
  manual path. P14 LED output generation is unverified.
- 1440p/4K/120Hz/high refresh are available-only/experimental; server-side mode
 /capture/encoder initialization PASS is not Moonlight real reception.
- The independent FFmpeg NVENC 6h30m24s durability is not a Sunshine/Moonlight
  real-delivery test. Frame count/throughput/FD were not logged/sampled for that
  run; design values are not reported as measured.
- OCI image third-party components (Sunshine GPL-3.0, libvirtualhid MIT/SAL,
  labwc-menu-generator GPL-2.0, Freedoom/Woof GPL, base OS) are separate and
  have their own licenses/terms; the Core tarball does not bundle them. NVIDIA
  drivers/userspace are not bundled; use host CDI/driver stacks.
- ext-image-copy-capture is not the default (wlr-screencopy SHM used in the
  Wayland preview); notifications/tray/wallpaper/automatic Japanese input are
  not Core v0.1.0 features.

## Testing/evidence

- Full stress/abnormal coverage, TSan/loom/fuzzing/C-ABI completeness, formal
  security audit, and broad real-game/hardware validation are not claimed.
- Some environment-dependent tests are SKIP with a reason; SKIP is not PASS.
- Manual/MANUAL TEST REQUIRED items (Moonlight real stream/input/audio/FF/motion/
  reconnect/restart/high modes) require human results; automated server-side
  initialization does not replace them.
- The public release audit found internal environment information in history/Actions
  artifacts; see the public release audit notes. That is a publication-scope
  blocker, separate from Core functionality. Visibility/Public publication and
  Draft publication are pending the developer's clean-history/artifact cleanup
  and final confirmation.

## Not a sandbox / no warranty

This project is provided as-is under MPL-2.0 and third-party licenses. It is not
a security boundary against a malicious host/admin or a replacement for OS/container
isolation, least privilege, or a sandbox. See `LICENSE`, `THIRD-PARTY-NOTICES.md`,
and `SECURITY.md`.

- Wayland/Labwc minimal images: if `weston-terminal` is absent, the session
  falls back to `xfce4-terminal` when available; if neither exists, the
  desktop autostart is a no-op with a log message (do not assume a terminal).
- NVENC in rootless OCI: use `--group-add keep-groups` and do not set
  `NVIDIA_VISIBLE_DEVICES=void`; otherwise Sunshine may select `libx264`
  (software).  Software encoding is isolation-only.  Host driver/device
  configuration still determines NVENC availability.
