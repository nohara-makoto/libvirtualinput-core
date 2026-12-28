# Third-Party Notices and Attribution

This file summarizes third-party components and licenses for libvirtualinput.
The canonical license texts and the machine-readable inventory are in:

- `LICENSE` — libvirtualinput MPL-2.0
- `licenses/` — license texts used for Core distribution (Sunshine, labwc-menu-generator, libvirtualhid MIT/SAL, Freedoom, Woof, libvirtualinput MPL-2.0)
- `licenses/` — component inventory and license expressions

Core tarballs and the OCI image are separate distribution forms. The Core
tarball does **not** bundle the OCI image's third-party runtime components.
The OCI image is a separate, experimental/preview artifact; building or
redistributing it requires complying with all upstream licenses and including
the corresponding sources/notices where required.

## libvirtualinput (this project)

- License: **MPL-2.0** (`LICENSE`).
- Source files carry `SPDX-License-Identifier: MPL-2.0` where required.
- New implementation: `src/`, `crates/vinputd`, `crates/vinputctl`,
  `include/virtualinput.h`, tests, and build scripts.
- If you modify MPL-2.0-covered files, make the source code of your modification
  available under MPL-2.0 and retain notices/attribution.

## Selkies Input Interposer (reference/extract only)

- Upstream: `selkies-project/selkies`, fixed commit
  `b943f6b8dc902c30a9fddc710b63af46a6851bbf`, MPL-2.0.
- `compat/selkies/extract.sh` fetches/extracts the upstream tree for baseline
  tests. The extracted build outputs (`compat/selkies/build/`) are gitignored
  and are not bundled in Core tarballs or the OCI image.
- libvirtualinput does not copy the upstream interposer source into the Core
  implementation; it uses its own preload/udev/client code. If you run the
  extraction/baseline test, you must comply with Selkies' MPL-2.0 terms and
  retain its notices.

## libvirtualhid

- Upstream: `LizardByte/libvirtualhid`, pinned source revision used by the
  RC3/P13a work: `53e1a949fc0784af716b782ddfa6c647cafd1f05`.
- Cross-platform library/headers/examples/tests/docs: **MIT**.
- Windows UMDF driver, Windows broker service, and specific entitlement/
  evaluation sources: **LizardByte Source-Available License 1.0**
  (`LicenseRef-LizardByte-SAL-1.0`).
- libvirtualhid is used only in upstream compatibility testing (P13a/P13b test-only patches), not in the Core runtime. `vinputd` does not link libvirtualhid. Include the MIT and, where applicable, SAL notices if redistributing libvirtualhid-derived test code. The Windows driver MSI is not bundled in the Core tarball. See `licenses/libvirtualhid-LICENSES/license-map.md`.

## Sunshine (OCI image only; not in Core tarball)

- Upstream: `LizardByte/Sunshine` @ `63d35f702ee9e362e43263742981836ec0710384`.
- P13b Switch Pro rumble conversion patch:
  `tests/upstream/p13b/sunshine-p13b-switch-rumble.patch`.
- Built RC3 binary: `19cb1ab6f097874387f4eae558c3827104729b251cf8c5461d7bf9c6098e7959`
  (47,610,592 bytes).
- License: **GPL-3.0-only**.
- P13a/P13b are experimental compatibility work, not upstream merges and not
  integrated into libvirtualinput Core. P13c is a test-only L3 probe patch and
  is not in the runtime image.
- The Core tarball does not bundle the Sunshine binary. If you build the OCI
  image or redistribute Sunshine, include the corresponding source, patches,
  build procedure, and GPL-3.0 notices; see `licenses/Sunshine.LICENSE`.

## labwc-menu-generator (OCI image only)

- Upstream: `labwc/labwc-menu-generator` @
  `2c1eef1a1650df4c65b76d2bc70a26e7d69b6160`.
- Built RC3 binary: `9eb5602c29e57ae623fc8effbf5c58ef507c827222d2d161a116d4113a1feff9`.
- License: **GPL-2.0-only**.
- Not bundled in the Core tarball; include source/license if redistributing the
  OCI image.

## Freedoom and Woof (OCI image assets only)

- Freedoom: **GPL-3.0-only** (`licenses/Freedoom-COPYING.txt`).
- Woof: **GPL-2.0-only** (`licenses/woof-GPL-2.0.txt`).
- These are bundled game/assets in the experimental OCI image, not in the Core
  tarball. The Core tarball includes small wrapper/example scripts, not the
  game data. If you redistribute the image or assets, include the corresponding
  sources/licenses and comply with GPL terms.

## Wayland Protocols XML (vendored)

- `tools/wayland-protocols/virtual-keyboard-unstable-v1.xml` and
  `wlr-virtual-pointer-unstable-v1.xml` are from the Wayland Protocols project.
- License: **MIT**; the permission notice and copyright headers are included in
  the XML files. Retain them when redistributing.

## SDL2/SDL3 (test-time dependency; not bundled)

- The test tooling builds/uses SDL2/SDL3 from the OS/distribution. SDL is not
  bundled in the Core tarball. SDL2/SDL3 are under their upstream licenses
  (see the SDL license notices provided by your distribution); this repository's
  test code is MPL-2.0. If you redistribute SDL itself, comply with SDL's
  license.

