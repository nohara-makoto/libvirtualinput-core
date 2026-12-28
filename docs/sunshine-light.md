# Sunshine Integration (Light)

Sunshine is an application/streaming server, not a libvirtualinput Core
dependency. The Core library provides virtual input devices; Sunshine can use
them for keyboard/mouse/gamepad/FF/motion inputs inside a desktop/session. The
Wayland/Labwc desktop and patched Sunshine are RC3/preview/experimental.

## What Core provides / does not

- Core: virtual input devices, C ABI, preload/udev shims, persistent devices,
  FF/motion where supported, non-privileged operation.
- Not Core: kernel HID/USB/evdev creation, a desktop compositor, a capture
  pipeline, NVENC, or a formal Sunshine/Steam/Proton compatibility guarantee.
- The experimental OCI image may bundle patched Sunshine (P13a/P13b) and other
  third-party components; those have separate licenses/terms. The Core tarball
  does not bundle the Sunshine binary or NVIDIA libraries.

## Integration options

1. **Host/session input**: run a producer (application or `vinputctl`/test
   producer) inside the session that creates virtual devices; run Sunshine in
   the same session/container with the preload/shim scope configured. Use
   `vinputctl run`/persistent devices for reproducible setups.
2. **OCI desktop preview**: use the RC3 image/entrypoint (Wayland/Xorg) and the
   documented GPU/NVENC profile; keep non-root/cap-drop/CDI principles. The
   image is preview and requires human Moonlight acceptance.
3. **P13 Switch Pro rumble**: the experimental `switch_rumble_mode=evdev_legacy`
   option maps Left/Right motors on Linux Switch Pro; default stock behavior is
   unchanged. This is an experimental compatibility option, not an upstream
   merge/formal guarantee.

## Build/use notes

- Build patched Sunshine from the pinned upstream/patches with the documented
  procedure if you need the experimental behavior; do not assume a prebuilt
  binary is included in the Core tarball.
- NVENC/GPU requires a compatible host driver/GPU/CDI; the Core tarball does not
  bundle NVIDIA/CUDA userspace. Use host-provided stacks.
- Audio/input/lifecycle: PipeWire/virtual audio, device persistence, and
  container restart behavior are documented in the OCI/examples docs; test them
  for your deployment.
- Licenses: Sunshine is GPL-3.0-only; libvirtualhid is MIT/SAL scope;
  labwc-menu-generator GPL-2.0; Freedoom/Woof GPL assets; see `THIRD-PARTY-NOTICES.md`.

## Maturity / limitations

- P13a/P13b are experimental compatibility work, not upstream merges/formal
  Core features.
- P13c L4 (real communication) and Moonlight real delivery via `-0` are
  BLOCKED/MANUAL; normal Web UI PIN + GUI/CLI is the manual path.
- P14 LED output generation is unverified; FF/motion/audio/game compatibility
  is application/path dependent.
- The Wayland/Labwc desktop is RC3/preview; human acceptance is required before
  stable promotion. No formal Sunshine/Steam/Proton compatibility claim.
