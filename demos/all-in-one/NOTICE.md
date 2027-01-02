# All-in-One — notices/license/source references

This AIO tree is additive AIO-only output. It reuses the public 2-container
runtime/recipe at
`https://github.com/nohara-makoto/libvirtualinput-demo-release` @
`091b73ce27a392320b59c7e078031274d853a46f` and the public immutable image
digests:

- main/platform: `sha256:da0d56478f26ca079a1cad4c617d1c7e5e9d6b10a23e6f8ab5153661d732b3c0`
  (remote/Packages version `b9dda8e7…`; config `6cac654d…`; 432 packages)
- MWS/platform: `sha256:01f17d146cf2f6745bd4a2b77d7fa2db33126180de51f42f740525841ab14e0f`
  (remote/Packages version `57958393…`; config `9150e2ba…`; 78-package lock)

The MWS 78 packages are a subset of the main 432-package rootfs; the MWS
application binary/static are copied explicitly, and MWS server state is not
copied (it is the persistent `/data/mws` path).

## Upstream/components

- Sunshine: GPL-3.0; the build pin/patch is documented in the public 2-container
  recipe/NOTICE and `REPRO-MANIFEST.tsv`. The AIO does not add a new Sunshine
  build or upstream change.
- libvirtualhid: MIT core + SAL boundary; P13a patch documented in the public
  recipe. The AIO does not modify upstream.
- MWS: third-party archive/license in the public 2-container recipe; the AIO
  copies only `/moonlight-web/web-server` and `/moonlight-web/static`.
- Reused/adapted scripts: `runtime/stack-unified.sh`, `runtime/entrypoint-unified.sh`
  behavior, `launcher/demo-setup.sh`, and `launcher/quickstart-pair.py` are
  MPL-2.0 (public 2-container recipe). The AIO entrypoint is MPL-2.0.
- Full license texts and per-file acquisition are in this tree's `licenses/`,
  `NOTICE.md`, `docs/FILE-LICENSES.md`, `docs/B4-AUDIT.md`, and
  `docs/B4-SOURCE-LEDGER.txt`; the public 2-container repo also carries
  `licenses/`, `NOTICE.md`, `docs/FILE-LICENSES.md`, and
  `REPRO-MANIFEST.tsv`.  This AIO tree links to those public sources rather
  than carrying old private archives/keys/configs/logs.

## Additional Debian runtime packages (image layer)

The restored demo payload installs these Debian packages as image layers (not
runtime persistence); their license texts are in the image at
`/usr/share/doc/<pkg>/copyright` and `/usr/share/common-licenses/`:

- `woof-doom` (15.2.0+dfsg-1): GPL-2+ (with MIT parts)
- `freedoom` (0.13.0-2): BSD-3-clause / CC0-1.0 / MIT components
- `glmark2-wayland` and `glmark2-data` (2023.01+dfsg-2): GPL-3+
- `firefox-esr` (153.9.0esr-1~deb13u1): MPL-2.0 / MPL-1.1 / GPL-2 / GPL-3 /
  LGPL components (see the package copyright for the exact combined terms)
- `libevent-2.1-7t64` (2.1.13-stable-1~deb13u1): BSD-3-clause
- `libfluidsynth3` (2.4.4+dfsg-1+deb13u3): LGPL-2.1+
- `libinstpatch-1.0-2` (1.1.6-1+b2): LGPL-2.1
- `libnspr4` (2:4.36-1): MPL-2.0
- `libopenal-data` / `libopenal1` (1:1.24.2-1): LGPL-2+
- `libsdl2-net-2.0-0` (2.2.0+dfsg-3): zlib/libpng
- `libxmp4` (4.6.2-2): MIT
- `libyyjson0` (0.10.0+ds-1+b1): Expat
- `timgm6mb-soundfont` (1.3-5): GPL-2
- `sudo` (1.9.16p2-3+deb13u9): GPL-2.0
- `vulkan-tools`, `mesa-utils`, and their shared libraries: the upstream
  MIT/BSD/LGPL/Apache components listed in their Debian copyrights.

The full 16-package delta (432 → 448), with snapshot URI/size/MD5/SHA-256, is
in `docs/B4-AUDIT.md`; the exact 16 .deb SHA-256 values were downloaded from
the signed snapshot `20261231T000000Z` and recorded there (sudo
1.9.16p2-3+deb13u9: 2,089,364 B / `890f4df01c8d753988a4a11a950a34f7e8537e5406605b5451f6293efa4f94af`).  No old private
assets, host bind-mounted games, commercial/proprietary games, or unverified
credentials are included.  The public 2-container NOTICE and
`docs/FILE-LICENSES.md` remain the reference for the reused runtime/scripts.

## Source distribution / NOTICE conditions

