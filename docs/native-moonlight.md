# Optional native Moonlight profile (AIO)

The default AIO stays a single 8080 web service.  This document describes an
optional additional publish profile for native Moonlight, intended for
technically verifying the P13 Switch rumble fix by feeling a native stream.
It is not a claim that native reception, FF, or physical gamepad behavior is
measured.

## Port profile (check the official port table for the actual image pin)

- Internal Sunshine port: `47989` (unchanged).
- Host TCP (same-port options): `47984`, `47989`, `48010`.
- Host UDP: `47998`-`48000`.
- Admin/PIN TCP: `47990` (mic `48002` is usually unnecessary).
- Optional Web/admin publish: host `18096` -> container `8080`; the default
  single 8080 web service is unchanged.
- The image metadata inspected for the fixed AIO image declares `8080/tcp`
  only; the entrypoint defaults `PORT=47989` and
  `LVI_CSRF_WEB_PORT=47990`.  Additional publishes require the Sunshine/admin
  processes to listen on those ports; verify at runtime.  Each listed host
  port maps to its same container port; 47984/47989/48010 are distinct
  HTTP/HTTPS/RTSP services, not aliases of one port.

## Bind / pairing / access

- Loopback bind is the default; from this host's Moonlight, add the manual IP
  and use a separate client's individual PIN pairing.  Do not confuse this
  with MWS auto-pairing.
- Sunshine admin remains on localhost.  This profile does not assume multiple
  simultaneous clients or recording.
- For a different PC, use an explicit LAN private scope with appropriate
  authentication/access restrictions.  Do not use demo/demo LAN-unrestricted,
  WAN exposure, or UPnP.  A real LAN test is separate.
- Do not touch existing deployments/data/other services/in-use ports.  Use a
  separate container name/disposable volume and check ports first.  A new
  image build is not required.

## Reproducible commands (placeholders; adjust image/volume/ports)

```sh
# Check the target ports are free first, then use a separate name/volume.
podman run -d --name lvi-native-check \
  -p 127.0.0.1:47984:47984/tcp -p 127.0.0.1:47989:47989/tcp \
  -p 127.0.0.1:48010:48010/tcp \
  -p 127.0.0.1:47990:47990/tcp \
  -p 127.0.0.1:47998-48000:47998-48000/udp \
  -v lvi-native-check:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173
```

Optional web/admin publish (default single 8080 web unchanged):

```sh
  -p 127.0.0.1:18096:8080/tcp
```

If `--rm` is used, note that it removes the container; use a named volume or
bind mount (or omit `--rm`) for `/data` persistence, because an anonymous
container filesystem is lost with the container.

Then check the listeners (host and, if needed, inside the container) and the
Sunshine/admin endpoints before attempting pairing.  Use a separate Moonlight
client with its own PIN; do not use the MWS auto-pair flow.  A real native
stream, keyboard/mouse/pad, and FF require a native client and physical
input/rumble hardware.

## Runtime check (this iteration)

- Host ports 47984/47989/47990/48010 TCP and 47998-48000 UDP were free
  (no listeners).  The current v3 AIO image was present locally
  (`ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9...`,
  image ID `392c440768e3b740dda0650f63523ff956e8806ca767905a33e70a4f4c1c7bfd`).
- A disposable rootless container (`lvi-native-check`, new volume
  `lvi-native-check`) was started with the optional profile using 127.0.0.1
  binds only: 47984 -> 47984, 47989 -> 47989, 48010 -> 48010,
  47990 -> 47990, UDP 47998-48000 same, and Web 8080 on host 18096.  An
  earlier run used an incorrect mapping (47984/48010 -> 47989); that mapping
  is retracted.  The corrected run confirmed all five required listeners plus
  the optional Web 18096 (pasta rootless forwarding); HTTP/HTTPS/RTSP application probes reset/inconclusive
  at that moment (not a pass).  Logs showed the AIO data layout, demo
  certificate, CPU/libx264 fallback, and unified stack start.  The
  container/volume were then stopped/removed; nothing was left running.
- No Moonlight native client was available (no CLI/flatpak install), so
  pairing, an actual native stream, keyboard/mouse/pad input, and FF were not
  performed (UNC).  Machine-side P13c/P12 FF fixture expectations remain:
  40000/0 -> quantized left 40809/right 0, 0/40000 -> left 0/right 40809,
  stop 0/0, and dedup stages; these are not a native controller-output claim.
- Port checking or MWS alone is not native PASS.  No new image build; no
  existing deployment/data/other services/in-use ports were touched; no
  deletions.

## Validation status (honest)

- Config-level review: done (entrypoint defaults, image exposed port, profile
  ports).
- Runtime listener/bind/pair and actual native stream/keyboard/mouse/pad/FF:
  not performed in this iteration (UNC) in an environment without a native
  Moonlight client and physical gamepad/rumble.  Port checking or MWS alone
  is not native PASS.  A real-device/native-client experience may be a separate
  proposal.
- No new image build; no changes to existing trial/container/data/other
  services/in-use ports; no deletions.
