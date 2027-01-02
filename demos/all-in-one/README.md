# demos/all-in-one — standard AIO (canonical demo entry)

This directory is the canonical public demo source/recipe for the standard
all-in-one AIO (Core + Sunshine/Moonlight/MWS + desktop/apps).  It contains the
clean public AIO source/recipe and the management-web fix recipe under
`fix-web/` (v2 published; v3 adds the license audit/notice layer).

- One-line launch / quickstart: see the clean AIO README/REPRO in this directory
  and the public AIO repository
  (https://github.com/nohara-makoto/libvirtualinput-aio-demo).  Current
  recommended: v3 `webfix-8297956028-r1` (public working digest
  `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`;
  tag or full digest); v2 `webfix-8297956028` (public working manifest
  `31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`).
  The original public base `d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  remains public as history/repro input (fix-web build base), not as the
  current recommendation.  Local build manifest `9e02e026...` is the v3 OCI
  archive/index alias, not a public manifest digest; see `fix-web/README.md`.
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
  pass the real manifest checker (168 tracked / 167 CLEAN / 166 REPRO).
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

## Google Cloud Shell quickstart (detailed notes)

Owner manual smoke (2027-01-02 21:37-21:38 JST, Google Cloud Shell): the
public AIO CPU image ran with the same command as the top-level README:

```bash
docker run --rm -d --name lvi-cloud-demo \
  -p 127.0.0.1:8080:8080 \
  -v lvi-cloud-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo:latest

docker logs -f lvi-cloud-demo
```
Wait for `LVI_READY`, Ctrl+C the log follow (the container keeps running with
`-d`), open Cloud Shell Web Preview port 8080, then `demo/demo`.  The owner
reported it started smoothly but was heavy, with the gamepad and Doom working.
This is an owner-reported manual smoke, not collected CPU/frame/GPU/FF data and
not a formal support/performance/FF claim.

Cloud Shell constraints (official docs):
- HTTP Web Preview with user-restricted HTTPS; short-time technical validation.
- Ephemeral VM/volume; `$HOME` about 5 GB; CPU only; no privileged mode/device
  passthrough.  Docker here is rootful; rootless is a separate proof.
- See the official Using Web Preview / How Cloud Shell Works pages.
No personal Cloud Shell image/URL/account/IP is included.

## SSH/SFTP /data import (optional)

SSH/SFTP is optional and off by default.  See `docs/SFTP-IMPORT.md` for the
built-in demo-shell and the separate public-key-only `aio-sftp` guest.
`/data/apps` (1000:1000, writable by `vinput`) is the import/executable path;
the `aio-sftp` guest (1001:1000, no sudo) cannot write it and uploads to
`/data/incoming` instead, which `vinput` then copies/edits into `/data/apps`.
For localhost-only tests use the public v3/latest digest
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`
(tag `webfix-8297956028-r1`); if a localhost tag is used it must resolve to
that same digest.  Launch Type2 AppImages from the streamed desktop terminal
(the desktop session terminal) via
`/usr/local/bin/aio-consumer-run ... --appimage-extract-and-run`, not from a
non-graphical SSH/host shell when desktop integration is required.

- This tree is the canonical entry; the public AIO repository remains the clean
  AIO source/compatibility tree.  Private data/logs/secrets are not included.
  See `docs/REPOSITORY-MIGRATION-LEDGER.md` for the canonical/import/active-
  obsolete classification and the worker/AGENTS/automation switch.