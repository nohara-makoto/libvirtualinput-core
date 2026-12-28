# Security Policy

## Supported versions

| Release | Security fixes |
| --- | --- |
| v0.1.0 (Core public release) | Critical fixes on a best-effort basis until the next minor/release |
| RC3 Wayland/Labwc preview | Best-effort; preview, not a stable product guarantee |
| Steam/gaming experimental layer | Experimental; no formal security/compatibility guarantee |

## Reporting a vulnerability

Please do not open a public issue for a potential vulnerability. Use
GitHub Private Vulnerability Reporting / a security advisory if enabled, or
contact the maintainer through the repository's private security channel.
Include:

- affected version/commit or artifact hash
- environment (distro/arch/container/permissions)
- reproduction steps or a minimal PoC
- expected vs actual behavior
- impact and any workaround
- whether you are willing to collaborate on a fix

We will acknowledge and triage as soon as practical. Please give maintainers a
reasonable opportunity to fix before public disclosure. No specific SLA is
guaranteed for a preview/experimental layer.

## Security model and limitations

libvirtualinput is a userspace input virtualization framework. `LD_PRELOAD`
interposition is **not a complete security sandbox**. It can be bypassed or
disabled by:

- a malicious/host admin, another container/process with sufficient privileges,
  statically linked or preloaded-incompatible programs, or code that avoids the
  interposed paths
- kernel/device/udev behaviors outside the shim's scope
- a compromised broker, producer, or consumer
- misconfiguration that exposes real input devices or sockets

The framework is not a substitute for OS/container isolation, least privilege,
secrets management, or a security sandbox. Do not expose control sockets or
real input devices to untrusted users/apps. Use non-privileged OCI profiles,
`cap-drop ALL`, non-root, read-only filesystems where appropriate, and explicit
application/session scopes. See `docs/security.md`, `docs/architecture.md`, and
`docs/known-limitations.md`.

## Safe handling

- Never commit credentials, private keys, tokens, pairing codes, user data, or
  internal host/IP details. Use placeholders in public examples.
- Keep test logs free of secrets/personal data; redact before sharing.
- Build from a clean pinned source; verify artifact hashes/SBOM/PROVENANCE.
- Report build/artifact integrity issues and suspicious dependencies.
- Third-party/proprietary components (e.g., NVIDIA/Sunshine) have their own
  terms; do not redistribute them without checking.

## Disclosure

After a fix or an agreed disclosure date, a release/advisory may summarize the
issue, affected versions, and mitigation without exposing exploit details before
they are useful to defenders.
