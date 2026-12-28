# Quick Start

This is a short public quick start. Build/install details are in `docs/build.md`,
`docs/distribution.md`; the C ABI is in `docs/api.md` and
`docs/cabi-example.md`.

## 1. Use a prebuilt Core tarball (no build tools)

Download the standard or wayland tarball for amd64 from the release (or build
with `scripts/make_dist.sh`), then install as a normal user:

```sh
tar xf libvirtualinput-0.1.0-linux-amd64.tar.gz
cd libvirtualinput-0.1.0-linux-amd64
sha256sum -c MANIFEST.txt
./scripts/install.sh --user --link-current
```

The install creates `~/.local/libvirtualinput/<deploy-id>` and points `current`
at it (only when `--link-current` is given). The deploy id embeds the build
commit; the tarball's `BUILD-INFO.txt`/`VERSION` records it.

## 2. Run the broker and a consumer

```sh
export XDG_RUNTIME_DIR="$(mktemp -d)"; chmod 700 "$XDG_RUNTIME_DIR"
export VINPUT_SOCKET="$XDG_RUNTIME_DIR/control.sock"
~/.local/libvirtualinput/current/bin/vinputd --socket "$VINPUT_SOCKET" &
~/.local/libvirtualinput/current/bin/vinputctl doctor
~/.local/libvirtualinput/current/bin/vinputctl run --role=consumer -- evtest /dev/input/event1000
```

`vinputctl run` starts the producer/consumer with the appropriate preload/
environment. `vinputctl demo` creates a temporary virtual gamepad, emits
button/axis events, and destroys it. Persistent devices:

```sh
~/.local/libvirtualinput/current/bin/vinputctl persist create vinput-keyboard-v1
~/.local/libvirtualinput/current/bin/vinputctl persist create vinput-mouse-rel-v1
~/.local/libvirtualinput/current/bin/vinputctl persist list --json
```

## 3. C ABI example

```c
#include <virtualinput.h>
#include <stdio.h>

int main(void) {
    vi_context *ctx = NULL;
    if (vi_connect(NULL, &ctx) != 0) return 1;
    vi_device_id id;
    if (vi_create_profile(ctx, "xbox360-compatible-v1", &id) != 0) return 1;
    vi_event ev = { .type = 1, .code = 304, .value = 1 }; /* example key event */
    if (vi_submit(ctx, id, &ev, 1) != 0) return 1;
    vi_destroy(ctx, id);
    vi_disconnect(ctx);
    return 0;
}
```

Compile/link against the installed header/library (see `docs/cabi-example.md` for
full examples and i386 notes).

## 4. Non-privileged OCI example

Use a rootless Podman/Docker container with `--cap-drop ALL`, non-root, and (for
GPU) host CDI/device access; do not pass host `/dev/input` or use privileged
mode as the default. See `docs/unprivileged-oci.md`. The
Wayland/Labwc desktop is an RC3/preview; the Core tarball itself is independent
of the image.

## 5. Sunshine/Moonlight examples

Sunshine/Moonlight integration is an application/preview use case, not a Core
dependency. See `docs/sunshine-light.md`, `docs/moonlight-light.md`, and
`examples/`. Pair with the normal Sunshine Web UI PIN; do not rely on an
automated `-0` PIN stdin path. The Wayland desktop RC3 requires human Moonlight
acceptance before stable use.

## 6. Test

```bash
cargo build --locked
cmake -S . -B build -G Ninja
cmake --build build
ctest --test-dir build --output-on-failure
cargo test --locked
```

Environment-dependent tests may SKIP with a reason; that is different from a
PASS or a silent drop. See `docs/public-compatibility-summary.md` and `docs/known-limitations.md`.
