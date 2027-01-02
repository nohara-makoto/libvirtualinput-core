# P13b stock-pin verification (review 8300979727)

Resolved sources (separate checkouts/build dirs, recorded, not assumed):

- SunshineStream/Sunshine `ae1f07048efcce70a7a5cc4d50ba274eb185f621`
  (`git rev-parse HEAD^{tree}` recorded per build).
- libvirtualhid stock pin `499147a1a9ae5bdc5264a088e3dd7fa3f1c0d6c2`
  (Sunshine `package-lock.cmake` L70-81), with the P13a 2-file patch applied
  (`lvh-stock-p13a`, dirty=2, HEAD unchanged).
- P13a standalone HEAD `1c82d77124cdb304c693557c1f3d56455ccd203f` is distinct
  and is not the stock pin.

Baseline (real behavioral RED, not compile-missing-API): stock pin + P13a +
P13b `config.cpp`/`config.h`/test-file hunks, with the
`src/platform/virtualhid_input.cpp` dispatch wiring reverted.

- SwitchRumble filter: 6/10 passed, 4 failed
  (`...ConvertsPerSideBeforeDedupe`, `...AppliesToAutoSelectedSwitch`,
  `...HandlesId01AndPreservesLedOutputs`, `...IsIndependentPerController`).
- VirtualHid filter: 54/58 passed, the same 4 failed.

After (stock pin + P13a + full P13b patch, rebuilt and rerun):

- SwitchRumble filter: 10/10 passed.
- VirtualHid filter: 58/58 passed.

Control (same four failures overlap in both filters): 6/10 → 10/10 and
54/58 → 58/58.

Old-pin focused evidence (63d35f70 / 53e1a949) remains 6/4 → 10/10 and 58/58.
P13b is not independently buildable without the unmerged P13a API; no claim
beyond these focused filters is made.

## Reproduction (actual commands)

`apply_check_current_head.sh` only applies/checks the patch file sets against
the pinned sources; it is an apply-check, not the baseline/after experiment.
The experiment used separate checkouts/build dirs:

1. Stock pin + P13a (two product files; HEAD unchanged):
   `git clone https://github.com/LizardByte/libvirtualhid.git lvh-stock-p13a`
   → `git checkout 499147a1a9ae5bdc5264a088e3dd7fa3f1c0d6c2` →
   `git submodule update --init --recursive third-party/lizardbyte-common` →
   `git apply libvirtualhid-p13a-components.patch`.
2. Baseline (no dispatch wiring): on a pristine `ae1f07048efcce70a7a5cc4d50ba274eb185f621`
   Sunshine checkout apply `tests/upstream/p13b/p13b-config-only.patch` and
   `tests/upstream/p13b/p13b-test-only.patch` (config.cpp/config.h + test file),
   then configure/build with
   `-DCPM_libvirtualhid_SOURCE=<stock+p13a checkout>` and
   `cmake --build build-stock --target test_sunshine -j4`, and run
   `build-stock/tests/test_sunshine --gtest_filter='*SwitchRumble*'`
   (6/10, 4 failed) and `... '*VirtualHid*'` (54/58, same 4 failed).
3. After: revert the four patched Sunshine files
   (`git checkout -- src/config.cpp src/config.h src/platform/virtualhid_input.cpp
   tests/unit/platform/test_virtualhid_input.cpp`), apply the full
   `sunshine-p13b-switch-rumble-current.patch`, rebuild, and rerun the same
   filters (10/10 and 58/58).
4. Build logs were written under the build tree (not committed); the counts
   above are the recorded results.  The test-only and config-only patches are
   committed so the baseline split is reproducible without experiment replay.
