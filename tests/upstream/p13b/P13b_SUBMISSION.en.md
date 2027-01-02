# P13b submission draft (English) — review 8297956028

Short, submission-oriented draft for `SunshineStream/Sunshine` (P13b).
No external upstream post in this unit.  CLA only by owner signature; the agent
does not sign.  AI use disclosed accurately.

## Proposal

Add an opt-in Switch Pro evdev legacy rumble mode to Sunshine, mapping Linux
evdev FF_RUMBLE through libvirtualhid per-actuator decode to the existing
Moonlight low/high slots before deduplication.

- Files: `src/config.h`, `src/config.cpp`,
  `src/platform/virtualhid_input.cpp`,
  `tests/unit/platform/test_virtualhid_input.cpp`.
- Mode: `switch_rumble_mode` (`frequency_bands` default, `evdev_legacy`
  opt-in); Linux-only; default/non-Linux/other device models unchanged.

## Bases / status

- Old pinned base: `63d35f702ee9e362e43263742981836ec0710384`
  (Sunshine), libvirtualhid `53e1a949fc0784af716b782ddfa6c647cafd1f05`.
- Current default HEAD: `ae1f07048efcce70a7a5cc4d50ba274eb185f621`
  (both LizardByte/Sunshine and SunshineStream/Sunshine).
- Focused evidence at the old pin: SwitchRumble 6/4 → 10/10, VirtualHid 58/58.
- Current-HEAD apply: the adapted patch applies cleanly to `ae1f0704...`
  (4 intended files, 342 insertions); P13a applies cleanly to
  `1c82d771...` (2 files).  `tests/upstream/p13b/apply_check_current_head.sh`
  performs this apply-check and verifies the changed file sets.
- Stock-pin current-HEAD verification (libvirtualhid
  `499147a1a9ae5bdc5264a088e3dd7fa3f1c0d6c2`, the pin in Sunshine
  `package-lock.cmake` L70-81): baseline with P13a plus the P13b config/test
  hunks and the dispatch wiring reverted gives a real behavioral RED —
  SwitchRumble 6/10 pass / 4 integration failures, VirtualHid 54/58 pass /
  the same 4 failures (not a compile/API error).  With the full P13b patch:
  SwitchRumble 10/10 and VirtualHid 58/58.  The old pinned build workflow is
  obsolete; no broader full-build claim is made.  P13b depends on the unmerged
  P13a API and is not independently buildable without it.
- Old-pin focused evidence remains: SwitchRumble 6/4 → 10/10, VirtualHid 58/58
  at the old SHAs.

## Integration / process

- Include the standard management-web fix version/candidate status, the
  canonical public core source, and the real public OCI v3 URL
  (`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`,
  tag `webfix-8297956028-r1`; local build manifest `9e02e026...` is the OCI
  archive/index alias); canonical public core main
  `deaa3a0eec07a32747ae71f1e768218d941ae1e0`.  The fix candidate is a new
  tag on the existing public package, not a new public package.
- Direct virtual-device proof (public core build, two commands):
  1. `target/debug/vinputd --socket "$VINPUT_SOCKET" &`
  2. `target/debug/vinputctl demo` →
     `created device 1 at /dev/input/event1000` / `destroyed device 1`.
  This proves direct virtual-device create/destroy; it is not a P13 rumble
  measurement.
- Known constraints: opt-in `evdev_legacy` only; default `frequency_bands` and
  non-Linux/other devices unchanged; Linux-only; no broad rewrite; CLA only by
  owner signature; AI use disclosed; no external upstream post in this unit;
  no GPU retest.
- Distinguish general gamepad success from P13 rumble patch proof.
- Fork/branch at current HEAD; reapply the minimal patch (with P13a); run
  focused tests; preserve default behavior; no broad rewrite.  CLA only owner
  signature.  No external upstream post in this unit.

- Root plain `ls` vs LD_PRELOAD (separate from `vinputctl demo`): plain
  `/bin/ls -ld /dev/input /dev/uinput` fails with ENOENT (no kernel input
  devices); with the preload,
  `VINPUT_MODE=virtual LD_PRELOAD=/opt/libvirtualinput/current/lib/libvinput-preload.so /bin/ls -ld /dev/input /dev/uinput`
  shows the virtual nodes.  This is the direct 2-command explanation, not a
  `vinputctl demo` run.
