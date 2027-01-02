# Third-stage Sunshine LD_PRELOAD docs PR — verification record

## Target / scope
- Primary target: `LizardByte/Sunshine` `DOCKER_README.md`, minimal subsection
  under "Build your own containers" (the file explicitly calls its container
  usage experimental).
- One proposal only; no duplicate PR.  `awesome-sunshine` already lists
  `vuinputd` under Tools and `libvirtualhid` under Virtual Gamepads; the
  official-docs section is the first choice per owner direction.
- No new dependencies; documentation-only.

## Docs audit
- `DOCKER_README.md`: "Build your own containers" is experimental; the
  "Where used" list exists.  `docs/getting_started.md` points third-party
  packages to `third_party_packages.md` with no support provided.
- `awesome-sunshine` `CONTRIBUTING.md` points to the LizardByte contributing
  guidelines; its Tools category already has `vuinputd` (container-friendly
  input) and Virtual Gamepads has `libvirtualhid` (Windows).
- Proposed section is neutral, minimal, and avoids promising Sunshine support、
  static-binary compatibility, or a security sandbox.

## Source / P13 dependency check
- The demo producer command uses process-scoped `LD_PRELOAD` of
  `libvinput-preload.so` with `VINPUT_MODE=virtual`,
  `VINPUT_ROLE=producer`, `VINPUT_REAL_INPUT=deny`, and a broker socket.
- The demo's Sunshine/libvirtualhid may carry P13 compatibility patches
  (e.g., Switch rumble); these are separate from the LD_PRELOAD input
  integration.  The docs section states this explicitly.
- No Sunshine source modification is proposed.

## Runtime / loader check (limited)
- Local clean/package Sunshine build (`0.0.0`, "Third Party Publisher",
  not a tagged upstream release) with and without
  `LD_PRELOAD=<public-core>/build/libvinput-preload.so`:
  both printed the same version/support lines and exited 0.  This is a loader
  compatibility smoke only; it is not a full input-path or tagged-stock test.
- A full disposable rootless CPU launch with one real input path was not
  performed in this iteration.  Claims are therefore limited to the public v3
  demo evidence and the loader smoke; no claim that all stock Sunshine
  versions work.

## Docs lint / checks
- No docs linter installed in this environment; the new section was checked
  manually for structure, one code block, links/placeholders, and scope
  language.  The canonical public core URL is used in the proposal:
  `https://github.com/nohara-makoto/libvirtualinput-core`.
