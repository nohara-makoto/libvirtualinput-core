# SSH/SFTP import and optional access

This document describes the optional SSH/SFTP paths and the `/data/incoming`
import workflow.  SSH is off by default: the standard quickstart publishes
only 8080 (MWS) and keeps Sunshine admin on internal HTTPS 47990.  Do not
expose the demo password or SSH to the public internet.

## Built-in demo-shell (new, opt-in)

Start a normal stack with explicit demo-shell SSH and a disposable password:

```sh
podman run --rm -d --name lvi-demo-ssh \
  --network bridge -p 127.0.0.1:2222:2222 \
  -e AIO_SSH_MODE=demo-shell \
  -e AIO_SSH_DEMO_PASSWORD=demo \
  -v libvirtualinput-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173
```

- The image reference is the public v3/latest digest (tag
  `webfix-8297956028-r1`); for a localhost-only run this is the same public
  digest.  If a localhost tag is used, it must resolve to that digest — do not
  use the old `fixed-8293814597` tag as the current reference.
- Starts OpenSSH on container 0.0.0.0:2222; the documented host publish is
  loopback only.  Set `AIO_SSH_BIND=127.0.0.1` for container-local-only.
- Logs in as `vinput` (UID 1000, internal sudo) with shell/TTY and SFTP.
  Root remote login is disabled.
- The disposable demo password is set on `vinput` only because
  `AIO_SSH_DEMO_PASSWORD=demo` was explicitly passed; it is runtime-only,
  never baked into the image, and never logged.  Omit it to disable password
  authentication.
- An optional public key for `vinput` can be supplied with
  `AIO_SSH_AUTHORIZED_KEY`.
- The per-instance ed25519 host key is generated under `/data/etc/ssh` on
  first start and persists; removing it regenerates it (clients see a
  host-key change).
- The launcher uses a standalone `/run/aio-sshd/sshd_config` validated by
  `sshd -t`, `PermitRootLogin no`, password auth only when the demo password
  was set, `KbdInteractiveAuthentication no`, no agent/TCP/X11 forwarding or
  tunnels, `AllowUsers vinput`, `UsePAM no`, `PermitTTY yes`, and
  `Subsystem sftp internal-sftp` with no `ForceCommand` (shell/TTY allowed,
  SFTP also available).
- The strict profile (`--cap-drop=ALL
  --security-opt no-new-privileges --read-only --user 1000:1000`) does not
  start SSH: sudo is blocked by NNP and `/run` is read-only; the single 8080
  port remains.
- The fixed image bundles `openssh-server` with the 14-package closure and
  suppresses postinst auto-start/key generation; generated host keys are
  removed in the build layer.  No SSH key or password hash is baked into any
  layer.  The real localhost no-stack SSH acceptance passed 18/18
  (shell/UID/sudo, scp+sftp, wrong password/root rejection, host-key
  persistence, default no listener, strict refusal, no-credentials exit 7).

## Public-key-only `aio-sftp` guest (optional, separate)

`launcher/aio-sshd-sandbox.sh` remains the separate disposable-sandbox
launcher for the dedicated `aio-sftp` guest (default UID 1001/GID 1000, no
sudo, locked/empty password with `PermitEmptyPasswords no`/
`PasswordAuthentication no`).  It uses a user-supplied public key,
`/data/etc/ssh/authorized_keys` (guest-owned 0600, append/dedupe, no
overwrite, no recursive chown), a unique root-only per-data host key, and a
standalone `/run/aio-sshd` config with
`ForceCommand internal-sftp -d /data/incoming -u 0002`, `PermitTTY no`, and
`PasswordAuthentication no`.  The default bind is container-local
127.0.0.1:2222; for an optional host-published case start with
`AIO_SSH_USER=aio-sftp AIO_SSH_BIND=0.0.0.0` and add
`-p 127.0.0.1:2222:2222` (host loopback only).  It is not enabled by default
and does not change the standard single-port path.

## `/data/incoming` import workflow

1. Ensure the runtime directories exist (as root inside the standard
   sandbox; the entrypoint creates `/data/incoming` with
   `aio-sftp:vinput 2770` when using the public-key launcher):
   ```sh
   install -d -o aio-sftp -g vinput -m 0750 /home/aio-sftp
   install -d -o aio-sftp -g vinput -m 2770 /data/incoming
   ```
2. Upload a file to `/data/incoming` with the `aio-sftp` guest
   (`ForceCommand internal-sftp -d /data/incoming -u 0002`, `PermitTTY no`,
   public keys only).  `/data/incoming` is the internal-sftp start directory,
   not a chroot; the guest's real DAC remains the access control.
3. As `vinput`, copy/edit the file into `/data/apps` and, if needed, fix
   ownership (`/data/apps` is 1000:1000 and writable by vinput).  Then run
   it through the consumer wrapper:
   ```sh
   /usr/local/bin/aio-consumer-run /data/apps/my.AppImage --appimage-extract-and-run
   ```
4. Without SSH, a host copy followed by an ownership fix is valid:
   `podman cp` can create root-owned files, so run
   `podman exec -u 0 <container> chown 1000:1000 /data/apps/...` in the
   standard sandbox, or `podman unshare chown 1000:1000` on the host path.
   Preserve `/data` persistence and do not overwrite existing `/data` auth.

## `vinput` vs `aio-sftp`: `/data/apps` vs `/data/incoming`

`/data/apps` is owned by 1000:1000 and writable by `vinput`; it is the
executable/import path used by `aio-consumer-run`.  The optional public-key-only
`aio-sftp` guest (1001:1000, no sudo) cannot write `/data/apps`; it uploads to
`/data/incoming` (runtime-created `aio-sftp:vinput 2770`), and `vinput` then
copies/edits the file into `/data/apps`.  The built-in demo-shell logs in as
`vinput` and can use `/data/apps` directly.  Do not give the `aio-sftp` guest
write access to `/data/apps` or recursively chown it.

## AppImage launch from the streamed desktop terminal

Launch Type2 AppImages from the streamed desktop terminal (the terminal inside
the desktop session), e.g.
`/usr/local/bin/aio-consumer-run /data/apps/my.AppImage --appimage-extract-and-run`
(or with `APPIMAGE_EXTRACT_AND_RUN=1`), so the app runs in the desktop session.
Launching from a non-graphical SSH/host shell may miss desktop integration;
per-app compatibility/renderer behavior remains unverified.

The optional SSH guest is `aio-sftp` (1001:1000, no sudo), not `vinput`; it
cannot write `/data/apps`.  The entrypoint never recursively chmod/chowns
existing data; bind-mount ownership problems are diagnosed.  Per-app
compatibility/renderer behavior is untested; user-supplied apps are not
bundled.