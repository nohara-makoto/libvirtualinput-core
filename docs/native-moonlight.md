# Optional native Moonlight profile (AIO)

The default AIO stays a single 8080 web service.  This document describes an
optional additional publish profile for native Moonlight, intended for
technically verifying the P13 Switch rumble fix by feeling a native stream.
It is not a claim that native reception, FF, or physical gamepad behavior is
measured.

## Port / protocol profile (check the official port table for the actual image pin)

- Internal Sunshine port: `47989` (unchanged).
- Host TCP (same-port options): `47984`, `47989`, `48010`.
- Host UDP: `47998`-`48000`.
- Admin/PIN TCP: `47990` (mic `48002` is usually unnecessary).
- Optional Web/admin publish: host `18096` -> container `8080`; the default
  single 8080 web service is unchanged.

Actual protocol map observed for the pinned v3 image:

| Host port | Protocol / service | Notes |
|---|---|---|
| `47984` | HTTPS Sunshine endpoint | Client certificate required.  Without one the TLS handshake fails with `tlsv13 alert certificate required`.  The AIO demo certificate is self-signed (`CA:FALSE`, SAN `localhost`/`127.0.0.1`).  `/serverinfo` returns 200 XML when presented with the MWS pair client certificate.  `/serverinfo.xml` is not the route (it returns a 404 XML). |
| `47989` | HTTP Sunshine endpoint | `/serverinfo` returns 200 XML.  `/serverinfo.xml` is not the route (it returns a 404 XML).  The XML reports `HttpsPort` 47984 and `ExternalPort` 47989. |
| `47990` | HTTPS Sunshine admin/API | `/api/pin` returns 200 with the server certificate as CA and `demo:demo` (`{"pairings":[]}`); `/api/apps` returns 200 JSON; `/` returns the 200 Sunshine SPA HTML.  `/api/hosts` returns 404 in this build (route/auth note; the MWS API is separate and works on its own port). |
| `48010` | RTSP TCP | TCP listener is present in the container (`0.0.0.0:48010`) and on the host (`127.0.0.1:48010` via rootlessport).  Worker-side `OPTIONS /` and `DESCRIBE /` returned empty responses/connection reset, so the RTSP application handshake on `/` was not obtained in this test.  Actual stream/session requires the Moonlight client/token. |
| `47998`-`48000` UDP | Media/control UDP | The container's UDP media/control ports were not bound before or after the RTSP attempt.  Host UDP `47998`-`48000` are rootlessport forwards (port forwarding), not application media/control sockets. |
| `18096` | Optional Web/admin -> container `8080` | MWS web server.  The MWS API inside the container on `8080` works (`/api/login` 200, `/api/hosts` 200 NDJSON, `/api/apps` 200).  A published `18096` `/api/hosts` with the session cookie returned 401 in the worker test; use the container's `8080` or the web UI flow.  The default single 8080 web service is unchanged. |

The image metadata inspected for the fixed AIO image declares `8080/tcp`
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

## Reproducible command (complete run; all ports in one command)

```sh
# Check the target ports and that the volume does not exist yet, then run.
podman run --rm -d --name lvi-native-check --network bridge \
  -p 127.0.0.1:47984:47984/tcp \
  -p 127.0.0.1:47989:47989/tcp \
  -p 127.0.0.1:48010:48010/tcp \
  -p 127.0.0.1:47990:47990/tcp \
  -p 127.0.0.1:47998-48000:47998-48000/udp \
  -p 127.0.0.1:18096:8080/tcp \
  -v lvi-native-check-data:/data \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173
```

All mappings are same-port.  `18096` is the optional Web/admin publish; the
default single 8080 web service is unchanged.  If `--rm` is used, note that
it removes the container on stop; the named volume `lvi-native-check-data`
persists.  For a persistent container, omit `--rm` or restart with the same
volume.  The container is the trial handoff artifact; do not reuse the owner
18095 AIO/data or other in-use volumes/ports.

## Readiness / endpoint check / handoff (this iteration)

1. Before starting, check that the target TCP/UDP ports are free and that the
   named volume is new/empty.  Start the complete command above, then wait for
   the entrypoint's `LVI_READY` line (not merely host listeners).  Bounded
   wait, then inspect the real logs.
2. Separate the views: `podman port lvi-native-check`; container listeners
   (`podman exec lvi-native-check ss -ltnup` / `ss -lunp`); host listeners
   (`ss -ltnup`).  Expected: container TCP `0.0.0.0` on 47984/47989/47990/
   48010, container UDP 47998-48000 not bound, host rootlessport on
   127.0.0.1 for the TCP ports and UDP forwards 47998-48000.
3. Probe the actual endpoints with bounded retries:
   - `curl -sS http://127.0.0.1:47989/serverinfo` -> 200 XML (route is
     `/serverinfo`, not `/serverinfo.xml`).  Observed: Sunshine
     `7.1.431.-1`, `HttpsPort` 47984, `ExternalPort` 47989,
     `LocalIP` 10.88.0.60, `state=SUNSHINE_SERVER_FREE`.
   - `curl -ksS --cert <MWS client cert> --key <MWS client key>
     https://127.0.0.1:47984/serverinfo` -> 200 XML.  Without the client
     certificate the TLS handshake fails with
     `tlsv13 alert certificate required`; the certificate is the self-signed
     AIO demo certificate (`CA:FALSE`, SAN `localhost`/`127.0.0.1`).  The
     MWS pair client certificate/private key were extracted from the disposable
     volume for this worker check; the private key was not printed and should
     not be copied into a public doc.
   - `curl -ksS --cacert <MWS server cert> -u demo:demo
     https://127.0.0.1:47990/api/pin` -> 200 `{"pairings":[]}`.
     `/api/apps` -> 200 JSON; `/` -> 200 SPA HTML; `/api/hosts` -> 404 in
     this build (route/auth note; the MWS API is separate).
   - MWS API inside the container on `8080`: `/api/login` (demo/demo) 200,
     `/api/hosts` 200 NDJSON, `/api/apps?host_id=...` 200.  The published
     `18096` `/api/hosts` with the session cookie returned 401 in the worker
     test; use the container's `8080` or the web UI flow.
   - RTSP: TCP 48010 is listening in the container and on the host before and
     after the attempt.  Worker-side `OPTIONS /` and `DESCRIBE /` returned
     empty responses/connection reset; the RTSP application handshake on `/`
     was not obtained.  Container UDP 47998-48000 was not bound before or
     after; host UDP 47998-48000 are rootlessport forwards, not application
     media/control sockets.  Actual stream/session requires the Moonlight
     client/token; this is not a native stream PASS.
