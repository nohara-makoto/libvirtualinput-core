# Proposal: opt-in evdev-compat Switch rumble forwarding in Sunshine

## Problem

When a Linux application uses evdev `FF_RUMBLE` (SDL: strong = left
motor, weak = right motor) against a virtual Switch Pro controller,
libvirtualhid encodes it as per-actuator HD-rumble frames. Sunshine's
`handle_output()` forwards the normalized low/high *band* strengths to
Moonlight. Left-only (40000/0) and right-only (0/40000) therefore both
arrive as 40809/40809, and Sunshine's rumble deduplication then drops
left/right transitions entirely (the second notification is identical to
the first). Left/right independence — the core evdev FF semantics — is
lost on the Switch path only.

## Proposed change

Additive, opt-in (see `sunshine-p13b-switch-rumble.patch`, applies with
`patch -p1` to Sunshine `63d35f702ee9e362e43263742981836ec0710384`
with libvirtualhid `53e1a949` in `third-party/libvirtualhid`):

- New setting `switch_rumble_mode = frequency_bands | evdev_legacy`
  (default `frequency_bands`; omitting the setting keeps today's behavior).
- In `src/platform/virtualhid_input.cpp`, compatibility is decided from
  the *actually created* device profile
  (`profile.gamepad_kind == switch_pro`, so `auto` selection is covered)
  and only on Linux (`#ifdef __linux__`).
- Conversion happens before deduplication, using the libvirtualhid
  per-actuator decode API (P13a proposal, prerequisite):
  `decode_switch_rumble_components(output.raw_report)` +
  `legacy_convert()` → left/right motors are placed in the existing
  Moonlight rumble packet low/high slots. Dedupe comparison, cache and
  `make_rumble()` arguments all use the converted values.
- Undecodable raw reports fall back to the existing low/high values with
  a once-per-gamepad warning.

Files changed: `src/config.h`, `src/config.cpp`,
`src/platform/virtualhid_input.cpp`,
`tests/unit/platform/test_virtualhid_input.cpp`.

## Compatibility

- Default mode (`frequency_bands`, including "setting omitted") is
  byte-for-byte the current behavior; native HD-rumble values
  (22251/5213, 22251/14119) are preserved.
- Xbox 360 / DS4 / DualSense and non-Linux backends are untouched.
- No Moonlight protocol change; LED, trigger rumble, motion and
  touchpad handling are unchanged.
- Requires the libvirtualhid per-actuator decode API (P13a). The raw
  report alone cannot prove whether a report originated from evdev FF
  or native HD rumble, which is why this is an explicit user opt-in.

## Design basis

Linux kernel `hid-nintendo.c` + `ff-memless.c` are the reference:
strong/weak map to left/right actuators, amplitude quantization is the
kernel table (40000 → 40809), gain scales magnitudes before encoding.
These semantics are unchanged from 6.12 through 7.4-rc6 (static source
comparison; see `docs/p13c-kernel-compat.md` in the originating repo).

## Tests (upstream-runnable)

The patch includes unit tests in
`tests/unit/platform/test_virtualhid_input.cpp` (fake backend + feedback
queue, production `handle_output` path):

- Per-side conversion table (left/right/both/stop in default and
  evdev modes), continuous left→right→both→stop sequence, dedupe on
  converted values, zero-notification preservation.
- Native HD-rumble preservation in default mode, Xbox 360 unchanged,
  invalid/empty raw-report fallback, id 0x01 vibration area, LED
  subcommand outputs preserved, multi-controller independence,
  `auto`-selected Switch profiles, setting-default behavior.
- Non-Linux expectations are asserted in the same tests (unchanged
  low/high forwarding); execution on non-Linux was not performed by the
  authors — please run the suite on Windows/macOS.

RED/GREEN: with only the config field added, the evdev-mode tests fail
(values remain 40809/40809); with the conversion they pass
(SwitchRumble 10/10, VirtualHid 50/50, full suite 579 passed /
0 failed tests in our environment on 63d35f702; the 30662b32 build has
VirtualHid 58/58. run.sh validates RUN/PASSED dynamically rather than a
fixed count.)

End-to-end evidence (auxiliary, in the originating repository):
`tests/upstream/p13c/` connects a real evdev FF producer through
libvinput-preload/vinputd, the real libvirtualhid UHID backend, the
P13a decode and Sunshine's feedback queue, and additionally executes
the production `send_feedback_msg` plaintext + AES-GCM encryption via a
test-only capture hook. Baseline reproduces the collapse; candidate
fixes it. L1–L3 (to encryption) verified; Moonlight wire receipt (L4)
not verified.

## Limitations / not verified

- Requires the libvirtualhid per-actuator API (P13a) in the submodule.
- DS4/DualSense virtual devices do not gain rumble changes (only the
  Switch Pro profile opts in); separate evdev-FF emulation for those
  profiles in the virtual-device layer is out of scope here.
- Physical controller vibration and a real Moonlight session were not
  exercised.
