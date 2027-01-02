# AIO data contract

Single persistent mount: `/data` (named volume or bind mount).  Everything
persistent the demo needs lives below it; everything temporary is in `/tmp`
(or an explicit ephemeral path) and is not part of the demo's durable state.

## Fixed artifact

`localhost/libvirtualinput-aio:fixed-8293814597`:
ID `a0ac7d49c3023fa498b26a0f4917072ea1fc124a14f63f07a03e50ae547da37d`,
manifest digest `sha256:a7371793a56f1d93a8a81f8c469f16d4d6ca0a169b172c0ae0e58b9c9e5474f6`,
38 layers, runtime 462 installed / 467 dpkg records, main 432 / MWS 78 /
optional 30, sudo `1.9.16p2-3+deb13u9`, User `1000:1000`, entrypoint
`/usr/local/bin/aio-entrypoint.sh`, exposed `8080/tcp`.

Package reference:
`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:d93b4c945e0bc8557ff286699393f54fa2538d3d59b921dfdc83ba174cd96790`
(amd64/linux, 38 layers).  This registry manifest digest differs from the
local fixed manifest digest above; do not assume local/transport/registry
digests are identical.  The package is a push/copy of the fixed image, not a
rebuild.  The publication step records the anonymous-pull result and syncs
this contract in a final doc commit.

## Layout

| Path | Purpose | Persistence |
|---|---|---|
| `/data/home` | real home for UID/GID 1000 (`/home/vinput` symlink) | yes |
| `/data/home/.steam`, `/data/home/.local/share/Steam`, configs, saves | Steam/Steam library optional, user settings/saves | yes |
| `/data/apps` | optional additional applications/data | yes |
| `/data/steam` | optional explicit Steam library root | yes |
| `/data/sunshine` | Sunshine config/state, cert/key, pairings, logs | yes |
| `/data/mws` | MWS DB/config (`/moonlight-web/server` symlink) | yes |
| `/tmp`, `/tmp/aio-runtime`, XDG runtime sockets | tmp/cache/sockets/pid/ready-ephemeral | no (tmpfs/ephemeral) |
| `/tmp/aio-ready`, `/tmp/aio-failure` | ephemeral ready/failure markers | no |

`/home/vinput` is a symlink to `/data/home`; the account passwd home remains
`/home/vinput`, and the process `HOME` is `/home/vinput`, so passwd/home and
the real path agree.  Sunshine state uses `XDG_STATE_HOME=/data/sunshine`;
legacy scripts that hardcode `/tmp/state` get a runtime symlink to the same
directory (not a second copy).  MWS uses `/moonlight-web/server` ->
`/data/mws`.

## Fresh vs existing

- Fresh: `/data/sunshine` and `/data/mws` contain no persistent entries
  (legacy ready/failure/fallback/preflight markers are ignored/removed).  The
  entrypoint generates and validates a demo certificate BEFORE starting the
  stack, sets the demo admin `demo`/`demo` once via the existing HTTPS helper,
  runs the normal PIN pairing helper, verifies the pair/apps, and writes
  `pair.ok` and an atomic `aio-init-complete` marker.  It does not use
  unconditional reset, per-start re-pair, delete-all, auth relaxation, or TLS
  verification disable.
- Existing: an `aio-init-complete` marker or a valid `pair.ok` plus a valid
  cert/key means the volume is existing.  The entrypoint preserves
  credentials/pair and skips fresh setup/pair.  If `pair.ok` exists but the
  init marker is missing (interrupted between pair and marker), it backfills
  the marker without changing credentials.  If the cert/key are
  absent/invalid, or a marker/pair exists without valid credentials, it fails
  rather than regenerating/overwriting; inspect/migrate the volume.
- Partially initialized volumes (e.g. cert/key without `pair.ok`, or other
  state without a pair marker) fail before starting with a clear diagnostic
  and exit 2; the entrypoint does not wipe them.  Legacy
  `/data/sunshine/{ready,failure,fallback,preflight.txt}` are removed as
  ephemeral runtime markers, never credentials/pair.  Use a new volume for a
  fresh demo after backing up/inspecting the old one.
- The demo credentials are demo defaults for the disposable first run; README
  requires changing them for any real/production deployment.  Existing user
  changes/hosts are never overwritten.

## Permissions and mounts

