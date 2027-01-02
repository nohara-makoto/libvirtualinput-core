# Public core sync / private master inventory — review 8297500253 (private ledger)

Status: public core doc-only updates; v0.1.0 tag/assets unchanged; OCI package
remains unpublished/private until anonymous verification.  No private history
is copied wholesale into the public repo.

## Inventory

- Public core main: `3fa60f38ea6fcf94dae4358547eb1fc0b719e52e`.
- Public core v0.1.0: `707b364ea9eca147a0155507ab142d0a6fc0e4ac` (unchanged).
- Private core master: `fcf48e7907f276bd843f19fdcf9a694fae800a23`.
- Private master vs public main: 902 files, +104500/−34250.  The bulk is
  private test results, private audit/handoff docs, private tools/examples,
  and internal evidence.  No wholesale private history or raw logs are copied.
- Targeted ABI/build/notice inventory: CMakeLists removes private P23c test
  entries; THIRD-PARTY-NOTICES moves license paths to private
  `docs/release-evidence/sbom/licenses/` and changes the libvirtualhid runtime
  statement for the later private master; docs/distribution.md removes the
  public-candidate sanitization/glibc section; docs/known-limitations.md adds
  a compatibility.md pointer and removes private notes;
  docs/public-compatibility-summary.md is deleted in the private master.
  These are private-master/evidence-specific or historical public-candidate
  prep, not v0.1.0 public-core facts; the public core keeps its own
  `licenses/` paths and v0.1.0 notice.  README/ja/CHANGELOG were curated for
  current public status; the remaining private-specific diffs were not copied.
- Existing v0.1.0 tag/assets are not changed.  Public doc-only commits are
  made on main after v0.1.0.

## Public doc updates

- README.md / README.ja.md: Wayland/Labwc RC3 is preview/experimental;
  native Moonlight reception is not measured in the document and the desktop
  is not promoted to stable; OCI package publication is not
  anonymous-verified and remains unpublished/private; the AIO browser real
  acceptance is not conflated with RC3 native Moonlight.
- CHANGELOG.md: v0.1.0 maturity/publication scope and the Unreleased section
  are updated to the current public status; historical release entries remain
  history.
- This sync doc records the inventory and the OCI status.
- Other detailed limitation docs remain preview/experimental and do not claim
  native Moonlight acceptance.

## OCI status

- GHCR package `ghcr.io/nohara-makoto/libvirtualinput-aio-demo` remains
  private.  Anonymous manifest/pull with an empty authfile return 401; the API
  `read:packages` 403 / PATCH 404 blocks a CLI visibility change.
- Exact settings URL/needed operation:
  `https://github.com/users/nohara-makoto/packages/container/libvirtualinput-aio-demo/settings`
  — set visibility to public (optionally connect the repository/canonical
  link), then verify an empty-authfile anonymous pull, compare registry
  manifest/config/platform/38 ordered diffIDs, and sync README/REPRO/B4-AUDIT.
- OCI public FALSE; anonymous pull NOT ATTESTED.  No scope addition/credential
  collection/other repository changes; no push to another package.

## Next

- After the owner performs the package settings change, verify the anonymous
  pull and sync the public docs; report OCI public/anonymous pull true.
- No external upstream post in this unit; P13a/b drafts/fork plan are tracked
  separately in the private AIO ledger.
