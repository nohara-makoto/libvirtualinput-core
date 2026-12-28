# Roadmap / v0.2+ Candidates

This is a planning list, not a commitment or a promise of timelines. No new
feature implementation is part of the v0.1.0 public-release preparation. The
current release freezes new features; these candidates are tracked for future
work.

## Core / platform

- **C ABI usage examples/expansion**: more language/binding examples, consumer/
  producer patterns, i386/musl notes, and ABI version guidance.
- **Non-privileged OCI/examples**: clearer rootless/container profiles, GPU/CDI
  matrix, persistence/restart recovery, and public-safe examples.
- **Additional stress/security testing**: full abnormal/reconnect/restart,
  sanitizer/fuzzing/C-ABI expansion, formal security review, and dependency
  updates. (The v0.1.0 evidence sets define what is/was not claimed.)
- **Musl/Alpine and glibc shared-library compatibility**: separate explicit
  support/notes for musl static broker/CLI vs glibc preload/client libs; minimal
  image dependencies.

## Input / desktop

- **ext-image-copy-capture**: migrate/extend capture beyond the current
  wlr-screencopy SHM approach, with compatibility/performance evaluation.
- **DMA-BUF**: import/zero-copy/format negotiation work and testing; the
  experimental PoC/status is documented separately.
- **GPU vendor independence**: AMD/Intel GPU profiles/tests alongside NVIDIA;
  host CDI/driver requirements and fallback behavior.
- **Wayland/Xorg desktop maturity**: complete human acceptance, stability,
  lifecycle/restart, and productization decisions; keep Core independent of the
  desktop image.
- **Japanese input**: input method/IME integration and real-device verification
  (currently bundled/test-only, no auto-start).
- **Portal**: portal/clipboard/share integration and real-device checks.
- **Multiple sessions**: multi-session/isolation/lease semantics and testing.
- **Selkies integration**: review/refine upstream compatibility/references
  without changing core evdev semantics; coordinate upstream.
- **Sunshine upstream PR**: continue upstream-facing work/communication; keep
  experimental patches separate and documented.

## Gaming / streaming

- **Steam/Wine/Proton**: real-game/hardware evaluation, FF/motion/audio/input
  latency, and compatibility boundaries; no formal compatibility claim yet.
- **Moonlight/Sunshine real delivery**: complete human acceptance, high
  resolutions/refresh, reconnect/restart, and codec/audio validation; distinguish
  independent FFmpeg NVENC endurance from real streaming.
- **FF/motion/hidraw/hidapi**: more application/path coverage, LED/output
  generation verification, and P13c L4/real communication completion.

## Process / release

- Public release hygiene: clean public history/mirror, Actions artifact cleanup,
  full-scope re-audit, and a repeatable public release checklist.
- Branch/release automation: documentation and guardrails for FF-only integration,
  annotated tags, draft releases, and human approval; no automatic publication.
- v0.2.0 planning: prioritize based on user/human evidence; keep Core GA and
  preview/experimental layers explicitly separated.

See `docs/branch-strategy.md`, `docs/known-limitations.md`, and
`docs/public-compatibility-summary.md` for current status.