4. Diagnosis: the previous run's reset/inconclusive probes used
   `/serverinfo.xml` and did not wait for `LVI_READY`; this run waited for
   `LVI_READY` and used `/serverinfo` (200).  The 47984 no-client-cert result
   is a client-certificate requirement, not a reset; the 47990 `/api/hosts`
   404 is a route/auth note, while `/api/pin` and `/api/apps` work.  If a
   probe still resets, narrow the cause (startup/READY, listener scope
   container `0.0.0.0` vs host `127.0.0.1`, network bridge) and fix the wait
   before measuring.
5. Handoff: the disposable trial container `lvi-native-check` (image
   `392c440768e3b740dda0650f63523ff956e8806ca767905a33e70a4f4c1c7bfd`,
   volume `lvi-native-check-data`, 127.0.0.1 ports 47984/47989/48010/47990
   and 18096, UDP 47998-48000) is kept running for the owner's client trial.
   Stop with `podman stop lvi-native-check` (with `--rm`, the container is
   removed; the volume remains; for persistence, restart without `--rm` or
   with the volume).  The owner's client should use the same host loopback,
   manual `127.0.0.1`, PIN `demo/demo` at `https://127.0.0.1:47990`, and a
   separate client's individual PIN (not MWS auto-pair).  A separate-PC LAN
   test is a separate scope; do not publish/unannounced WAN exposure.

## Owner native vibration trial / FF preparation

The worker has no Moonlight CLI/Flatpak, but existing AppImages are present
in `/opt`: `Moonlight-6.0.1`, `6.1.0`, and `6.2.0` (`x86_64`).  The 6.2.0
file was checked as an ELF64 static-pie AppImage (type-2 runtime), SHA256
`787b0dcbd42ae90620e76fb8d77d7c441ba6473a91c2d7fc3a0fc2466f992437`, and
extracted to `AppRun` / `usr/bin/moonlight` with Qt6 libraries; this was a
file/version/extract check only, not a GUI start and not a system-wide
install.  The owner's physical client/pad trial remains on the owner's side.

For the physical trial, use a separate Moonlight client with its own individual
PIN (same host loopback, manual `127.0.0.1`, admin
`https://127.0.0.1:47990` with `demo/demo`; not MWS auto-pair).  A separate-PC
LAN connection is a separate scope; do not publish without permission.

Physical FF notes:

- The server-emulated controller must be the Switch Pro profile and the real
  config/readback must explicitly set `switch_rumble_mode=evdev_legacy`.
  The default `frequency_bands` setup is not comparable for this test.
- Moonlight Qt passes low/high to SDL_GameControllerRumble.  The SDL2 Switch
  HIDAPI backend can mix the same low/high frequencies to left/right, so
  both-side vibration on a physical Switch pad is not necessarily a transfer
  failure.
- Use a left/right independent normal Xbox-style two-motor pad; record the
  model/OS/SDL backend.  Existing P13c/P12 FF producer / `evdev pad_rumble`
  commands and compile checks can be used; experience/measure in order:
  left-only `40000/0 -> 40809/0`, right-only `0/40000 -> 0/40809`, stop
  `0/0`, and dedup stages.
- Moonlight received values and real physical vibration are separate
  evidence.  Prepare concise steps and ask the owner only for the parts that
  need their client/physical pad.  If a dedicated test client cannot be
  obtained/connected, state that accurately; do not turn unmeasured into
  PASS.  The P13b independent upstream dependency does not block native
  profile acceptance.

## Validation status (honest)

- Config-level review: done (entrypoint defaults, image exposed port, profile
  ports, protocol map).
- This iteration: `LVI_READY fresh_setup=1` was reached (stack READY
  `mode=cpu encoder=libx264`, MWS HTTP ready, demo admin `demo/demo`, normal
  PIN pairing).  47989 `/serverinfo` 200 XML, 47984 `/serverinfo` 200 XML
  with the MWS pair client certificate (and the expected client-cert-required
  TLS diagnostic without it), and 47990 `/api/pin` 200 / `/api/apps` 200 /
  admin SPA 200 were verified.  48010 TCP listening was verified in the
  container and on the host.  The RTSP application handshake on `/` was not
  obtained (empty/reset), container UDP 47998-48000 was not bound before or
  after, and host UDP 47998-48000 are rootlessport forwards.  The trial
  container is kept running for handoff.
- Native stream/keyboard/mouse/pad/FF: not performed (UNC) without the
  owner's native client and physical pad.  Port/listener checks and the MWS
  API are not native PASS.  A real-device/native-client experience may be a
  separate proposal.
- No new image build; no changes to the owner 18095 AIO/data/other
  containers/volumes/ports/GPU/LFM3; the disposable `lvi-native-check` /
  `lvi-native-check-data` are new and owned by this test.  No deletions of
  owner resources; no public image/tag changes.
