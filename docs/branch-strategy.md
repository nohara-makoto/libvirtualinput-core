# Branch Strategy / Release Operations

Intended model (aligned with the current repository):

| Branch | Purpose |
| --- | --- |
| `main` | Stable/public release line; contains the current public Core release and reviewed integration. Fast-forward only from release QA branches when possible; no force/rewrite. |
| `nightly/oci-gaming-YYYYMMDD` (or `nightly`) | Next development/integration/OCI experiments; not a stable product guarantee. The current nightly branch is an old integration snapshot; do not treat it as v0.1.0. |
| `release/*` | Release quality assurance: evidence, docs, build/dist verification, tag/draft preparation. Merge into `master` only after gates pass; fast-forward preferred. |
| `feature/*` | Individual feature/development branches; do not publish directly; merge via review/QA. New feature work is frozen for the v0.1.0 public-release preparation. |
| `review/*` | Review/experiment branches; not release sources unless explicitly promoted. |

## Rules

- Protect `main` (when the platform supports it): no force-push, no history
  rewrite, no direct unreviewed changes; use FF-only or reviewed merges. On this
  private repo, branch protection was not available (GitHub API requires Pro/
  public), so the team must enforce FF-only/no-force manually.
- Never overwrite existing tags. Annotated tags for releases; verify no name
  collision. Draft releases remain private until the developer's final
  confirmation; Visibility changes/publication are separate human-approved steps.
- Do not add automatic push/tag/Release/registry publication to CI. CI should
  build/test/upload artifacts; official publication is a separate human-approved
  step. Avoid paid/unclear-cost CI runs without permission.
- Keep product/build changes and evidence/docs changes distinguishable. Record
  the source commit, BUILD-INFO, image/digest (if any), tarball hashes, SBOM,
  PROVENANCE, test results, and manual/blocked items.
- Public scope: sanitize internal paths/IPs/usernames/container names before any
  Visibility change. See docs/public-compatibility-summary.md for the public-facing
  summary of Core v0.1.0 compatibility status.
- Core, Xorg reference, Wayland/Labwc RC3 preview, and Steam/gaming experimental
  are separate maturity levels. Do not use an incomplete preview/experimental
  layer to delay Core publication, and do not present them as stable/formal
  compatibility.

## v0.1.0 release sequence (current)

1. Final public-scope sanitization; confirm public-safe Core v0.1.0 artifacts.
2. Build official Core dist from a clean worktree at final main; compare
   binaries to 32d5402; run install/quickstart/provenance/readiness.
3. Verify no `v0.1.0` tag collision; create annotated `v0.1.0` on the final
   main commit; push the tag (approved).
4. Create a GitHub Draft Release with public-safe assets/notes; keep it draft.
5. Developer final: change Visibility to Public, and publish the Draft only with
   explicit confirmation. OCI registry push is out of scope unless separately
   approved.
