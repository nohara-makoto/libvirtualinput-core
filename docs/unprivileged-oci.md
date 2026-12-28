# Unprivileged OCI Usage

The Core library is designed to run without root. OCI/desktop images are a
separate use case; the Wayland/Labwc desktop is RC3/preview and requires human
Moonlight acceptance before stable use. The Core tarball does not bundle the
OCI image's third-party runtime components.

## Rootless Podman/Docker principles

- Run as a non-root user (UID/GID mapped); do not use `--privileged` or host
  `/dev/input`, `/dev/uinput`, `/dev/uhid`, or the host PID namespace as the
  default.
- Use `--cap-drop ALL` (add only specific capabilities if a documented test
  requires them), `--security-opt no-new-privileges`, and read-only
  filesystems/tmpfs where possible.
- For GPU/NVENC, use the host driver/CDI/device-provided GPU stack (e.g.
  `--device=nvidia.com/gpu=0` with CDI) rather than bundling NVIDIA drivers/
  userspace. The Core tarball contains no NVIDIA libraries.
- Keep persistent state in a named volume/user-owned directory; do not write to
  the image/read-only root. Certificates/pairing/state should be scoped and
  backed up; do not commit them.
- Expose only the required Sunshine/control ports; use the Web UI PIN for
  pairing. Do not use automated `-0` PIN stdin as the primary procedure.
- The preload/shim scope is application/session; do not assume it is a security
  sandbox.

## Example (rootless Podman, illustrative)

```sh
podman run --rm -it \
  --user 1000 --group-add keep-groups \
  --cap-drop ALL --security-opt no-new-privileges \
  --read-only --tmpfs /tmp \
  -v "$PWD/state:/tmp/state:rw" \
  localhost/libvirtualinput-desktop:rc3-preview
```

Exact image/entrypoint/ports/depends on the RC3 preview image and host. The
official Core tarball can be installed inside a container too; use the
installer/scripts and the same least-privilege principles. GPU/CDI examples are
not included in the Core tarball; they are part of the separate OCI preview
image. They are not a guarantee for every host/driver.

## Lifecycle/recovery

- Persist state only where needed; test stop/start and broker/container restarts.
- Stale sockets/device nodes should be handled by the entrypoint/cleanup or
  recreated; do not blindly kill host processes.
- Logs should avoid secrets/pairing codes/user data; redact before sharing.
- The RC3 image is a preview; the Core tarball is the independent public Core
  artifact. Do not confuse the Wayland desktop image maturity with the Core
  variant maturity.

See `docs/unprivileged-oci.md` for Core container usage (acceptance items, all
MANUAL TEST REQUIRED until human results are recorded).