## Rust/C dependencies and toolchains

- Rust dependencies are pinned in `Cargo.lock`; C/CMake dependencies are described
  by the build files and the release SBOM. The per-crate CycloneDX SBOMs and the
  tarball supplements list package components and licenses.

The following Rust crates are compiled into the Core binary/libraries at build
time (static linking possible). Their license texts are copied under
`licenses/rust/<crate>-<version>/` and are available from each crate's upstream
repository. All are under MIT or MIT/Apache-2.0 dual license unless noted
otherwise:

| Crate | Version | License | License file |
|-------|---------|---------|--------------|
| itoa | 1.0.19 | MIT OR Apache-2.0 | `licenses/rust/itoa-1.0.19/LICENSE-MIT`, `LICENSE-APACHE` |
| libc | 0.2.191 | MIT OR Apache-2.0 | `licenses/rust/libc-0.2.191/LICENSE-MIT`, `LICENSE-APACHE` |
| memchr | 2.8.3 | MIT OR Unlicense | `licenses/rust/memchr-2.8.3/LICENSE-MIT`, `COPYING` |
| proc-macro2 | 1.0.107 | MIT OR Apache-2.0 | `licenses/rust/proc-macro2-1.0.107/LICENSE-MIT`, `LICENSE-APACHE` |
| quote | 1.0.47 | MIT OR Apache-2.0 | `licenses/rust/quote-1.0.47/LICENSE-MIT`, `LICENSE-APACHE` |
| serde | 1.0.229 | MIT OR Apache-2.0 | `licenses/rust/serde-1.0.229/LICENSE-MIT`, `LICENSE-APACHE` |
| serde_core | 1.0.229 | MIT OR Apache-2.0 | `licenses/rust/serde_core-1.0.229/LICENSE-MIT`, `LICENSE-APACHE` |
| serde_derive | 1.0.229 | MIT OR Apache-2.0 | `licenses/rust/serde_derive-1.0.229/LICENSE-MIT`, `LICENSE-APACHE` |
| serde_json | 1.0.154 | MIT OR Apache-2.0 | `licenses/rust/serde_json-1.0.154/LICENSE-MIT`, `LICENSE-APACHE` |
| syn | 3.0.10 | MIT OR Apache-2.0 | `licenses/rust/syn-3.0.10/LICENSE-MIT`, `LICENSE-APACHE` |
| unicode-ident | 1.0.27 | MIT OR Apache-2.0 | `licenses/rust/unicode-ident-1.0.27/LICENSE-MIT`, `LICENSE-APACHE`, `LICENSE-UNICODE` |
| zmij | 1.0.23 | MIT | `licenses/rust/zmij-1.0.23/LICENSE-MIT` |

The following runtime libraries are statically linked into the `vinputd` and
`vinputctl` binaries:

| Component | Version | Source | License | License text |
|-----------|---------|--------|---------|--------------|
| musl (libc + CRT, x86_64-linux-musl target) | 1.2.5-3.1~deb13u1 | Debian `musl`/`musl-dev` (amd64) packages, upstream https://musl.libc.org/releases/ | MIT (main), per-file exceptions in the copyright file | `licenses/runtime/musl-1.2.5/copyright` |
| Rust standard library | 1.100.1 | rustup `stable-x86_64-unknown-linux-gnu` toolchain (rustc 1.100.1) | MIT OR Apache-2.0 | `licenses/runtime/rust-1.100.1/COPYRIGHT-library.html` |

- Build toolchains (GCC/Clang, CMake, Rust compiler, binutils) are build-time tools,
  not bundled runtime components. Their licenses apply to the toolchains; the
  SBOM covers project dependencies. No additional license grant is implied.
- If you redistribute binaries, comply with the licenses of the libraries they
  link/use, including any GPL/LGPL/ MPL/ MIT/ BSD/Apache components identified
  in the SBOM.

## NVIDIA and GPU userspace

- NVIDIA drivers, CUDA, NVENC userspace libraries, and related proprietary
  components are **not** bundled in the Core tarball or in the official OCI
  image build context. The image is intended to use the host driver/CDI or a
  host-provided userspace stack.
- NVIDIA software is subject to NVIDIA's own terms/EULA and redistribution
  restrictions. Do not redistribute NVIDIA libraries/drivers merely because they
  are present on a host or in a developer staging directory. Use the host's
  CDI/device-provided GPU stack where possible.

## OCI image base/other components

- The experimental RC3 OCI image may include base OS packages, labwc, Wayland
  compositor/protocol libraries, PipeWire, Sunshine, libvirtualhid,
  labwc-menu-generator, Freedoom/Woof, and other components. These are not part
  of the Core tarball. The RC3 SBOM enumerates them; if you build or redistribute
  the image, satisfy all upstream licenses and include required sources/notices.
- The Core tarball's examples/scripts may reference these components; references
  are not redistribution.

## No additional warranty

Third-party components are provided under their own licenses, often "AS IS".
This project's MPL-2.0 text and each license file control. Nothing in this
notice grants rights to trademarked names or proprietary NVIDIA/Sunshine
components.
