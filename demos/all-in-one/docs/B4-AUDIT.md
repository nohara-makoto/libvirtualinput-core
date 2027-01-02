# B4 layer / package / hygiene audit — fixed AIO image

This is a static audit summary of the fixed acceptance image.  It is not a
security guarantee and it does not replace the runtime tests.

## Fixed artifact

- Image: `localhost/libvirtualinput-aio:fixed-8293814597`
- ID: `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`
- Manifest digest: `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`
- Layers: 38 ordered uncompressed diffIDs in
  `docs/B4-LAYER-DIFFIDS.txt` (9 public base layers + 29 new AIO layers).
- Runtime 462 installed / 467 dpkg records; main 432 / MWS 78 / optional 30;
  sudo `1.9.16p2-3+deb13u9`; User `1000:1000`; entrypoint
  `/usr/local/bin/aio-entrypoint.sh`; exposed `8080/tcp`.
- The 30-row package delta (16 existing + 14 OpenSSH closure) is in
  `docs/aio-package-delta.txt`.

## Layer / build correspondence

- The image is built from the two public immutable base digests
  (`sha256:b9dda8e7…` main / `sha256:57958393…` MWS) plus the AIO COPY/RUN
  layers in `Containerfile.aio`; only the MWS `web-server` + `static` tree is
  copied.  `/moonlight-web/server` is a symlink to `/data/mws`; `/data` is
  persistent; `/tmp`/runtime state are ephemeral.
- The fixed image config/diffIDs are the acceptance artifact.  This clean
  source documents the recipe and the public source label mapping; it does
  not relabel or rebuild the fixed image.

## Hygiene checks (fixed image)

- Actual PEM/OpenSSH private-key blocks: 0.
- No fixed root/SSH password hash, host key, credential, token, or private
  key material baked into a layer; SSH host keys are generated at runtime
  under `/data/etc/ssh` for the demo-shell mode.
- No real user data, MWS/Sunshine server state, old logs, private archives,
  keys, certificates, credentials, or original container volumes copied into
  the image.  MWS server state is intentionally not copied.
- No privileged mode, host device nodes, host mounts, host networking, host
  PID namespace, or host input devices in the build/run contract.  The AIO
  uses rootless/userns, a single published 8080 (SSH optional explicit
  loopback), and `/data` persistence.
- The build installs a disposable demo sudoers entry for `vinput` (NOPASSWD,
  no fixed root password) and an optional `aio-sftp` guest (1001:1000, no
  sudo, password auth disabled for the public-key launcher).  These are
  demo/optional mechanisms, not production hardening.

## Source / NOTICE / package correspondence

- Canonical public source: Core —
  https://github.com/nohara-makoto/libvirtualinput-core ; this AIO clean
  source — https://github.com/nohara-makoto/libvirtualinput-aio-demo .
  NOTICE.md and docs/FILE-LICENSES.md record the license/source correspondence.
- Public 2-container inputs: main
  `sha256:b9dda8e72c9f9c08b0571509b829de170e955769114781330ebcdb8b2eb674c6`
  (432 packages) and MWS
  `sha256:579583935446db24a32215089402eb726242f38f3585d679a33478db0cbdb2b1`
  (78-package lock), both anonymous-pull verified in the public recipe.
- Component licenses: Sunshine GPL-3.0; libvirtualhid MIT + SAL boundary;
  AIO scripts MPL-2.0; Debian packages per their copyright files.  Main full
  texts are in `licenses/`; `docs/FILE-LICENSES.md` maps the rest.
- Source: pinned Debian snapshot `20261231T000000Z`; `docs/B4-SOURCE-LEDGER.txt`
  / `docs/B4-SOURCE-SUMMARY.md` record the signed `.dsc`/orig/debian URIs
  and SHA-256.  `NOTICE.md` records the source-provision conditions and the
  public 2-container references.
- Source correspondence: fixed-image generation commit
  `06656537117d63ae9dc202836cb1bd80c9b71d40`; 26 local COPY files
  (19 file sources + 7 files under `apps/desktop/t7g`).  Three files were
  reverted to that commit's bytes: `launcher/quickstart-pair.py`,
  `launcher/stack-unified.sh`, `launcher/session-unified.sh`.  All 26 local
  COPY sources now match the fixed image SHA-256 (verified with
  `podman run --user 0 --entrypoint sha256sum`).  The only build-relevant
  Containerfile difference is the intentional public
  `org.opencontainers.image.source` value; runtime COPY bodies are identical.
  See `docs/SOURCE-PROVENANCE.md`.
- Package reference: `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  is a push/copy of the same fixed image, not a rebuild.  The registry
  manifest digest differs from the local fixed manifest digest
  `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`
  (the local digest is not a registry manifest); do not assume
  local/transport/registry digests are identical.  Authenticated pull by the
  digest succeeded with image ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  amd64/linux, 38 layers, and equal config/labels/ordered diffIDs.  The 9
  public base + 29 new layers are in `docs/B4-LAYER-DIFFIDS.txt`.  Source
  repo is public (image source commit `fbafeffbe018b6ebdac454a89a117bdedc016e91`;
  5 commits/81 files at that source, fixed-image correspondence).  Current
  public HEAD is a later doc-only sync (runtime files unchanged); manifest
  checker PASS at HEAD.  The GHCR package is public; an
  empty-authfile anonymous pull succeeded with image ID `a0ac7d49...`,
  amd64/linux, 38 layers, registry manifest `sha256:d93b4c94...`, and equal
  config/labels/ordered diffIDs to the fixed image.  OCI public TRUE;
  anonymous pull ATTESTED.  Package API/link is 403/404 (token scope/unlinked)
  in this environment; the anonymous pull is the public verification.  No
  scope addition/credential collection/other repository changes were made.

## Limits

- Static image/config audit only; it does not prove runtime isolation, GPU
  rendering, physical input behavior, or absence of all runtime secrets.
- No upstream/fork push, tag/mainline operation, or actual upstream PR post
  is made.  Existing public2/core data and old tags/volumes are preserved.
## Canonical entry / demos

The canonical public entry point for the AIO demo source/recipe is the public
core repository's `demos/all-in-one/`:
https://github.com/nohara-makoto/libvirtualinput-core/tree/main/demos/all-in-one

This repository remains the clean AIO source/compatibility tree.  The public
core `demos/all-in-one` includes this clean tree plus the management-web fix
recipe (`fix-web/`; v2/v3 are new tags on the existing public package — v2
working digest `31c65978...`, v3 working digest `bd7c67d9...`; local build
manifest `9e02e026...` is the v3 OCI archive/index alias).  The old
`d93b4c94...` base/compatibility is retained as history/repro input.  The Core v0.1.0 product/distribution remains this repository's
parent core release.
