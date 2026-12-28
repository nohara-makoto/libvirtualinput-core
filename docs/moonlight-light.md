# Moonlight Integration (Light)

Moonlight is a client/streaming client, not a libvirtualinput Core dependency.
Core provides virtual input devices; Moonlight consumes the desktop/game stream
and sends input back through Sunshine/the host session. The Wayland/Labwc
desktop is RC3/preview; real-frame E2E and acceptance are manual until a human
records results.

## Connection/pairing

- Use the normal Sunshine Web UI PIN (or the displayed pairing PIN) with
  Moonlight GUI/CLI. Do not rely on an automated `-0` PIN stdin path as the
  primary procedure; that path has been BLOCKED in the investigation.
- Typical endpoints: control `host:47984`, base/stream `host:47989`, Web UI
  `https://host:47990/welcome`, UDP 47998/47999/48000, TCP 48010 (exact ports
  depend on configuration). Use placeholders/generic values in public docs.
- Pair once per client/environment; keep pairing/state scoped and backed up.
  Do not commit pairing codes/certs/user data.

## Streaming/input/acceptance

- Choose resolution/refresh/codec within what the host/client/GPU supports;
  1080p60 is the baseline example; 1440p/4K/120Hz are available-only/experimental.
- Verify video/audio, keyboard/mouse, gamepad, FF/vibration, motion, glxgears/
  vkcube, menus, disconnect/reconnect, container restart recovery, and high
  modes. See `docs/rc3-manual-acceptance.md` for the 13 manual items (all
  MANUAL TEST REQUIRED until results are recorded).
- The independent FFmpeg NVENC 6h30m24s durability is not a Sunshine/Moonlight
  real-delivery test. Do not claim 6.5h continuous real delivery from it.
- Server-side mode/capture/encoder initialization PASS is not a substitute for
  Moonlight real reception/input/audio.

## Maturity/limits

- The Wayland/Labwc desktop is RC3/preview; human acceptance is required before
  stable promotion.
- No formal Moonlight/Sunshine/Steam/Proton compatibility guarantee; P13c L4
  real communication and P14 LED output remain unverified/blocked.
- The Core tarball does not bundle Moonlight/Sunshine/NVIDIA/GPU components.
- `LD_PRELOAD`/shim scope is not a security sandbox.
