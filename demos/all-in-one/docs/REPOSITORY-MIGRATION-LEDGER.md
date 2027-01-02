# Repository migration / active-obsolete ledger — review 8298478756

Canonical public upstream: `nohara-makoto/libvirtualinput-core` (public,
ID `R_kgDOWkgwLA`).  The first clean source/recipe/test/docs change for this
review is commit `bcf41ab0f5a467ef2e0e488d2231c13447570fed` on the short-lived
branch `fix/web-8297956028` (management-web v2/v3 recipe, license audit,
preflight/manifests, harness alias, root READMEs).  The branch was pushed and
read back; `main` remains `91d23cd7f4435769a64f6f18541a4b50b0e05579` and
`v0.1.0` remains `707b364ea9eca147a0155507ab142d0a6fc0e4ac` until the review
merge/closure.  No core build/dist/ABI/tarball/SOURCE_COMMIT files changed in
this branch (READMEs, demos, manifests, fix-web recipe/web-build/audit, and the
test alias only).

## Import sources / coverage

- Public clean AIO `nohara-makoto/libvirtualinput-aio-demo`
  (ID `R_kgDOWqxU0Q`, public, main `f219076b4cb57478a92ce80e0a91a146d774ab96`):
  clean AIO source/recipe (81 files) → `demos/all-in-one/` base, plus the
  `fix-web/` recipe/web/audit.  The regenerated
  `demos/all-in-one/CLEAN-MANIFEST.sha256` / `REPRO-MANIFEST.tsv` cover 167
  tracked / 166 CLEAN / 165 REPRO entries, including 86 `fix-web` entries each;
  the real checker PASSes.
- Public old 2-container clean source/recipe
  `nohara-makoto/libvirtualinput-demo-release`
  (ID `R_kgDOWo8r_A`, public, main `5e1be5b9c01f3bc30233e34929accda4e924221a`):
  clean source/recipe → `demos/two-container/`; its own CLEAN/REPRO manifests
  remain the import hash ledger.  Root READMEs link this canonical demo entry.
- Private evidence ledger `nohara-makoto/libvirtualinput-all-in-one`
  (ID `R_kgDOWo_e0w`, private, main `3644bb706a81297884c711bd3a8c54415336a716`
  at the last frozen product/evidence point): evidence/summary only; no
  additional product development.  The private ledger is not public and is not
  a delivery source.
- Diff justification: the public-core demos differ from the import clean trees
  by README/manifest/fix-web/test-alias additions and the canonical root
  README updates; no core build/dist/ABI files, no private data/logs/secrets,
  and no new repos/packages.  `demos/all-in-one/tests/playwright/stream.py`
  adds the `_open_keyboard` compatibility alias; the strict input evidence is
  the focused harness (real terminal token/mouse frame deltas), not DOM-only.

## Active / merged / obsolete classification

- Active (short-lived): `fix/web-8297956028` in the public core; this is the
  only development branch for this review.  `main` is the merge target pending
  review; no merge/force-push by the agent.
- Merged/compatibility (public, canonical links retained):
  `libvirtualinput-aio-demo` (clean AIO source/compatibility tree) and
  `libvirtualinput-demo-release` (old 2-container source/recipe).  Their public
  URLs/tags/releases/links are preserved; they are not deleted.
- Evidence-only (private): `libvirtualinput-all-in-one` (private ledger).
- Old staging/duplicate private repos — archive/freeze candidates, not deleted:
  `libvirtualinput-demo-aio` (`R_kgDOWqwk0A`, `43547f3b22fcc49908b271af135e357a8337da0f`),
  `libvirtualinput-demo` (`R_kgDOWo5GvQ`, `6962fa6843b1b7b17a7a2808edd391bdca01968f`),
  `libvirtualinput-oci-demo` (`R_kgDOWoGHaw`, `9f567a162c26e1b30cfa186c106f0b70b8f82eac`),
  `libvirtualinput-wayland` (`R_kgDOWn32Hw`, `c250f7e150d11bef5eb29d4d733b65d60c77d1c6`),
  `libvirtualinput-dist-recipe` (`R_kgDOWnyQ-g`, `e062c5498885a50a7f86742023b2f523604f38a8`),
  `nohara-makoto-libvirtualinput-core-staging-private`
  (`R_kgDOWke7ng`, `63932efa3320bc4261edd3e63e148189d3c420e0`).
  `libvirtualinput` (`R_kgDOWC024Q`, private, master
  `fcf48e7907f276bd843f19fdcf9a694fae800a23`) is classified separately: if
  it is the sole unmigrated history/credentials it is out of scope; otherwise
  it is an archive candidate after preservation.  No deletion is performed.
  Actual archive/freeze waits for the switch confirmation and preservation/
  restore verification; deletion candidates are reported for Dot confirmation.
  No unnecessary approval wait is introduced.

## Worker / AGENTS / automation switch

- Worker checkout: public core clone remote
  `https://github.com/nohara-makoto/libvirtualinput-core`, branch
  `fix/web-8297956028`, cwd `/tmp/opencode/core-compare-8297500253/public-core`,
  write target `demos/all-in-one/fix-web/`, `demos/all-in-one/` manifests/
  READMEs, `demos/all-in-one/tests/playwright/stream.py`, and root READMEs.
- Clean source/recipe/test/docs changes now go to canonical
  `demos/all-in-one`; the private ledger is evidence/summary only.  No release
  prep/tests are duplicated in old private repos/branches.  The review loop
  remains the single 5-minute PR #1 job; its clean writes target the canonical
  public core branch, not the private AIO.  The private AIO `3644bb7` product
  point is frozen; evidence commits (if any) are preservation-only.
- Old target HEADs unchanged: public core `main 91d23cd7...`,
  `v0.1.0 707b364e...`; public AIO `f219076b...`; public demo-release
  `5e1be5b...`; private ledger product point `3644bb7...`; old public OCI base/tag
 `d93b4c94...` unchanged.  New tags `webfix-8297956028` (v2) and
  `webfix-8297956028-r1` (v3) are on the same existing public OCI package;
  no new package.

## Archive / preservation / deletion

- No repo deletion and no public/private visibility change in this unit.
- Archive/freeze of the old private staging/duplicate repos is preferred over
  deletion and is deferred until the switch confirmation and preservation/
  restore verification are complete.  The private ledger and the public
  canonical/compatibility trees remain available.  The report lists the
  deletion/archive candidates with repo IDs/final HEADs above; actual archive
  operations and any deletion require the confirmed preservation/restore
  record and Dot confirmation, with no unnecessary approval wait.