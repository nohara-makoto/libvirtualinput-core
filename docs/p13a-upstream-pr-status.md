# P13a upstream PR status (public facts, as of 2027-01-02)

- LizardByte/libvirtualhid PR #270: **OPEN / non-draft / NOT merged**.
  https://github.com/LizardByte/libvirtualhid/pull/270
- Base: `master` @ `1c82d77124cdb304c693557c1f3d56455ccd203f`.
- Head: `nohara-makoto/libvirtualhid:per-side-switch-rumble`
  @ `5abdd887737f2f2a795ddaee560720106daccbe4`.
- Changed files: 4 (+201/-0): `src/core/report.cpp`,
  `src/include/libvirtualhid/report.hpp`, `tests/CMakeLists.txt`,
  `tests/unit/test_switch_rumble_components.cpp`.
- The necessary fork `nohara-makoto/libvirtualhid` is accepted/preserved
  (PR open).
- The 0x73 negative case was re-verified: the decoder accepts low-value
  0x40–0x72; probe 0x3F/0x73/0x74/0x7F → nullopt, 0x72 → value.  The
  `EXPECT_FALSE` is valid and was retained; the earlier "removed" wording was
  corrected.  Strict counts: original ctest 199 registered = 198 passed + 1
  pre-existing skip; patched 203 registered = 202 passed + 1 skip.
- PR CLA assistant comment 8303183368 is unsigned; the owner was notified.
  The agent does not sign CLA/DCO or give legal consent.  Upstream response,
  CI, and merge are monitored by Dot; this document makes **no merge claim**.
- P13b (Sunshine) is a separate PR, awaiting P13a merge/API commits.  Current
  same-pin evidence: 6/10 → 10/10 and 54/58 → 58/58 with the same 4 failures
  overlapping; no unbuildable Sunshine PR was created.
- The private evidence ledger (ID 1519378131) was archived private after
  restore/preservation checks; past reports remain inside it, and future
  working reports go to the private nohara-notebook.  Public images/trial
  data/LFM3 unchanged; no deletions.
