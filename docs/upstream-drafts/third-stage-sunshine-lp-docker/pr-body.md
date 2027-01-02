<!---
    NOTE: DO NOT DELETE ANY COMMENTS OR SECTIONS OF THIS TEMPLATE.
    THEY ARE IMPORTANT FOR THE MAINTAINERS.
    IT IS OKAY TO LEAVE SECTIONS EMPTY AND BOXES UNCHECKED IF THEY DO NOT APPLY TO YOUR PR.
--->

## Description

Add a short, experimental note to `DOCKER_README.md` describing a third-party,
process-scoped `LD_PRELOAD` input integration that can give Sunshine virtual
input without host `/dev/input`, `/dev/uinput`, or `/dev/uhid` passthrough in a
rootless/unprivileged OCI container.  This is not a Sunshine feature and is not
supported by the project; it is documented only as an external compatibility
option with clear limits.

The note includes an illustrative producer command, the separate consumer
wrapper/udev shim distinction, the reference demo's keyboard/mouse Wayland
bridge and gamepad LD_PRELOAD/udev consumer path (standard Labwc 0.8.3/
wlroots 0.18.2, no compositor source changes), a plain-`ls` vs preload
illustration, and the caveats: app-scoped compatibility layer (not a security
sandbox or static-binary guarantee), no system-wide `/etc/ld.so.preload`, no
new host devices/sockets, optional GPU, single demo web port, and unmeasured
native Moonlight/individual FF/Steam behavior.  It notes that the demo's
Sunshine/libvirtualhid may carry separate compatibility patches (e.g. Switch
rumble) that are not required for the LD_PRELOAD input integration itself.

A complete working example is linked from the canonical public core:
https://github.com/nohara-makoto/libvirtualinput-core
(public v3/latest digest
`sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`).

### Screenshot

Not applicable (documentation only).

### Issues Fixed or Closed

None.

#### Roadmap Issues

None.

## Testing

Documentation-only change.  Checks performed:

- Reviewed `DOCKER_README.md` ("Build your own containers" is explicitly
  experimental), `docs/getting_started.md` (third-party packages: no support),
  and `awesome-sunshine` (Tools already lists `vuinputd`; Virtual Gamepads
  lists `libvirtualhid` for Windows) to choose a minimal, non-duplicative
  location.
- Source check: the demo producer command is process-scoped `LD_PRELOAD` with
  `VINPUT_MODE=virtual`, `VINPUT_ROLE=producer`, `VINPUT_REAL_INPUT=deny`, and
  a broker socket; P13 compatibility patches (e.g. Switch rumble) are separate
  from the LD_PRELOAD input integration.  No Sunshine source change is made.
- Limited loader smoke: a local clean/package Sunshine build (`0.0.0`,
  "Third Party Publisher", not a tagged upstream release) with and without
  `LD_PRELOAD=<path-to-libvinput-preload.so>` printed the same
  version/support lines and exited 0.  This is not a full input-path or
  tagged-stock test.
- A full disposable rootless CPU launch with one real input path was not
  performed in this iteration.  Claims are limited to the public v3 demo
  evidence and the loader smoke; no claim that all stock Sunshine versions
  work.
- No docs linter was installed; the section was checked manually for structure,
  one code block, links/placeholders, and scope language.

### Type of Change

- [x] **docs**: Documentation only changes

## Checklist

- [x] Code follows the style guidelines of this project
- [x] Code has been self-reviewed
- [x] Code has been commented, particularly in hard-to-understand areas

### AI Usage

- [x] AI tools were used while preparing this PR.

AI tools were used to draft/verify the documentation and checks.  The agent
does not sign any CLA/DCO or legal consent; the repository owner will handle
any required signature/approval.
