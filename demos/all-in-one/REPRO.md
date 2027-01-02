# Reproduce / clean distribution recipe

This tree is the clean source/recipe for the fixed AIO image and its public
package reference.  It contains the Containerfile, entrypoint, launcher/scripts,
payload menu entries, source ledger, license texts, and strict file manifests.
It does not contain private review ledgers, raw logs, real data, old public2/
v0.1.0, host-specific paths, or private AIO history.

## 1. Fixed artifact and package reference

- Fixed local build/acceptance image:
  `localhost/libvirtualinput-aio:fixed-8293814597`
  ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  manifest digest `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`,
  38 layers (9 public base + 29 new AIO layers), runtime 462/467, main 432 /
  MWS 78 / optional 30, entrypoint SHA-256
  `a4a97abfcbaaf90d4c58a312bfe8c69aca70e06cfcbcd557699fc03d67ae1fb7`.
- Package reference:
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  (amd64/linux, 38 layers).  This registry manifest digest differs from the
  local fixed manifest digest above; do not assume local/transport/registry
  digests are identical.  The local digest is not a registry manifest.
- The package is a push/copy of the fixed image, not a rebuild.  The fixed
  image config/diffIDs are the acceptance artifact; do not relabel or rebuild
  it to change them.  Source repo status: public (commit
  `fbafeffbe018b6ebdac454a89a117bdedc016e91`; 5 commits/81 files at that
  source, fixed-image correspondence).  Current public HEAD is a later
  doc-only sync (runtime files unchanged); manifest checker PASS at HEAD).
  GHCR package status: public — an
  empty-authfile anonymous pull succeeded.  Image ID
  `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
  amd64/linux, 38 layers, registry manifest
  `sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`,
  and equal config/labels/ordered diffIDs to the fixed image.  OCI public
  TRUE; anonymous pull ATTESTED.  The package API/link is 403/404 (token
  scope/unlinked) in this environment, so the anonymous pull is the public
  verification.  A stable plain tag is added only if it points to the same
  digest; the existing staging tag points to the same digest.  No scope
  addition/credential collection/other repository changes were made.

## 2. Clean source and manifests

- Clean allowlist: `Containerfile.aio`, `aio-entrypoint.sh`, `launcher/`,
  `config/`, `apps/`, `scripts/`, `tests/`, public docs, `NOTICE.md`,
  `DATA-CONTRACT.md`, `README.md`, `README.ja.md`, `LICENSE`/`licenses/`,
  `REPRO.md`, `docs/SOURCE-PROVENANCE.md`, and the two manifests.
- `CLEAN-MANIFEST.sha256`: `mode sha256 path` for every tracked file except
  the manifest itself; it includes `REPRO-MANIFEST.tsv`.
- `REPRO-MANIFEST.tsv`: `kind name path sha256 size_bytes note` for every
  tracked file except the two manifests; it carries the explicit
  self-exclusion comment.
- Regenerate with the manifest helper/checker for this tree, then run the
  strict checker over all tracked paths.  The checker proves full coverage,
  exact SHA-256/size, tracked mode, field shape, and self-exclusion.  It does
  not rely on a self-reported "updated" claim.

## 3. Build / verify

```sh
podman build -f Containerfile.aio -t localhost/libvirtualinput-aio:dev .
```

Rootless, normal user; the two public immutable base digests are multi-stage
inputs.  No host devices/privileged mode.  Default CPU/libx264; GPU is a
separate optional profile.  The fixed image is not rebuilt for the package
push; the push copies it.

Static checks and mocks:

```sh
scripts/aio-preflight.sh ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790
tests/mocks/run_aio_mocks.sh ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790
sh tests/aio_manifest_check_test.sh
python3 scripts/aio-manifest-check.py --root .
```

The mocks cover 12 lifecycle cases (54 assertions) with stubbed commands and
no real demo stack.  The CPU full-stack 29/0 and the focused GPU standard
editable/1-port AV PASS were measured on the fixed image; do not repeat the
full GPU/CPU suites for this packaging task.

## 4. Source correspondence / provenance

`docs/SOURCE-PROVENANCE.md` records:

- Fixed-image generation commit `06656537117d63ae9dc202836cb1bd80c9b71d40`.
- 26 local COPY files (19 file sources + 7 files under `apps/desktop/t7g`).
- Three files reverted to that commit's bytes: `launcher/quickstart-pair.py`,
  `launcher/stack-unified.sh`, `launcher/session-unified.sh`.  All 26 local
  COPY sources now match the fixed image SHA-256 (verified with
  `podman run --user 0 --entrypoint sha256sum`).
- The only build-relevant Containerfile difference is the intentional public
  `org.opencontainers.image.source` value; runtime COPY bodies are identical.
  Comments are documentation, not build inputs.  If a build-time source ever
  differs, the real image hash is canonical and the corresponding source is
  recorded.

The Containerfile public source label maps to this repository.  The fixed
acceptance image retains its original source label/config as provenance; do
not modify/rebuild the fixed image to change its config/diffIDs.

## 5. Package staging / registry

- Package reference:
  `ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`.
- Source repo is public (image source commit `fbafeffbe018b6ebdac454a89a117bdedc016e91`;
  5 commits/81 files at that source, fixed-image correspondence).  Current
  public HEAD is a later doc-only sync (runtime files unchanged); manifest
  checker PASS at HEAD.  The GHCR package is public; an
  empty-authfile anonymous pull succeeded.  Image ID `a0ac7d49...`,
  amd64/linux, 38 layers, registry manifest `sha256:d93b4c94...`, and equal
  config/labels/ordered diffIDs to the fixed image.  OCI public TRUE;
  anonymous pull ATTESTED.  Package API/link is 403/404 (token scope/unlinked)
  in this environment; the anonymous pull is the public verification.  A
  stable plain tag is added only if it points to the same digest; the existing
  staging tag points to the same digest.  No scope addition/credential
  collection/other repository changes were made.
- Package API/link is 403/404 (token scope/unlinked) in this environment;
  the empty-authfile anonymous pull is the public verification.  Do not push
  to another package or change other repositories/permissions.

## 6. Source / licenses / NOTICE

- `NOTICE.md` records the public 2-container inputs, component licenses,
  Debian runtime packages, and source-provision conditions.
- Canonical public source: Core —
  https://github.com/nohara-makoto/libvirtualinput-core ; this AIO clean
  source — https://github.com/nohara-makoto/libvirtualinput-aio-demo .
  NOTICE.md and docs/FILE-LICENSES.md record the license/source correspondence.
- `licenses/` contains the main full texts (MPL-2.0, GPL-3.0, MIT,
  libvirtualhid license/SAL mapping).  `docs/FILE-LICENSES.md` maps the rest
  to image copyright files.
- `docs/B4-AUDIT.md` summarizes the fixed image layer/package/hygiene audit,
  the 26-file source correspondence, and the 9 base + 29 new layer inventory.
- `docs/B4-SOURCE-LEDGER.txt` / `docs/B4-SOURCE-SUMMARY.md` record the
  pinned Debian snapshot `20261231T000000Z`, signed `.dsc`/orig/debian
  URIs and SHA-256, and the 16-package source ledger.
- `docs/aio-package-delta.txt` records the 30-package binary delta
  (16 existing + 14 OpenSSH closure), including sudo
  `1.9.16p2-3+deb13u9`.
- Source provision: use the pinned snapshot, verify `.dsc` signatures/
  checksums with the Debian archive keyring, then download only the recorded
  URIs and verify each SHA-256.  Do not substitute another mirror/snapshot.
  The AIO tree carries no old full source/log archives, private keys,
  certificates, credentials, or original container volumes.

## 7. Publication boundary

- This clean source repo is public (image source commit
  `fbafeffbe018b6ebdac454a89a117bdedc016e91`; 5 commits/81 files at that
  source, fixed-image correspondence).  Current public HEAD is a later
  doc-only sync (runtime files unchanged); manifest checker PASS at HEAD.
  The package reference is the GHCR digest above.  The GHCR
  package is public; an empty-authfile anonymous pull succeeded with image ID
  `a0ac7d49...`, amd64/linux, 38 layers, registry manifest
  `sha256:d93b4c94...`, and equal config/labels/ordered diffIDs to the fixed
  image.  OCI public TRUE; anonymous pull ATTESTED.  Package API/link is
  403/404 (token scope/unlinked) in this environment; the anonymous pull is
  the public verification.  No scope addition/credential collection/other
  repository changes.  No public/upstream post is made here.
- If a public rebuild is needed, map the OCI source label to this public repo
  and document it; do not silently modify or rebuild the fixed acceptance
  image.
## Canonical entry / demos

The canonical public entry point for the AIO demo source/recipe is the public
core repository's `demos/all-in-one/`:
https://github.com/nohara-makoto/libvirtualinput-core/tree/main/demos/all-in-one

This repository remains the clean AIO source/compatibility tree.  The public
core `demos/all-in-one` includes this clean tree plus the management-web fix
recipe (`fix-web/`; candidate local/pending Dot confirmation, not a new public
package).  The Core v0.1.0 product/distribution remains this repository's
parent core release.