- OCI config user/group 1000:1000, non-root.  Standard editable/sandbox
  profile: rootless/userns (container root maps to a non-root host UID),
  writable rootfs ephemeral on recreate, `/data` persistent, single 8080,
  SSH optional explicit separate loopback publish (e.g. 2222), vinput-only
  sudo (NOPASSWD, no fixed root password) for internal admin/package install.
  Strict profile (separate machine-test/safety evidence, or the boundary when
  the external runtime is no-new-privileges/Restricted):
  `--cap-drop=ALL --security-opt no-new-privileges --read-only
  --tmpfs /tmp --tmpfs /dev/shm --user 1000:1000`,
  which prohibits the sudo escalation; `/tmp` and `/dev/shm` are writable
  tmpfs exceptions, `/data` is the persistent volume, and no host device
  nodes, privileged mode, host networking, rootful Podman, host mounts/
  socket/PID, or additional host input devices are used.  The separate
  optional GPU CDI profile may have CDI/runtime paths or tmpfs/shm writable
  exceptions; those are runtime/CDI exceptions, not host mounts/privileged
  access, and full GPU rendering is not claimed.  Rootless/userns is required;
  rootful UID0=host UID0 or no-new-privileges/Restricted changes/does not
  provide the same guarantee.
- No fixed root/SSH password/private key and no privilege-escalation bypass.
  SSH is off by default (no listener/host publish).  The built-in demo-shell
  mode (`AIO_SSH_MODE=demo-shell`) uses the standard vinput account (UID 1000,
  internal sudo), shell/TTY + SFTP, root login disabled, and sets a disposable
  demo password only when `AIO_SSH_DEMO_PASSWORD` is explicitly supplied at
  runtime; the per-instance ed25519 host key lives under `/data/etc/ssh` and
  persists.  The demo-shell container bind defaults to 0.0.0.0 inside the
  container; host publish remains an explicit loopback example and
  `AIO_SSH_BIND=127.0.0.1` selects container-local-only.  The strict profile
  does not start SSH (sudo/NNP and read-only `/run`).  The fixed image bundles
  `openssh-server` and this built-in launcher; the real localhost no-stack SSH
  acceptance passed 18/18.  The separate public-key-only `aio-sftp` launcher
  remains optional and requires an explicit install/start.  The default
  profile is CPU/libx264.
- User apps are not bundled; `/data/apps` is the import location.  The
  `aio-consumer-run` wrapper runs Type2 AppImages with
  `--appimage-extract-and-run` (no /dev/fuse/extra CAP; per-app compatibility
  untested).  Import/edit/launch: `/data/apps` is owned by 1000:1000 and
  writable by vinput.  The optional SSH guest is `aio-sftp` (1001:1000, no
  sudo), not vinput; it cannot write `/data/apps`.  Use the dedicated
  `/data/incoming` import dir (runtime-created as `aio-sftp:vinput 2770`,
  targeted, no recursive change) for SFTP uploads; vinput copies/edits/
  executes in `/data/apps`.  Runtime setup (as root):
  `install -d -o aio-sftp -g vinput -m 0750 /home/aio-sftp` and
  `install -d -o aio-sftp -g vinput -m 2770 /data/incoming`.
  The launcher uses a StrictModes-safe `/run/aio-sshd/authorized_keys`
  runtime copy, with `ForceCommand internal-sftp -d /data/incoming -u 0002`
  and `PermitTTY no`.  `/data/incoming` is the internal-sftp start directory,
  not a chroot; the guest's real DAC remains the access control and only
  public keys are accepted.  The new image's real localhost no-stack SSH
  acceptance is 18/18.  Otherwise fix `podman cp`-created root-owned files
  with `podman exec -u 0 ... chown 1000:1000` (standard sandbox) or
  `podman unshare chown 1000:1000` on the host path; preserve `/data`
  persistence and do not overwrite existing `/data` auth.  See
  `docs/SFTP-IMPORT.md`.
- The image creates `/data/{home,sunshine,mws,apps,steam}` owned by
  1000:1000; a fresh named volume copies this empty skeleton/ownership up.
  The entrypoint checks writability and symlinks; it does **not** recursively
  chmod/chown existing data.  For bind mounts with unexpected ownership, it
  reports the path and fails rather than changing other data.
