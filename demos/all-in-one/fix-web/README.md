# Management-web fix recipe (review 8297956028, candidate local)

This directory is the reproducible recipe for the Sunshine management-web
asset fix candidate.  It adds the complete upstream-standard web dist from the
exact Sunshine pin `30662b32a06664afcef4a06b81cb0cbc7593e9d7` to the fixed
AIO base; it does not rebuild the Sunshine binary/libvirtualinput and does not
replace the old public digest/tag.

- Build: `podman build -f Containerfile.fix-web-v2 -t localhost/libvirtualinput-aio:fix-web-8297956028-v2 .`
- Candidate v2 ID: `b7d1954217c55d8c0bcf1c270afdae35840a4a67c977ff30a3824f16da9aa46e`
  (fixed base ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  38 → 40 layers, base prefix equal; `podman diff` only adds
  `/opt/sunshine-patched/assets`; `/usr/bin/sunshine` and
  `/usr/local/bin/aio-entrypoint.sh` hashes identical).
- Web dist: 78 files incl. `web-MANIFEST.sha256`, `_AIO-SOURCE.txt`,
  `_AIO-NOTICE.md`; index 578 bytes, 22 locales, 19 images, 33 JS/CSS.
- Static preflight: `web-asset-preflight.sh /opt/sunshine-patched/assets/web`
  (PASS 78 files; build manifest check OK).
- Isolated CPU tests: RED fixed base root `200/0` (bug reproduced); GREEN
  candidate root `200/578`, title Sunshine, JS/CSS 200, admin menu visible,
  `/api/config` 200 JSON, 0 console/page errors; data-retention restart with
  the same volume preserved the pair/host ID (`fresh_setup=0`).
- Harness-limited (not product): quickstart keyboard/mouse hit a
  `_open_keyboard` NameError; focused input was BLOCKED (token file absent);
  one-cycle observer reported `UNCLASSIFIED_SEND` for binary sends.  These are
  existing harness/token/file limitations, not web-fix regressions.
- Not published: the candidate is local; real publication (new tag/digest of
  the existing public package, no new package) is only after Dot confirms.
  GPU not run for this web fix.  Old public digest/tag unchanged.
