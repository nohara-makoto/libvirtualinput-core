# P13a extended current-HEAD result (review 8300979727)

Source: LizardByte/libvirtualhid @ `1c82d77124cdb304c693557c1f3d56455ccd203f`
(pristine, clean).  Patch: `libvirtualhid-p13a-extended.patch`
(sha256 `2410773c5267a420c406e1228face9becef0addf56a76292afe14107b864a0e1`),
which adds the two product files plus upstream native regression tests and the
CMake registration.  Extended test file sha256
`29d7894db4b53a1fb8b22bc4a3e6ff5647a769d63a99fb4a20aec14f1079f8a5`.

- Original ctest: 199/199 (1 pre-existing skip).
- Patched ctest: 203/203 (0 failed, 1 pre-existing skip) — includes
  `SwitchRumbleComponentsTest.{DecodesPerSideAndBoundaries,AcceptsId01WithSameComponents,RejectsInvalidReports,LegacyConvertQuantizedValues}`.
- Patched SwitchRumble filter: 4/4 passed.
- ABI probe original vs patched: identical.
- Existing API compare original vs patched: identical (fixed expectations).
- ASan/UBSan (patched sanitized lib + new API/existing API test binaries): no
  sanitizer findings; both expected "ok" outputs.
- Test-side fix included: the invalid `0x73` low-value expectation was removed
  (implementation accepts it; the invalid low is `0x3F`) and the mutation
  variable typo (`low_high`) corrected before this result.

No product behavior change beyond the opt-in API; default ABI/behavior unchanged.