- Persistent-data layout: a fresh named volume is the standard copy-up of the
  image's empty `/data/{home,sunshine,mws,apps,steam}` skeleton (1000:1000).
  For an externally supplied empty bind/PVC mount, pre-create those five
  directories (and `/data/incoming` for the optional SFTP import) before
  first start, ensure the mapped UID/GID maps to container 1000:1000 with
  write+traverse on `/data` and the five directories, and let `check_data`
  exit 2 on missing/wrong-owner data instead of recursively chowning existing
  data.  Named-volume copy-up is the standard simple path; bind/PVC empty
  mounts are the external case.  When an optional SSH mode is used,
  `/data/etc/ssh` additionally holds the per-instance host key and (for the
  public-key launcher) authorized_keys; ownership/mode is root-owned (or the
  SSH-user-owned authorized_keys for that launcher) and it is never
  recursively chowned.
- Fixed GPU CDI handoff: use the actual PID1 environment
  `LVI_ACCELERATION=gpu` / `LVI_ENCODER=nvenc` (CPU:
  `LVI_ACCELERATION=cpu`; the PID1 exports `LVI_MODE`/`LVI_FINAL_MODE`
  internally) with the fixed image `fixed-8293814597` above.  The standard
  profile is editable (rootless writable rootfs/default caps/no NNP, internal
  sudo works); the strict profile is `--cap-drop=ALL
  --security-opt no-new-privileges --read-only` (sudo blocked by NNP).
- Never mount the old 2-container original volumes into the AIO container.
  The AIO uses its own named volume (e.g. `libvirtualinput-data`).
- Package ledger: the fixed image above has runtime 462 installed / 467 dpkg
  records, main 432 / mws 78, and label 462;
  `scripts/aio-package-check.py --expect-count 462` passes (sudo
  1.9.16p2-3+deb13u9, 30 delta).  `docs/aio-package-delta.txt` lists the
  30 rows (16 existing + 14 OpenSSH closure); source/snapshot details are in
  `NOTICE.md` and `docs/B4-AUDIT.md` / `docs/B4-SOURCE-LEDGER.txt`.

## Runtime state, config, and menu

- Ready/failure/fallback/preflight live under `/tmp/aio-runtime/state`
  (`LVI_RUNTIME_STATE`), not in `/data/sunshine`.  This avoids stale persistent
  readiness races.  The stack still stores Sunshine config/state/cert/log under
  `/data/sunshine`.
- `sunshine.conf` is managed: it has a `# managed-by: aio-entrypoint` header,
  managed keys (`capture`, `encoder`, `gamepad`, ports, cert/key paths,
  `file_state`, `log_path`, CSRF origins) are rewritten from the selected
  mode/encoder, and other user keys are preserved.  An unmanaged existing
  file is backed up before the merge; managed files are not backed up each
  start.
- `menu.xml` is generated to `menu.xml.tmp`, XML-validated, and atomically
  installed.  A sidecar hash identifies our own generation (replace it); a
  user-edited well-formed menu has the static Terminal/Files/Web Browser/
  Gamepad Test items merged in by `aio-merge-menu.py`, preserving other
  entries/comments; a corrupt menu is backed up once and replaced.  No
  `menu.xml.tmp` is left behind.  `rc.xml`/`autostart` are managed; a user
  edit is backed up once to `.user.bak` before replacement.
- `/data/apps` and `/data/steam` are persistent skeletons.  System demo
  applications (Woof/Freedoom, glmark2-wayland, vkcube, Firefox ESR, Gamepad
  Tester, Terminal/File Manager) are in the image; Steam itself and
  user-installed titles/libraries are not bundled and belong under
  `/data/steam` / `/data/home` when the user adds them.

## Ephemeral vs persistent

- Persistent: home/Steam/user data, `/data/sunshine` (including cert/key),
  `/data/mws` (DB/config/pairings), `/data/apps`, `/data/steam`.
- Ephemeral: `/tmp`, `/tmp/aio-runtime`, XDG runtime sockets, PipeWire/Pulse/
  broker sockets, pid/locks, ready/failure markers, caches.  A stop/recreate
  with the same named volume preserves persistent data; a new volume starts
  fresh (fresh demo/demo).

## OS/runtime notes

- OS package installs are image-layer changes and are not runtime persistence;
  this is stated explicitly.  Steam server runtime/specific games are separate
  verification; no commercial/proprietary client is bundled.  The AIO image
  reuses the public 2-container runtime/source and does not include old staging
  logs/certs/keys/configs or the old original container volumes.