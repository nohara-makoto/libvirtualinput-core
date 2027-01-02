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

Old-pin focused evidence (63d35f70 / 53e1a949) remains 6/4 → 10/10 and 58/58.
P13b is not independently buildable without the unmerged P13a API; no claim
beyond these focused filters is made.
