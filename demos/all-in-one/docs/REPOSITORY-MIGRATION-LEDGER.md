# Repository migration / active-obsolete ledger — review 8298478756

Canonical public upstream: `nohara-makoto/libvirtualinput-core` (public,
ID `R_kgDOWkgwLA`).  The clean source/recipe/test/docs changes for this review
are commits `bcf41ab0f5a467ef2e0e488d2231c13447570fed` (management-web v2/v3
recipe, license audit, preflight/manifests, harness alias, root READMEs) and
`eaaf64bbb8f927ef94e9fa20404186d34832b3ac` (this migration ledger) on the
short-lived branch `fix/web-8297956028`.  The branch was pushed and read back;
`main` remains `91d23cd7f4435769a64f6f18541a4b50b0e05579` and `v0.1.0` remains
`707b364ea9eca147a0155507ab142d0a6fc0e4ac` until the review merge/closure.
No core build/dist/ABI/tarball/SOURCE_COMMIT files changed in this branch
(READMEs, demos, manifests, fix-web recipe/web-build/audit, and the test alias
only).

## Import sources / coverage

- Public clean AIO `nohara-makoto/libvirtualinput-aio-demo`
  (ID `R_kgDOWqxU0Q`, public, main `f219076b4cb57478a92ce80e0a91a146d774ab96`):
  clean AIO source/recipe (81 files) → `demos/all-in-one/` base, plus the
  `fix-web/` recipe/web/audit.  The regenerated
  `demos/all-in-one/CLEAN-MANIFEST.sha256` / `REPRO-MANIFEST.tsv` cover 168
  tracked / 167 CLEAN / 166 REPRO entries, including 86 `fix-web` entries each;
  the real checker PASSes.
- Public old 2-container clean source/recipe
  `nohara-makoto/libvirtualinput-demo-release`
  (ID `R_kgDOWo8r_A`, public, main `5e1be5b9c01f3bc30233e34929accda4e924221a`):
  clean source/recipe → `demos/two-container/`; its own CLEAN/REPRO manifests
  remain the import hash ledger.  Root READMEs link this canonical demo entry.
- Private evidence ledger: kept private; its product/evidence point and the
  private inventory/preservation/restore record are not published here.  It is
  evidence/summary only, with no additional product development.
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
- Evidence-only (private): the private evidence ledger.  Private old
  staging/duplicate repositories and their classification/preservation/restore
  status are recorded in the private ledger, not in this public document.
  No deletion is performed.
- Actual archive/freeze of obsolete private repos waits for the switch
  confirmation and preservation/restore verification; deletion candidates are
  reported for Dot confirmation.  No unnecessary approval wait is introduced.

## Worker / AGENTS / automation switch

- Worker checkout: public core clone remote
  `https://github.com/nohara-makoto/libvirtualinput-core`, branch
  `fix/web-8297956028`, write target `demos/all-in-one/fix-web/`,
  `demos/all-in-one/` manifests/READMEs,
  `demos/all-in-one/tests/playwright/stream.py`, and root READMEs.  The exact
  checkout cwd/worktree is recorded in the private ledger.
- Clean source/recipe/test/docs changes now go to canonical
  `demos/all-in-one`; the private ledger is evidence/summary only.  No release
  prep/tests are duplicated in old private repos/branches.  The review loop
  remains the single 5-minute PR #1 job; its clean writes target the canonical
  public core branch, not the private AIO.  The private AIO product point is
  frozen; evidence commits (if any) are preservation-only.
- Old public target HEADs unchanged: public core `main 91d23cd7...`,
  `v0.1.0 707b364e...`; public AIO `f219076b...`; public demo-release
  `5e1be5b...`; old public OCI base/tag `d93b4c94...` unchanged.  New tags
  `webfix-8297956028` (v2) and `webfix-8297956028-r1` (v3) are on the same
  existing public OCI package; no new package.  The private ledger/product
  point is frozen (details in the private ledger).

## Archive / preservation / deletion

- No repo deletion and no public/private visibility change in this unit.
- Archive/freeze of obsolete private staging/duplicate repos is preferred over
  deletion and is deferred until the switch confirmation and preservation/
  restore verification are complete.  The public canonical/compatibility trees
  and the private evidence ledger remain available.  The report lists the
  deletion/archive candidates and the preservation/restore status; actual
  archive operations and any deletion require the confirmed record and Dot
  confirmation, with no unnecessary approval wait.