### Input integration with LD_PRELOAD (third-party, experimental)

Some third-party setups let apps receive input from virtual devices that
Sunshine creates/feeds, without host input device passthrough or host input
service sockets, using a process-scoped `LD_PRELOAD` compatibility layer and a
broker.  Sunshine receives client input and creates/feeds virtual devices for
apps; GPU acceleration may require GPU devices/CDI.  This is not a Sunshine
feature, is not supported by the Sunshine project, and does not replace a
kernel driver or provide a security sandbox.

Illustrative producer launch (paths/variables vary by setup):

```sh
env VINPUT_MODE=virtual VINPUT_ROLE=producer VINPUT_REAL_INPUT=deny \
    VINPUT_PERSIST=1 VINPUT_SOCKET="$VINPUT_SOCKET" \
    LD_PRELOAD="$V/lib/libvinput-preload.so" \
    WAYLAND_DISPLAY="$SOCK" XDG_RUNTIME_DIR="$RUNTIME" \
    /usr/bin/sunshine "$CONF"
```

A separate consumer wrapper/`vinputctl`/udev shim can provide the input side.
In the reference demo, keyboard/mouse use the existing Wayland virtual-input
bridge and gamepads use the LD_PRELOAD/udev consumer path; the demo runs on
standard Labwc 0.8.3/wlroots 0.18.2 without compositor source changes.  The
demo's Sunshine/libvirtualhid includes separate compatibility patches (for
example Switch rumble); those are not required for the LD_PRELOAD input
integration itself.  A local clean/package build/version smoke is not a full
actual-input proof.

Without host input devices, a plain `ls` shows no `/dev/input`/`/dev/uinput`
entries; with the preload and the demo environment the virtual nodes are
visible.  This is an app-scoped compatibility layer, not a security sandbox or
a static-binary compatibility guarantee.  Run it in a rootless/unprivileged
OCI container with only the needed ports (for example the demo's single 8080
web port), no host input device passthrough or host input service sockets; GPU
acceleration may require GPU devices/CDI, and no system-wide
`/etc/ld.so.preload`.  GPU support is optional and depends on the runtime/GPU
setup; the demo has been used with CPU and optional GPU on the same image, but
individual accelerators, FF, Steam, and native Moonlight behavior are not
measured here.  Third-party components have their own licenses.

Complete working example (third-party, experimental, no Sunshine support):
https://github.com/nohara-makoto/libvirtualinput-core/tree/main/demos/all-in-one
(public v3/latest digest
`sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`).
The default demo web is a single loopback 8080 service; the demo credential is
a third-party disposable demo.  See the linked README for the full pull/run
steps rather than duplicating them here.
