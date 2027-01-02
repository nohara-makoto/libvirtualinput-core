# Management-web fix recipe (review 8297956028; v2 published, v3 license-audit/notice layer)

This directory is the reproducible recipe for the Sunshine management-web
asset fix candidates.  It adds the complete upstream-standard web dist from the
exact Sunshine pin `30662b32a06664afcef4a06b81cb0cbc7593e9d7` to the fixed
AIO base; it does not rebuild the Sunshine binary/libvirtualinput and does not
replace the old public digest/tag.

- Build (default, third-party reproducible):
  `podman build -f Containerfile.fix-web-v2 -t localhost/libvirtualinput-aio:fix-web-8297956028-v3 .`
  The Containerfile defaults `ARG BASE_IMAGE` to the existing public complete
  OCI digest `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  (old public AIO, 38 layers).  The fixed local base config ID used for v2 is
  `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`
  (same image; manifest digest vs config ID).  For exact local reproduction of
  the v2 base, build with
  `--build-arg BASE_IMAGE=localhost/libvirtualinput-aio:fixed-8293814597`
  and verify the resulting config ID/layers separately.
- v2 (published): image ID
  `b7d1954217c55d8c0bcf1c270afdae35840a4a67c977ff30a3824f16da9aa46e`,
  manifest digest `sha256:31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`,
  tag `webfix-8297956028` on the existing public package, 40 layers
  (38 base + 2 web layers), web 78 files.  Published after the review's
  B/C completion; old public digest/tag unchanged; no new package.
- v3 (license audit/notice layer): image ID
  `392c440768e3b740dda0650f63523ff956e8806ca767905a33e70a4f4c1c7bfd`,
  public working manifest digest
  `sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`;
  local build manifest digest `sha256:9e02e0262471dd4544c894190a669a4efa3a71295ee7f74c3513b5147d19cf0c`
  (OCI archive/index alias),
  40 layers, web 79 files.  Built with the default public-digest BASE_IMAGE;
  `podman diff`/layer comparison shows the base 38 layers unchanged and only
  the web/manifest layers changed vs v2 (the audit/notice files).  The v2 tag
  remains; v3 is published as a new tag after verification (old tags/digests
  untouched).
- Web dist/build inputs: `web/` (79 files incl. `web-MANIFEST.sha256`,
  `_AIO-SOURCE.txt`, `_AIO-NOTICE.md`, `web-THIRD-PARTY-NOTICES.md`) and
  `web-build/` (pinned root `package.json`/`package-lock.json` + `README.md`).
  index 578 bytes, 22 locales, 19 images, 33 JS/CSS.  The audit lists the 18
  runtime npm bundle packages (including transitive @intlify/@popperjs/@vue/*)
  and the 8 root dev/build-tooling packages, with license/copyright/source,
  MIT/ISC texts, and the package-lock/package/stats SHA-256 values.  The old
  notice listed only nine direct dependencies; this closes the gap.
- Static preflight: `web-asset-preflight.sh DIST_DIR` (default verify),
  `--generate` (create only when absent), `--force-generate` (explicit
  overwrite).  It separates verification from generation, never overwrites an
  existing manifest on a modified tree, and fails on missing/extra/modified
  files.  Results: built dist PASS 79 files; modified index FAIL; empty/missing
  dir FAIL; `--generate` on an existing manifest FAIL (no overwrite);
  `--force-generate` regenerates and passes.  The Containerfile's
  `sha256sum -c` remains the build-time manifest check.
- Tests: v2 1-cycle (published candidate, isolated rootless CPU) quickstart
  AV-only PASS (59.52 fps, 900 frames, audio delivered) and focused harness
  PASS (exact terminal token `lvi5e1dbf`; mouse positive 13.054 vs negative
  0.482; criteria true); menu glmark2/vkcube/gamepad OK, woof UNC (prompt not
  established, no send); results OK.  v3 1-cycle (local candidate, isolated
  rootless CPU) quickstart AV-only PASS (58.69 fps, 887 frames, audio
  delivered) and focused PASS (token `lvi4e23f3`; mouse positive 13.054 vs
  negative 0.483); menu glmark2/vkcube/gamepad OK, woof UNC; results OK.
  The focused harness is the strict keyboard/mouse evidence (real key clicks,
  terminal token read, mouse positive/negative frame deltas); the quickstart
  AV-only covers video/audio/frame increments.  The canonical
  `tests/playwright/stream.py` now aliases `_open_keyboard` to
  `_enable_physical_keyboard`, fixing the old quickstart input NameError; the
  strict PASS is not DOM-only.  GPU not run for this web fix.
- Harness-limited notes: the older quickstart input path/focus/token blockers
  were harness issues; the v2/v3 focused harness passes with the terminal/token
  setup.  DOM-only sends are not claimed as PASS.  The old
  `_open_keyboard` NameError is fixed in the canonical harness; the strict
  evidence remains the focused harness.
- Publication: v2 is published under the new tag on the existing public OCI
  package; v3 is published under the new tag `webfix-8297956028-r1`
  (public working digest `bd7c67d9...`).  The old public
  digest/tag `d93b4c94...` is unchanged.  No new package; no GPU/OCI full
  rebuild.  The candidate is a minimal web-asset layer build per the review's
  explicit instruction, not a binary/libvirtualinput rebuild.