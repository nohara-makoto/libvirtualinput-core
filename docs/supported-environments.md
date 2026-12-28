# Supported Environments

Core v0.1.0 targets Linux. The table distinguishes verified/current support from
preview/experimental and known constraints. “Core” means the broker/C ABI/
preload/udev shim/CLI distribution; OCI desktop images are separate preview/
experimental artifacts.

## Architectures / client libraries

| Target | Status | Notes |
| --- | --- | --- |
| x86-64 (amd64) glibc | Core / verified | amd64 broker/client/preload/udev; `vinputd`/`vinputctl` musl static |
| x86-64 (amd64) musl static | Core / verified | broker/CLI static-pie; no dynamic NEEDED |
| i386 (32-bit) glibc clients | Core / verified (spot/full regression) | client libs under `lib/i386/`; broker is amd64; use `VINPUT_PRELOAD`/explicit libs |
| Other architectures | Not a v0.1.0 target | Build from source only if toolchain/porting is validated |

## OS / libc / runtimes

| Environment | Status | Notes |
| --- | --- | --- |
| glibc Linux (common distros) | Core / verified | Build/runtime dependencies per `docs/build.md` |
| musl static broker/CLI | Core / verified | `vinputd`/`vinputctl` static; glibc shared client libs are not musl builds |
| Alpine / musl | Partial / documented | musl static broker/CLI works; glibc-shared preload/client compatibility must be checked separately; minimal images may need bash/coreutils/libc compatibility |
| systemd user session | Supported where available | Examples/integration; not a kernel/logind replacement |
| Non-privileged container (rootless Podman/Docker) | Core / verified for the library; OCI desktop preview | Use cap-drop ALL/non-root/read-only where appropriate; no host `/dev/input` by default |
| GPU via host CDI/device | Preview/optional | NVIDIA/AMD/Intel support depends on host driver/CDI and the profile; Core itself does not bundle GPU stacks |

## Desktop / display integration

| Integration | Status | Notes |
| --- | --- | --- |
| Xorg + xf86-input-evdev (reference) | Reference/evaluation | Final `p5_xorg` rerun required before product declaration |
| Wayland/Labwc desktop RC3 | Preview/Release Candidate | Human Moonlight acceptance pending; not stable |
| Wayland bridge (`vinput-wayland`) | Core option / tested configurations | Default off; wayland variant includes it; persistent evdev → virtual-keyboard/wlr-virtual-pointer |
| Sunshine (application) | Preview/experimental | Core is independent; OCI image is experimental; P13a/b/c maturity/limits documented |
| Moonlight (client) | Manual/acceptance | Pairing via normal Web UI PIN; real-frame E2E not automated via `-0` |
| Steam/Proton/Wine/emulators | Experimental | No formal compatibility/FF/motion/audio guarantee |

## Feature scope

- Keyboard/mouse/gamepad enumeration/creation, FF, motion/IMU where profiles
  and tests support them; persistent logical keyboard/relative/absolute mouse.
- evdev/uinput/udev/libudev shims, SDL2/SDL3 test paths, C ABI v1, amd64/i386.
- Non-privileged operation, explicit application/session scopes, real-input
  denial, multi-producer leases (persistent devices).
- Not included: kernel HID/USB/evdev creation, a complete security sandbox,
  system-wide logind/udev replacement, automatic desktop integration, or formal
  Steam/Proton/Sunshine compatibility.

See `docs/public-compatibility-summary.md`, `docs/known-limitations.md`,
and `THIRD-PARTY-NOTICES.md` for details/limits.