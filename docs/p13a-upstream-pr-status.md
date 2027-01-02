# P13a upstream PR status (public facts, as of 2027-01-02)

- LizardByte/libvirtualhid PR #270: **OPEN / non-draft / NOT merged**.
  https://github.com/LizardByte/libvirtualhid/pull/270
- Base: `master` @ `1c82d77124cdb304c693557c1f3d56455ccd203f`.
- Head: `nohara-makoto/libvirtualhid:per-side-switch-rumble`
  @ `bc4c62bfd526deb772c5f86dced34d2663668d43`.
- Changed files: 4 (+202/-0): `src/core/report.cpp`,
  `src/include/libvirtualhid/report.hpp`, `tests/CMakeLists.txt`,
  `tests/unit/test_switch_rumble_components.cpp`.
- The necessary fork `nohara-makoto/libvirtualhid` is accepted/preserved
  (PR open).
- The 0x73 negative case was re-verified: the decoder accepts low-value
  0x40–0x72; probe 0x3F/0x73/0x74/0x7F → nullopt, 0x72 → value.  The
  `EXPECT_FALSE` is valid and was retained; the earlier "removed" wording was
  corrected.  Strict counts: original ctest 199 registered = 198 passed + 1
  pre-existing skip; patched 203 registered = 202 passed + 1 skip.
- No merge claim; upstream response/CI/merge are not asserted here.
  (CLA/signature status is tracked in the PR, not in this public document.)
- SonarQube Cloud S6009 (test file, line ~15) was fixed minimally in the
  same PR: `hex(std::string_view)` with an explicit `std::string` for the
  2-char `std::stoul` argument.  Focused 4/4 and ctest 203/203 (1 skip) were
  re-run; the new Sonar analysis is pending and is not asserted.
- P13b (Sunshine) is a separate PR, awaiting P13a merge/API commits.  Current
  same-pin evidence: 6/10 → 10/10 and 54/58 → 58/58 with the same 4 failures
  overlapping; no unbuildable Sunshine PR was created.
- Private evidence/ledger state is handled out-of-band (not documented here);
  public images/trial data/LFM3 unchanged; no deletions.
