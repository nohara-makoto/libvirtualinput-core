# libvirtualinput

**Virtual Linux input devices without privileged containers.**

A userspace input virtualization framework designed to provide virtual
keyboards, mice, game controllers, force feedback, and motion sensors in
unprivileged Linux environments.

Built for containerized desktops, cloud gaming, remote access, application
testing, and custom input producers — independent of any specific desktop
environment or streaming protocol.

- **Core v0.1.0**: public Core release (broker, C ABI, preload/udev
  shims, CLI, amd64/i386, prebuilt `public-core` tarball on the GitHub Release;
  a wayland-bridge variant can be built locally with `make_dist.sh`).
- **Xorg desktop**: reference/evaluation only (not a product guarantee).
- **Wayland/Labwc desktop**: RC3/preview/experimental. Native Moonlight
  reception is not measured in this document; the desktop is not promoted to
  stable. The Core wayland variant is separate from the OCI desktop image
  maturity, and this is not the AIO browser real acceptance.
- **Steam/gaming experimental layer**: experimental only; no formal
  Steam/Proton/Sunshine compatibility claim.
- **Status**: Core v0.1.0 is publicly released via the v0.1.0 GitHub Release
  (prebuilt tarball and notices).  The AIO demo is published as new tags on
  the existing package; current recommended is v3
  `webfix-8297956028-r1`
  (`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`,
  40 layers; the stable `latest` tag points to this digest), with v2
  `webfix-8297956028` (`sha256:31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`)
  also available.  The original base
  `sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  (38 layers, image ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`)
  is retained as history/repro input and as the fix-web build base, not as the
  current distribution.  Anonymous pulls of `latest`/v3 and the old base were
  verified.  This Core repository is distributed via the v0.1.0 GitHub Release
  tarballs and makes no separate OCI package claim.


