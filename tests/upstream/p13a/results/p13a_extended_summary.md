# P13a extended current-HEAD result (review 8300979727)

Source: LizardByte/libvirtualhid @ `1c82d77124cdb304c693557c1f3d56455ccd203f`
(pristine, clean).  Patch: `libvirtualhid-p13a-extended.patch`
(sha256 `dd41ec95b1eb5fe158f3d710118b10b16623c0ffc63679bd1d954a0bde7f2ecc`),
which adds the two product files plus upstream native regression tests and the
CMake registration.  Extended test file sha256
`1848f081a0b7bee14a31e9cf62eea82b75a567921963e3949ca5f2ec9dc19ce1`.

- Original ctest: 199 registered = 198 passed + 1 pre-existing skip.
- Patched ctest: 203 registered = 202 passed + 1 pre-existing skip — includes
  `SwitchRumbleComponentsTest.{DecodesPerSideAndBoundaries,AcceptsId01WithSameComponents,RejectsInvalidReports,LegacyConvertQuantizedValues}`.
- Patched SwitchRumble filter: 4/4 passed.
- ABI probe original vs patched: identical.
- Existing API compare original vs patched: identical (fixed expectations).
- ASan/UBSan (patched sanitized lib + new API/existing API test binaries): no
  sanitizer findings; both expected "ok" outputs.
- `0x73` re-verified: the decoder accepts low-value codes 0x40–0x72; probe
  results are 0x3F/0x73/0x74/0x7F → nullopt and 0x72 → HAS_VALUE.  The
  `RejectsInvalidReports` 0x73 EXPECT_FALSE is therefore valid and was
  retained (not removed); the public patch/test are byte-identical to the
  tested source.  Earlier wording claiming removal was corrected.  Current
  focused rerun: 4/4; full ctest 203 registered = 202 passed + 1 skip.
- SonarQube Cloud S6009 fix (upstream PR #270 follow-up, head
  `bc4c62bfd526deb772c5f86dced34d2663668d43`): `hex(std::string_view)` with
  an explicit `std::string` for the 2-char `std::stoul` argument; focused
  4/4 and ctest 203/203 (1 skip) re-run.  New Sonar analysis is pending and
  is not asserted.

No product behavior change beyond the opt-in API; default ABI/behavior unchanged.
