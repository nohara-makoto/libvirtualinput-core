# demos/all-in-one — standard AIO (canonical demo entry)

This directory is the canonical public demo source/recipe for the standard
all-in-one AIO (Core + Sunshine/Moonlight/MWS + desktop/apps).  It contains the
clean public AIO source/recipe and the management-web fix recipe under
`fix-web/` (v2 published; v3 adds the license audit/notice layer).

- One-line launch / quickstart: see the clean AIO README/REPRO in this directory
  and the public AIO repository
  (https://github.com/nohara-makoto/libvirtualinput-aio-demo).  The fixed public
  OCI package is
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c94...` (old
  base, unchanged).  The management-web fixes are new tags on that same
  package: v2 `webfix-8297956028` (manifest `31c65978...`) and v3
  `webfix-8297956028-r1` (public working digest `bd7c67d9...`; local build
  manifest `9e02e026...` is the OCI archive/index alias); see
  `fix-web/README.md`.
- The fix recipe builds a candidate from the fixed base with the complete
  upstream-standard Sunshine web dist (pin 30662b32...).  v2 is the minimal
  web layer; v3 adds `web-THIRD-PARTY-NOTICES.md`, the updated notice/source,
  and `web-build/` pinned build inputs.  The default `Containerfile.fix-web-v2`
  `ARG BASE_IMAGE` is the public digest `d93b4c94...`; the exact local v2 base
  config ID `a0ac7d49...` can be passed separately for local reproduction.
- Static preflight/manifests: `web-asset-preflight.sh` separates default verify
  from `--generate`/`--force-generate` (modified/extra files fail; existing
  manifests are not overwritten).  `demos/all-in-one/CLEAN-MANIFEST.sha256` and
  `REPRO-MANIFEST.tsv` include the full `fix-web/` tree (86 entries each) and
  pass the real manifest checker (167 tracked / 166 CLEAN / 165 REPRO).
- Isolated CPU 1-cycle: v2 (published) quickstart AV-only PASS (59.52 fps,
  900 frames, audio delivered) and focused PASS (token `lvi5e1dbf`, mouse
  positive 13.054 vs negative 0.482); v3 quickstart AV-only PASS (58.69 fps,
  887 frames, audio delivered) and focused PASS (token `lvi4e23f3`, mouse
  positive 13.054 vs negative 0.483); menu glmark2/vkcube/gamepad OK, woof
  UNC (no prompt/no send), results OK.  The focused harness is the strict
  keyboard/mouse evidence (real key clicks, terminal token read, mouse
  positive/negative frame deltas); the quickstart AV-only covers video/audio.
  The canonical `tests/playwright/stream.py` aliases `_open_keyboard` to
  `_enable_physical_keyboard`, fixing the old quickstart input NameError; the
  strict PASS is not DOM-only.  GPU not run; no binary/libvirtualinput rebuild.
- This tree is the canonical entry; the public AIO repository remains the clean
  AIO source/compatibility tree.  Private data/logs/secrets are not included.
  See `docs/REPOSITORY-MIGRATION-LEDGER.md` for the canonical/import/active-
  obsolete classification and the worker/AGENTS/automation switch.