- **Owner acceptance (2027-01-02 15:10 JST)**: the owner confirmed the public
  v3/`latest` demo and the standard Sunshine admin UI ("問題なしです。これで
  行こう！"); see `docs/acceptance-8299959313.md`.  This covers the demo/admin
  UI flow only; untested games, performance, and individual FF are not
  claimed.  No rebuild/repush.


- **Owner acceptance (2027-01-02 15:10 JST)**: the owner confirmed the public
  v3/`latest` demo and the standard Sunshine admin UI ("問題なしです。これで
  行こう！"); see `docs/acceptance-8299959313.md`.  This covers the demo/admin
  UI flow only; untested games, performance, and individual FF are not
  claimed.  No rebuild/repush.

## Two primary tracks

1. **AIO demo (management-web fixed)**: `demos/all-in-one/` plus the public
   package `latest` / `webfix-8297956028-r1` (full digest
   `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`).
   Use the tag or the full digest; the old base `d93b4c94...` is in the
   history/repro section below.
2. **Core**: the v0.1.0 GitHub Release tarball and `docs/quick-start.md`
   (broker/C ABI/preload/udev/CLI), independent of the OCI demo.

## Google Cloud Shell quickstart (owner-verified manual smoke)

The public AIO CPU image was run in Google Cloud Shell (`shell.cloud.google.com`)
by the owner on 2027-01-02 21:37-21:38 JST as a manual smoke test.  This is a
short technical validation, not a formal support, performance, or FF claim.

```bash
docker run --rm -d --name lvi-cloud-demo \
  -p 127.0.0.1:8080:8080 \
  -v lvi-cloud-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo:latest

docker logs -f lvi-cloud-demo
```
Wait for `LVI_READY`, press Ctrl+C to leave the log follow (the `-d` container
keeps running), then use Cloud Shell Web Preview on port 8080 and open
`demo/demo`.  The owner reported "さっくり動いた" and that it was heavy, but
the gamepad and Doom worked; this is owner-reported manual smoke, with no
collected CPU/frame/GPU/FF data.

Google Cloud Shell notes (official docs):
- Web Preview is HTTP on the preview URL with user-restricted HTTPS; short-time
  technical validation only.
- The Cloud Shell VM/volume is ephemeral; `$HOME` is about 5 GB; CPU only; no
  privileged mode/device passthrough.  Docker here is rootful; a rootless proof
  is separate.  See
  https://docs.cloud.google.com/shell/docs/using-web-preview and
  https://docs.cloud.google.com/shell/docs/how-cloud-shell-works.
Do not use this as a full-environment/support guarantee; no personal Cloud
Shell image/URL/account/IP is included.

## P13a upstream PR status (public facts)

LizardByte/libvirtualhid PR #270 is **OPEN and NOT merged**
(`per-side-switch-rumble` @ `5abdd887`, base `master` @ `1c82d771`,
4 files/+201).  The 0x73 negative case was re-verified as valid and retained;
the earlier "removed" wording was corrected.  P13b (Sunshine) is a separate PR
awaiting P13a merge/API commits.  See
`docs/p13a-upstream-pr-status.md`; no merge claim is made.

## Native Moonlight (optional profile)

An optional additional-publish profile for native Moonlight reception
(ports, loopback/individual PIN pairing, LAN scope, and honest validation
status) is documented in `docs/native-moonlight.md`.  The default remains a
single 8080 web service; actual native stream/keyboard/mouse/FF are not
measured here without a native client/physical input.

## Demos / canonical entry

The canonical public entry point for the AIO demos is this repository's
`demos/` tree; the Core v0.1.0 product remains the library/daemon/preload/udev
surface above and the prebuilt tarball.  The two primary tracks above are the
first-read flow; the details are:

- Standard AIO (recommended): `demos/all-in-one/` — the clean all-in-one
  source/recipe plus the management-web fix recipe (`fix-web/`).  See
  `demos/all-in-one/README.md` for the one-line launch and build/test status.
  Current recommended: v3 `webfix-8297956028-r1`
  (public working digest `bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`;
  use the tag or this full digest).  v2 `webfix-8297956028`
  (public working manifest `31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`)
  is also on the same package.  The original public base
  `d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
  remains public as history/repro input (and as the fix-web build base); it is
  not the current recommendation.  v2/v3 are 40 layers, with isolated
  quickstart AV-only/focused PASS.  No new package.
- Core: this repository — v0.1.0 broker/C ABI/preload/udev/CLI and tarball.
- Old 2-container compatibility: `demos/two-container/` — the separate main/MWS
  source/recipe kept for compatibility; see its README.

### History / repro input (not current)

- Original AIO base `d93b4c94...` (38 layers, image ID `a0ac7d49...`) and the
  old 2-container recipe are retained for reproduction/FROM inputs; they are
  not the current recommendation.  The fix-web build uses the old base as
  `BASE_IMAGE` by design.  Old public tags/digests remain unchanged.

## What it is / is not

libvirtualinput reproduces standard Linux input interfaces (evdev, joydev,
uinput, libudev) in userspace and exposes virtual input devices only inside a
configured application/session. It can create virtual keyboard/mouse/gamepad
devices, deliver events/FF/motion where supported, and run producers/consumers
with a preload/udev shim. It does **not** create kernel HID/USB/evdev devices,
replace a desktop/compositor, or provide a complete security sandbox.

`LD_PRELOAD` interposition is not a full sandbox: it can be bypassed/disabled by
privileged or malicious hosts, incompatible loaders, statically linked programs,
or code avoiding the interposed paths. Use OS/container isolation, least
privilege, explicit scopes, and `--real-input=deny` where appropriate.

Core is independent of Sunshine, Moonlight, Labwc, a specific GPU, or a specific
desktop environment. Those are integration/application layers; the Wayland/Labwc
desktop and Steam/gaming layer are separately matured/preview/experimental.

**Direct LD_PRELOAD scope and measured AIO results.** The web-fix recipe applies
`LD_PRELOAD`/preload only in the application/session (wrapper or explicit
`VINPUT_MODE=virtual LD_PRELOAD=...`), never system-wide via
`/etc/ld.so.preload`; the standard quickstart needs no LD_PRELOAD, and the
preload-less and preload commands are both documented. CPU full-stack (fixed
image, disposable volume) is 29/0 green. GPU focused standard editable/1-port is
SUCCESS with AV PASS (NVENC create/`fallback=no`/`h264_nvenc` logs; renderer
enumeration only, no GL rendering measurement). Woof quit/prompt is UNC (prompt
not established, no send) and is not retained as a PASS. These AIO measurements
are separate from the P13 upstream FF work and are not a P13 claim.

## Implemented / experimental / planned

**Implemented (Core v0.1.0)**

- Non-privileged persistent virtual keyboard/mouse/gamepad, FF, and motion/IMU
  where profiles/tests support them.
- evdev/uinput/udev/libudev compatibility shims; SDL2/SDL3 test paths.
- Stable C ABI v1; amd64/i386 client libraries; musl-static `vinputd`/
  `vinputctl`; the published `public-core` distribution tarball (a
  wayland-bridge variant can be built locally with `make_dist.sh`).
- Persistent logical devices, explicit application/session scopes, real-input
  denial, multi-producer leases for persistent devices.
- Optional `vinput-wayland` bridge (persistent evdev → virtual-keyboard/
  wlr-virtual-pointer; default off; wayland variant includes it).
- Non-privileged OCI/examples and systemd/Kubernetes examples.

**Experimental / preview**

- Wayland/Labwc desktop RC3 (preview/experimental; native Moonlight reception
  not measured here; not promoted to stable).
- Patched Sunshine/Switch Pro rumble options (P13a/P13b), P13c test-only probe,
  P14 DualSense/DualShock4 profiles (LED output unverified), hidraw/hidapi
  integration, and Steam/gaming experimental layers.
- Xorg desktop integration (reference/evaluation; final `p5_xorg` rerun needed
  before product declaration).

**Planned / roadmap**

- ext-image-copy-capture, DMA-BUF, GPU vendor independence (AMD/Intel),
  Steam/Wine/Proton real-game evaluation, Japanese input, Portal, multi-session,
  Selkies integration, Sunshine upstream PR, more C ABI examples, and broader
  stress/security testing. See `docs/roadmap.md`.

## Alpine / libc note

`vinputd`/`vinputctl` are musl static. The C client libraries and preload/udev
shims are glibc-shared (amd64/i386). On Alpine/musl, the static broker/CLI can
run, but glibc-shared preload/client compatibility must be checked separately;
minimal images may lack bash/coreutils/libc pieces. Do not assume musl
compatibility for the glibc shared libraries.

## Quick Start (prebuilt tarball)

Download the prebuilt Core v0.1.0 amd64 tarball from the
[GitHub Release](https://github.com/nohara-makoto/libvirtualinput-core/releases/tag/v0.1.0)
(`libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz`), verify it against the
published SHA256, then install as a normal user:

```sh
tar xf libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz
cd libvirtualinput-0.1.0-linux-amd64-public-core
sha256sum -c MANIFEST.txt
./scripts/install.sh --user --link-current
```

Download the release together with
`libvirtualinput-0.1.0-linux-amd64-public-core.tar.gz.sha256`,
`libvirtualinput-0.1.0-third-party-notices.tar.gz`, and
`libvirtualinput-0.1.0-runtime-notices.tar.gz` so the binary and its notice set
stay consistent.

Run the broker/consumers:

```sh
export XDG_RUNTIME_DIR="$(mktemp -d)"; chmod 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
~/.local/libvirtualinput/current/bin/vinputd --socket "$VINPUT_SOCKET" &
~/.local/libvirtualinput/current/bin/vinputctl doctor
~/.local/libvirtualinput/current/bin/vinputctl demo
~/.local/libvirtualinput/current/bin/vinputctl run --role=consumer -- evtest /dev/input/event1000
```

Persistent devices and the full walkthrough: `docs/quick-start.md`,
`docs/distribution.md`.

## C ABI (example)

See `docs/cabi-example.md` and `docs/api.md`. Minimal:

```c
#include <virtualinput.h>
vi_context *ctx = NULL;
vi_device_id id;
vi_event ev = { .type = 1, .code = 304, .value = 1 }; /* illustrative */
vi_connect(NULL, &ctx);
vi_create_profile(ctx, "xbox360-compatible-v1", &id);
vi_submit(ctx, id, &ev, 1);
vi_destroy(ctx, id);
vi_disconnect(ctx);
```

Build/link notes, SONAME (`libvirtualinput.so.0`), static/i386 options, and
error handling are in the C ABI doc.

## Build from source

```bash
cargo build --locked
cmake -S . -B build -G Ninja
cmake --build build
./scripts/make_dist.sh            # standard tarball
VI_DIST_WAYLAND=1 ./scripts/make_dist.sh   # wayland tarball
```

See `docs/build.md` for 32-bit/sanitizers/clean builds. `vinputd`/`vinputctl`
use the musl target for static distribution; the C client libs are glibc-linked.

### Prebuilt glibc baseline / public-candidate note

The prebuilt glibc client libraries were built on glibc 2.41 (Debian 13). The
observed maximum GLIBC symbol versions are `libvirtualinput` 2.14,
`libvinput-udev` 2.34, and `libvinput-preload` 2.38; older distros may fail to
load the preload/udev shims even when the static broker/CLI run. The default
`make_dist.sh` tarball is build-verified but not public-safe as-is: it can
include internal-environment docs/scripts and unstripped binary build paths. A
local public-safe variant sanitizes/excludes those, rebuilds/strips the
executables from a neutral build path, and regenerates MANIFEST; see
`docs/distribution.md`. The published v0.1.0 Release asset was produced with
that public-safe process.

## Non-privileged OCI

Use rootless Podman/Docker with non-root, `--cap-drop ALL`, no-new-privileges,
read-only/tmpfs where appropriate, and host CDI/device access for GPU. Do not
pass host `/dev/input` or use privileged mode by default. The Wayland/Labwc
image is RC3/preview; the Core tarball is independent. See
`docs/unprivileged-oci.md`.

## Sunshine/Moonlight

Sunshine/Moonlight are application/preview integrations, not Core dependencies.
Pair with the normal Sunshine Web UI PIN; do not rely on an automated `-0` PIN
stdin path. The independent FFmpeg NVENC 6h30m24s durability is **not** a
Sunshine/Moonlight real-delivery test. See `docs/sunshine-light.md`,
`docs/moonlight-light.md` (13 manual items,
all MANUAL TEST REQUIRED; native Moonlight reception is not measured in this
document.

## Maturity / A-D summary

| Deliverable | Public release status |
| --- | --- |
| A. Core v0.1.0 | **GO** (product/tarball); public Core release |
| B. Xorg Desktop Reference | Conditional GO (reference/evaluation only); product declaration needs final `p5_xorg` rerun |
| C. Wayland/Labwc Desktop RC3 | Conditional GO as RC3/preview/experimental; native Moonlight reception not measured; not stable |
| D. Steam/Gaming Experimental | Conditional GO (experimental only); no formal Steam/Proton/Sunshine compatibility; P13c L4/Moonlight real comms BLOCKED, P14 LED unverified |

Core v0.1.0 is publicly released; B/C/D remain conditional or preview and do
not delay it.  The separate AIO demo OCI package
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo`
(source: https://github.com/nohara-makoto/libvirtualinput-aio-demo)
is public (anonymous pull ATTESTED).  Current recommended v3
`webfix-8297956028-r1`: public working digest
`sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`,
image ID `392c4407...`, 40 layers; v2 `webfix-8297956028`: public working
manifest `sha256:31c659780d37083079ff821d35e13d89af33937859b7514fd7d20a279f798c1f`,
image ID `b7d19542...`, 40 layers.  Both were verified with isolated
quickstart AV-only/focused PASS.  The original base
`sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
(image ID `a0ac7d49...`, amd64/linux, 38 layers, equal
config/labels/ordered diffIDs to the fixed image) remains public as
history/repro input (fix-web build base).  Local build manifests are OCI
archive/index aliases, not the public manifest digests (`9e02e026...` for v3).
This Core repository is distributed via the v0.1.0 GitHub Release tarballs and
makes no separate OCI package claim.

## Known constraints / limitations

- No kernel HID/USB/evdev creation; preload/shim scope only.
- Not a complete security sandbox; see `SECURITY.md`.
- Wayland/full udev/logind/system-wide desktop integration and LXC/Docker image
  distribution are not Core v0.1.0 guarantees; the OCI desktop is preview.
- SDL2/SDL3 enumeration may need a real `/dev/input` or complete udev shim.
- Real GPU/Steam/Proton/gamepad+FF simultaneous operation and game-specific
  behavior are unverified/experimental.
- Full stress/abnormal coverage, TSan/loom/fuzzing/C-ABI completeness, formal
  security audit, and broad hardware/game validation are not claimed.
- See `docs/known-limitations.md` and `docs/public-compatibility-summary.md`.

## License / notices

- Core: **MPL-2.0** (`LICENSE`). Contributions are licensed under MPL-2.0 unless
  explicitly agreed otherwise.
- Third-party/attribution: `THIRD-PARTY-NOTICES.md`; license texts in `licenses/`.
  Core tarballs do not bundle OCI image third-party runtime components (Sunshine,
  libvirtualhid Windows driver, labwc-menu-generator, Freedoom/Woof, NVIDIA, base OS).
  If you build/redistribute the OCI image, comply with upstream licenses and include
  required sources/notices.
- Selkies Input Interposer: MPL-2.0 upstream, used for reference/extract-only
  baseline tests (`compat/selkies/extract.sh`); not copied/bundled in Core.
  See `THIRD-PARTY-NOTICES.md`.

## Documentation

- `README.md` (this file), `README.ja.md` (Japanese guide)
- `docs/quick-start.md`, `docs/supported-environments.md`
- `docs/build.md`, `docs/distribution.md`, `docs/api.md`
- `docs/cabi-example.md`, `docs/unprivileged-oci.md`
- `docs/sunshine-light.md`, `docs/moonlight-light.md`
- `docs/known-limitations.md`, `docs/public-compatibility-summary.md`
- `docs/roadmap.md`, `docs/branch-strategy.md`
- `THIRD-PARTY-NOTICES.md`, `SECURITY.md`
- `CHANGELOG.md`

## Contributing / security

See `SECURITY.md`. Report vulnerabilities privately; do
not open public issues with secrets/pairing/user data/internal host details.
Public examples use placeholders/generic values.