The exact source ledger is `docs/B4-SOURCE-LEDGER.txt`: the pinned
`/etc/apt/sources.list.d` (snapshot `20261231T000000Z`, suites trixie,
trixie-updates and trixie-security, `Signed-By` Debian archive keyring,
`Check-Valid-Until: no`), the full `apt-get source --print-uris` output for the
16 delta packages (including sudo), and for each package the `.dsc`, main orig
tar and debian tar URIs/sizes/SHA-256.  For sudo: `.dsc`
`sudo_1.9.16p2-3+deb13u9.dsc` 2,180 B / `8fb16ae595af0c04848d9b9cec83bee308c6cc3d61b0d272067217ba46380078`,
orig `sudo_1.9.16p2.orig.tar.gz` 5,398,419 B /
`976aa56d3e3b2a75593307864288addb748c9c136e25d95a9cc699aafa77239c`,
debian tar `sudo_1.9.16p2-3+deb13u9.debian.tar.xz` 92,792 B /
`8e671c82bc011f808be35f73fc68368456d38d934cb371b50a67270513d650ab`, and
binary `sudo_1.9.16p2-3+deb13u9_amd64.deb` 2,089,364 B /
`890f4df01c8d753988a4a11a950a34f7e8537e5406605b5451f6293efa4f94af`.  The .dsc
is clearsigned (key ID `6852D7634180AAE6088C83EAD54D300C376391C9`,
mh+debian-packages@zugschlus.de, made 2026-12-23); the Debian Sudo SCD key is
not vendored in this tree, so cryptographic gpgv verification with that key is
not claimed; the .dsc SHA-256 and embedded checksums are recorded.  Firefox
ESR has 105 URIs = `.dsc` + `orig.tar.xz` + `debian.tar.xz` + 102 l10n
tarballs.  The signed index is the Debian snapshot
Release/InRelease and the `.dsc` files at that snapshot; the ledger URIs/hashes
were compared exactly against each `.dsc` `Checksums-Sha256` (15/15 `.dsc`
downloaded only, 133 files, all SHA256+size match, 0 mismatches; no tar/l10n
artifacts downloaded; the same comparison is reproducible via
`tests/compare_dsc_checksums.py` (exit 0 only on full match)).  Acquisition/reproduction procedure: use the pinned
snapshot suite, verify the `.dsc` signature/checksums with the Debian archive
keyring, then download only the recorded URIs and verify each SHA-256; do not
substitute another mirror or snapshot.  Distribution conditions: this AIO tree
carries no old full source/log archives, private keys, certificates, credentials,
or original container volumes; the 15-package license texts are in the image at
`/usr/share/doc/<pkg>/copyright` and `/usr/share/common-licenses/` and in the
public repo licenses/FILE-LICENSES/NOTICE; this ledger plus this NOTICE is the
provision record.  No upstream/fork push, tag/mainline operation, or actual
upstream PR post is made.

### OpenSSH (built-in demo-shell, opt-in)

- `openssh-server`/`openssh-client`/`openssh-sftp-server` `1:10.0p1-7+deb13u4`
  from the signed Debian snapshot `20261231T000000Z` (trixie,
  trixie-updates, trixie-security), with the 14-package closure (including
  libcbor0.10, libfido2-1, libsystemd-shared, libtext-charwidth-perl,
  libtext-wrapi18n-perl, libwrap0, libwtmpdb0, runit-helper, sensible-utils,
  systemd, ucf) listed with versions/sizes/SHA-256/snapshot URIs in
  `docs/aio-package-delta.txt` (30 rows total: 16 existing + 14 OpenSSH).
- The AIO does not modify OpenSSH. It is installed with
  `/usr/sbin/policy-rc.d` exiting 101 during the build (postinst auto-start/
  key generation suppressed), and generated host keys/systemd symlinks//run/sshd
  are removed in the same build layer. The demo-shell launcher creates a
  per-instance ed25519 host key under `/data/etc/ssh` at runtime (0600 root);
  no host key or password hash is baked into any layer. SSH is off by default
  and starts only with `AIO_SSH_MODE=demo-shell`.
- OpenSSH is BSD-3-clause; the Debian package copyright/license files are in
  the image at `/usr/share/doc/openssh-*/copyright` and the snapshot source
  URI. The 14-package binary closure is `docs/aio-package-delta.txt`;
  `openssh 1:10.0p1-7+deb13u4` is also recorded in
  `docs/B4-SOURCE-LEDGER.txt` / `B4-SOURCE-SUMMARY.md` with the signed
  snapshot URIs, SHA-256, signing key/fingerprint (the tag2upload key expired
  2026-03-13, so a currently valid signature is not claimed), attribution and
  source offer method (snapshot + `apt-get source`). The AIO does not vendor
  the tarballs.

## Hygiene

This tree contains no old full source/log archives, private keys, certificates,
credentials, or original container volumes. The AIO image copies only the MWS
application binary + static and does not copy MWS server state; `/data/sunshine`
and `/data/mws` are persistent runtime data, created/used at runtime. The
existing public 2-container images/source/tag/runtime are preserved and not
replaced. No upstream/fork push, tag/mainline operation, or actual upstream PR
post is made by this repository.