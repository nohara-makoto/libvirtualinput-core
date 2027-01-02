# P13a submission draft (English) — review 8297956028

Short, submission-oriented draft for `LizardByte/libvirtualhid` (P13a).
No external upstream post in this unit.  CLA only by owner signature; the agent
does not sign.  AI use disclosed accurately.

## Proposal

Add a per-actuator Switch rumble decode API and a legacy converter to
libvirtualhid, preserving the existing GamepadOutput ABI and default behavior.

- Files: `src/core/report.cpp`, `src/include/libvirtualhid/report.hpp`.
- API: `decode_switch_rumble_components` (left/right low/high) and
  `legacy_convert` (existing 2-motor path).
- Default ABI/behavior unchanged; opt-in API only.

## Bases / status

- Old pinned base: `53e1a949fc0784af716b782ddfa6c647cafd1f05`.
- Current default HEAD: `1c82d77124cdb304c693557c1f3d56455ccd203f`.
- Focused evidence at the old pin: ctest 166/166 original and patched, ABI
  identical, new API test ok, existing API compare ok, ASan/UBSan clean.
- Current-HEAD apply: the patch applies cleanly to `1c82d771...` (only the two
  intended files); `tests/upstream/p13a/run_extended.sh` (PATCH_FILE
  `libvirtualhid-p13a-extended.patch`, 4-file gate) adapts the pinned runner
  to this SHA.
- Current-HEAD focused run (extended upstream regression tests): original
  ctest 199 registered = 198 passed + 1 pre-existing skip; patched ctest
  203 registered = 202 passed + 1 pre-existing skip, including the 4 added
  SwitchRumbleComponentsTest cases
  (per-side/left-only/right-only/stop/invalid/id01/legacy-convert
  cases (quantized 40809; 40000 is a separate direct-converter case because
  the raw grid has no exact 40000).  The 0x73 negative case is valid: the
  decoder accepts low-value codes 0x40–0x72 (probe: 0x73/0x74/0x7F → nullopt,
  0x72 → value), so that EXPECT_FALSE was retained and the public patch/test
  are byte-identical to the tested source.  Patched SwitchRumble filter 4/4;
  ABI and existing-API outputs identical; ASan/UBSan clean.  Logs:
  `tests/upstream/p13a/results/p13a_extended_*`; summary
  `p13a_extended_summary.md`; SHA-256 in
  `tests/upstream/p13a/MANIFEST.sha256`.

## Public context / direct 2-command proof

- The management-web fix is independent of this upstream patch.  Current public
  v3 package:
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`
  (tag `webfix-8297956028-r1`; local build manifest `9e02e026...` is the OCI
  archive/index alias).  Canonical public core:
  `nohara-makoto/libvirtualinput-core` main
  `d85367ebd4c431fd7e3538925c8d250c0a7b5d9a`.
- Direct virtual-device proof (public core build, two commands):
  1. `target/debug/vinputd --socket "$VINPUT_SOCKET" &`
  2. `target/debug/vinputctl demo` →
     `created device 1 at /dev/input/event1000` / `destroyed device 1`.
  This proves direct virtual-device create/destroy; it is not a P13 rumble
  measurement and does not replace the focused upstream tests.
- Known constraints: opt-in API only; default ABI/behavior unchanged; no broad
  rewrite; CLA only by owner signature; AI use disclosed; no external upstream
  post in this unit; no GPU retest.

## License / process

- libvirtualhid: MIT core + SAL boundary; test harness MPL-2.0.
- Fork/branch at current HEAD; reapply the minimal patch; run focused tests;
  preserve default behavior; no broad rewrite.  CLA only owner signature.
- No external upstream post in this unit.

- Root plain `ls` vs LD_PRELOAD (separate from `vinputctl demo`): plain
  `/bin/ls -ld /dev/input /dev/uinput` fails with ENOENT (no kernel input
  devices); with the preload,
  `VINPUT_MODE=virtual LD_PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so /bin/ls -ld /dev/input /dev/uinput`
  shows the virtual nodes.  This is the direct 2-command explanation, not a
  `vinputctl demo` run.
