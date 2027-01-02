# File licenses / notices map

This file maps the main license texts and the image-local copyright files for
the fixed AIO image.  It is a summary; the image's
`/usr/share/doc/<pkg>/copyright` and `/usr/share/common-licenses/` are the
authoritative per-package texts.

## Included full texts in this repository

- `LICENSE`, `licenses/MPL-2.0.txt` — MPL-2.0: AIO entrypoint, launcher,
  scripts, and tests.
- `licenses/GPL-3.0.txt` — GPL-3.0: Sunshine (build pin/patch documented in
  the public 2-container recipe/NOTICE; the AIO adds no Sunshine build or
  upstream change).
- `licenses/MIT.txt` — MIT: libvirtualhid core.
- `licenses/libvirtualhid-LICENSE.md`, `licenses/libvirtualhid-SAL-MAPPING.md`
  — libvirtualhid MIT core and SAL boundary mapping.
- Other third-party licenses are in the image at
  `/usr/share/doc/<pkg>/copyright` and `/usr/share/common-licenses/`, and in
  the public 2-container recipe's `licenses/`, `NOTICE.md`,
  `docs/FILE-LICENSES.md`, and `REPRO-MANIFEST.tsv`.

## Main Debian/runtime packages in the image

- `woof-doom` (15.2.0+dfsg-1): GPL-2+ (with MIT parts).
- `freedoom` (0.13.0-2): BSD-3-clause / CC0-1.0 / MIT components.
- `glmark2-wayland`, `glmark2-data` (2023.01+dfsg-2): GPL-3+.
- `firefox-esr` (153.9.0esr-1~deb13u1): MPL-2.0 / MPL-1.1 / GPL-2 / GPL-3 /
  LGPL components (see the package copyright for the exact combined terms).
- `libevent-2.1-7t64` (2.1.13-stable-1~deb13u1): BSD-3-clause.
- `libfluidsynth3` (2.4.4+dfsg-1+deb13u3): LGPL-2.1+.
- `libinstpatch-1.0-2` (1.1.6-1+b2): LGPL-2.1.
- `libnspr4` (2:4.36-1): MPL-2.0.
- `libopenal-data` / `libopenal1` (1:1.24.2-1): LGPL-2+.
- `libsdl2-net-2.0-0` (2.2.0+dfsg-3): zlib/libpng.
- `libxmp4` (4.6.2-2): MIT.
- `libyyjson0` (0.10.0+ds-1): Expat.
- `timgm6mb-soundfont` (1.3-5): GPL-2.
- `sudo` (1.9.16p2-3+deb13u9): GPL-2.0.
- `openssh-server`/`openssh-client`/`openssh-sftp-server`
  (1:10.0p1-7+deb13u4): BSD-3-clause; the 14-package closure is in
  `docs/aio-package-delta.txt` and `docs/B4-SOURCE-LEDGER.txt`.
- `vulkan-tools`, `mesa-utils`, and their shared libraries: upstream
  MIT/BSD/LGPL/Apache components listed in their Debian copyrights.

The 16-package demo/apps/sudo delta plus the 14-package OpenSSH closure is
the 30-package delta (432 → 462).  See `docs/aio-package-delta.txt` for
versions/sizes/SHA-256/snapshot URIs and `docs/B4-AUDIT.md` for the layer/
package/hygiene summary.

## Source provision

- Pinned Debian snapshot `20261231T000000Z` (trixie, trixie-updates,
  trixie-security), signed `.dsc` files, and `apt-get source` URIs/SHA-256
  in `docs/B4-SOURCE-LEDGER.txt` / `docs/B4-SOURCE-SUMMARY.md`.
- Verify `.dsc` signatures/checksums with the Debian archive keyring, then
  download only recorded URIs and verify each SHA-256.  Do not substitute
  another mirror/snapshot.
- The AIO tree carries no old full source/log archives, private keys,
  certificates, credentials, or original container volumes.  No upstream/
  fork push, tag/mainline operation, or actual upstream PR post is made.