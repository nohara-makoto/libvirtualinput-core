# Proposal: per-actuator Switch rumble decode API for libvirtualhid

## Problem

`decode_switch_rumble_report` collapses a Switch Pro HD-rumble report to
one strength per frequency band (low/high), taking the maximum across the
two actuators. Linux evdev `FF_RUMBLE` semantics (as used by SDL and by
the kernel `hid-nintendo` driver) are per-actuator: the strong magnitude
drives the left actuator and the weak magnitude the right actuator.
The band-max projection loses that information: a left-only effect
(40000/0) and a right-only effect (0/40000) both decode to
low=40809/high=40809, so consumers cannot tell them apart (and, in
Sunshine, deduplication then swallows left/right transitions).

The raw output report remains the authoritative source. What is missing
is a public, opt-in decode that exposes the four per-actuator/per-band
amplitudes without changing the existing API.

## Proposed change

Additive only (see `libvirtualhid-p13a-components.patch`, applies with
`patch -p1` to `53e1a949fc0784af716b782ddfa6c647cafd1f05`):

- `lvh::reports::SwitchRumbleComponents {left_low, left_high, right_low, right_high}`
- `lvh::reports::decode_switch_rumble_components(report)`
  returns `std::nullopt` for invalid reports (id not 0x01/0x10, size < 10,
  or either actuator frame invalid)
- `lvh::reports::SwitchRumbleLegacyMotors {left, right}` and
  `lvh::reports::legacy_convert(components)` (opt-in two-motor reduction:
  left = max(left_low, left_high), right = max(right_low, right_high))

Files changed: `src/include/libvirtualhid/report.hpp`,
`src/core/report.cpp` (declarations in `lvh::reports`, implementations
reuse the existing `decode_switch_rumble_frame` and amplitude table).

## Compatibility

- Existing API unchanged: `decode_switch_rumble_report` return values and
  every callback/`GamepadOutput` field keep their current meaning and
  values (verified by a golden output comparison, byte-identical).
- `GamepadOutput` ABI unchanged: sizeof/alignof/all field offsets are
  identical before and after (verified; 72/8 on the test ABI).
- Default behavior of all existing consumers is unchanged; the new API
  is opt-in.

## Design basis (Linux kernel as reference)

Amplitude values, frame layout and quantization follow
`drivers/hid/hid-nintendo.c` (`joycon_rumble_amplitudes`,
`JC_RUMBLE_*`) in Linux 6.12 and remain unchanged through 6.18, 7.3 and
7.4-rc6 (static comparison; 7.4 adds separate Switch 2 code). The
per-actuator split is exactly the kernel's left/right actuator encoding.

## Tests (upstream-runnable)

In `tests/upstream/p13a/` (this repository):

- `p13a_switch_rumble_components_test.cpp` — links the patched
  libvirtualhid and checks the new API against independent fixed golden
  vectors (kernel 8 vectors, symmetric/asymmetric native HD-rumble,
  side/band/amplitude mutations, boundaries, invalid reports).
- `p13a_existing_api_compare.cpp` — checks existing-API outputs against
  fixed expected values, before/after.
- `abi_probe.cpp` — GamepadOutput layout comparison.
- `run.sh` — reproducible build/test (also runs upstream ctest before and
  after the patch; the count is printed/validated dynamically: 166/166 on
  53e1a949, 198/198 on bef56cea, plus ASan/UBSan).

RED/GREEN: the new-API test cannot link before the patch (symbols absent)
and passes after; all pre-existing outputs and tests are unchanged.

## Limitations / not verified

- The API validates report id/size and both actuator frames; it is not a
  complete protocol validation (unlike `parse_output_reports`).
- No physical-device verification is claimed.
- Downstream adoption: Sunshine P13b uses this API behind an explicit
  Linux-only opt-in setting (Switch Pro profiles only); see the Sunshine
  proposal. The dependency order is libvirtualhid first, Sunshine second.
