# C ABI Example

The stable C ABI is declared in `include/virtualinput.h` and documented in
`docs/api.md` (v1). The broker/client library is
`libvirtualinput.so.0` / `libvirtualinput.a` (amd64) or the i386 copies under
`lib/i386/`. `vinputd` is the musl-static broker; the client library is glibc-
linked. The preload/udev shims are separate.

## Minimal producer example

```c
#include <stdio.h>
#include <virtualinput.h>

int main(void) {
    vi_context *ctx = NULL;
    vi_device_id id;
    vi_event ev;

    if (vi_connect(NULL, &ctx) != 0) {
        fprintf(stderr, "vi_connect failed\n");
        return 1;
    }
    if (vi_create_profile(ctx, "xbox360-compatible-v1", &id) != 0) {
        fprintf(stderr, "vi_create_profile failed\n");
        vi_disconnect(ctx);
        return 1;
    }

    /* Example: button press (type/code/value depend on the profile/ABI).
       Use the documented event codes for your profile; this is illustrative. */
    ev.type = 1;       /* EV_KEY example; verify against the ABI/profile */
    ev.code = 304;     /* example code */
    ev.value = 1;
    if (vi_submit(ctx, id, &ev, 1) != 0) {
        fprintf(stderr, "vi_submit failed\n");
        vi_destroy(ctx, id);
        vi_disconnect(ctx);
        return 1;
    }

    vi_destroy(ctx, id);
    vi_disconnect(ctx);
    return 0;
}
```

Build/link (amd64, installed under `~/.local/libvirtualinput/current`):

```sh
cc -o producer producer.c \
  -I"$HOME/.local/libvirtualinput/current/include" \
  -L"$HOME/.local/libvirtualinput/current/lib" -lvirtualinput
```

The exact linker name/SONAME and runtime loader path depend on the install
layout. `libvirtualinput.so.0` is the SONAME; use `-l:libvirtualinput.so.0` or
set `LD_LIBRARY_PATH`/`rpath` appropriately. For a static link, use
`libvirtualinput.a` (dependency/ordering caveats apply). For i386, use the
`lib/i386` libraries and a 32-bit compiler/toolchain; the broker remains amd64.

## Consumer/read side

The C ABI is primarily a producer/client API. Consumers normally read the
virtual device through evdev (or use `vinputctl run --role=consumer`). The
The shim/preload can present the device to applications; scopes/denials are
documented in `SECURITY.md` if present.

## Notes

- Check return codes; the ABI does not guarantee that every profile/device
  combination is supported. Use `vinputctl doctor`/`list --json` for the local
  broker state.
- Persistent devices and multi-producer leases have their own semantics; see
  the preload/udev shim documentation.
- FF/motion support depends on the profile/path and test evidence; do not assume
  every device/profile supports every feature.
- The preload is not a security sandbox; see `SECURITY.md` if present.
- ABI-breaking changes require a major version; v0.1.0 is SONAME `libvirtualinput.so.0`.
