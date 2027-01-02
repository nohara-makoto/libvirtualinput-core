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
| `47989` | HTTP Sunshine endpoint | `/serverinfo` returns 200 XML; `/serverinfo.xml` is not the route (404 XML).  The XML reports `HttpsPort` 47984 and `ExternalPort` 47989. |
| `47984` | HTTPS Sunshine endpoint | Client certificate required; without one the TLS handshake fails with `tlsv13 alert certificate required`.  The AIO demo certificate is self-signed (`CA:FALSE`, SAN `localhost`/`127.0.0.1`).  `/serverinfo` returns 200 XML with the MWS pair client certificate; `/serverinfo.xml` is not the route (404 XML). |
| `48010` | RTSP TCP | TCP listener is present in the container (`0.0.0.0:48010`) and on the host (`127.0.0.1:48010` via rootlessport).  Idle `OPTIONS /`/`DESCRIBE /` returning empty/connection reset is the expected Sunshine 30662b32 `src/rtsp.cpp` `handle_accept` L514-539 behavior (idle TCP closed without a pending launch), not a fault; actual stream/session requires a native pair/launch.  UDP app session/stream/input/FF remain unconfirmed. |
| `47990` | HTTPS Sunshine admin/API | HTTP Basic auth `demo:demo` for the admin/API.  `/api/pin` returns 200 with the server certificate as CA and `demo:demo` (`{"pairings":[]}`); `/api/apps` returns 200 JSON; `/` returns the 200 Sunshine SPA HTML.  `/api/hosts` returns 404 in this build (route/auth note; the MWS API is separate and works on its own port). |
| `47998`-`48000` UDP | Media/control UDP | The container's UDP media/control ports were not bound before or after the RTSP attempt.  Host UDP `47998`-`48000` are rootlessport forwards (port forwarding), not application media/control sockets. |
| `18096` | Optional Web/admin -> container `8080` (the same-port exception) | MWS web server.  The MWS API inside the container on `8080` works (`/api/login` 200, `/api/hosts` 200 NDJSON, `/api/apps` 200).  A published `18096` `/api/hosts` with the session cookie returned 401 in the test run; that 401 means the published 18096 web UI/API was not actually verified through that path.  Use the container's `8080` or the web UI flow.  The default single 8080 web service is unchanged. |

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

All native-profile TCP/UDP mappings are same-port; the only exception is the optional Web `18096 -> 8080` publish.  The
default single 8080 web service is unchanged.  If `--rm` is used, note that
it removes the container on stop; the named volume `lvi-native-check-data`
persists.  For a persistent container, omit `--rm` or restart with the same
volume.  The container is the trial handoff artifact; do not reuse the owner
18095 AIO/data or other in-use volumes/ports.

LAN-only native handoff for a Windows client (admin/Web stay loopback):

```sh
podman run --rm -d --name lvi-native-check --network bridge \
  -p <private-lan-ipv4>:47984:47984/tcp \
  -p <private-lan-ipv4>:47989:47989/tcp \
  -p <private-lan-ipv4>:48010:48010/tcp \
  -p <private-lan-ipv4>:47998-48000:47998-48000/udp \
  -p 127.0.0.1:47990:47990/tcp \
  -p 127.0.0.1:18096:8080/tcp \
  -v lvi-native-check-data:/data \
  -e SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy -e GAMEPAD=switch \
  ghcr.io/nohara-makoto/libvirtualinput-aio-demo@sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173
```

Use only a private RFC1918 IPv4 on the normal LAN interface; do not bind
0.0.0.0/::, VPN/WAN/tailnet addresses, or expose demo/demo to LAN.  Preflight
port conflicts and other services; do not change host firewall/router/Port
forward/privilege.  UPnP remains off.  47990/18096 stay 127.0.0.1-only.
For Windows, register a new individual PIN via the Debian loopback admin
(`https://127.0.0.1:47990`, demo/demo), then add the Debian LAN IPv4 manually
in Moonlight (private relay note); MWS pair is separate from the Windows
client PIN.  The public doc does not contain a personal LAN IP.

## Readiness / endpoint check / handoff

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
     volume for this verification; the private key was not printed and should
     not be copied into a public doc.
   - `curl -sS --cacert <MWS server cert> -u demo:demo
     https://127.0.0.1:47990/api/pin` -> 200 `{"pairings":[]}`.
     `/api/apps` -> 200 JSON; `/` -> 200 SPA HTML; `/api/hosts` -> 404 in
     this build (route/auth note, not a verified admin API; the MWS API is
     separate).  Do not combine `-k` with `--cacert` in certificate commands.
   - MWS API inside the container on `8080`: `/api/login` (demo/demo) 200,
     `/api/hosts` 200 NDJSON, `/api/apps?host_id=...` 200.  The published
     `18096` `/api/hosts` with the session cookie returned 401 in the test
     run; that 401 means the published 18096 web UI/API was not actually
     verified through that path.  Use the container's `8080` or the web UI
     flow; do not treat 18096 as verified.
   - RTSP: TCP 48010 is listening in the container and on the host before and
     after the attempt.  Idle `OPTIONS /` and `DESCRIBE /` returned empty
     responses/connection reset; this is the expected Sunshine 30662b32
     `src/rtsp.cpp` `handle_accept` L514-539 behavior (idle TCP closed without
     a pending launch), not a fault.  Actual stream/session requires a native
     pair/launch.  Container UDP 47998-48000 was not bound before or after;
     host UDP 47998-48000 are rootlessport forwards, not application
     media/control sockets.  UDP app session/stream/input/FF remain
     unconfirmed; this is not a native stream PASS.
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
   with the volume).  The Sunshine admin/API uses HTTP Basic auth `demo:demo`
   at `https://127.0.0.1:47990`; the Moonlight client pairing uses a new
   individual PIN (not the admin auth and not MWS auto-pair).  A separate-PC
   LAN test is a separate scope; do not publish/unannounced WAN exposure.
   During the owner's trial, do not stop/change config/restart/insert another
   auto-pair/stream; the FF settings/restart wait for the trial to end.
   After the owner's explicit approval (20:10 JST), this disposable container
   was stopped normally and restarted with the same digest/ports/volume and
   `-e SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy -e GAMEPAD=switch`; the new
   container was the Linux evdev_legacy FF comparison handoff.  The
   initial-trial stop/restart prohibition applied only until that approval.
   At 21:01 JST the owner ended the Linux trial and approved recreating the
   container as a LAN-only native profile for a Windows client; the old
   container was stopped (AutoRemove; volume kept) and a new container was
   started with the same digest/volume/env, native TCP/UDP bound to the
   host's private LAN IPv4, while 47990/18096 remained 127.0.0.1-only.  See
   the Windows/LAN-only handoff subsection below.  The current container is
   that Windows/LAN handoff, not the 20:10 Linux FF comparison instance.

## Owner native vibration trial / FF preparation

This environment has no Moonlight CLI/Flatpak, but existing AppImages are present
in `/opt`: `Moonlight-6.0.1`, `6.1.0`, and `6.2.0` (`x86_64`).  The 6.2.0
file was checked as an ELF64 static-pie AppImage (type-2 runtime), SHA256
`787b0dcbd42ae90620e76fb8d77d7c441ba6473a91c2d7fc3a0fc2466f992437`, and
extracted to `AppRun` / `usr/bin/moonlight` with Qt6 libraries; this was a
file/version/extract check only, not a GUI start and not a system-wide
install.  The owner's physical client/pad trial remains on the owner's side.

For the physical trial, use a separate Moonlight client with its own individual
PIN (same host loopback, manual `127.0.0.1`; the Sunshine admin/API uses
HTTP Basic auth `demo/demo` at `https://127.0.0.1:47990`, and the client
pairing uses a new PIN, not the admin auth and not MWS auto-pair).  A
separate-PC LAN connection is a separate scope; do not publish without
permission.
### FF settings / read-only evidence and short commands

Baseline before the approved restart (read-only; no changes made):
`/data/sunshine/sunshine.conf` had `gamepad = switch` and no
`switch_rumble_mode` key (unset/default); the Sunshine process environment
had `GAMEPAD=switch` and no `SUNSHINE_SWITCH_RUMBLE_MODE`.  The installed
binary reports `0.0.0` / "Third Party Publisher" (commit blank); the actual
`/usr/bin/sunshine` and the running Sunshine process's `/proc/<pid>/exe` are
SHA `874d83df147971da13853e580899297028aefa6cf064d68a65f76ceba949e9a5` /
48,773,800 bytes (UID 1000 vinput).  The build-info/provenance files record
`sunshine_source=30662b32...` / tree `8c2157f...`,
`sunshine_production_patch=06cd6db7...` (P13b),
`libvirtualhid_source=bef56cea...` /
`libvirtualhid_p13a_patch=2dc1f083...`,
`sunshine_input_sha/size` = `81c32f38...`/73,738,952 (the self-patched
production build per NOTICE/FILE-LICENSES/REPRO-MANIFEST),
`sunshine_binary_sha/size` = `874d83df...`/48,773,800 (the actual running
binary), `build_id=clean-20261231`, `source_date_epoch=1798675200`,
`build_kind=assembly-of-pinned-build`,
`sunshine_source_build=not-run-in-this-unit`, and the
`known_limitation`: COMMIT/BUILD_VERSION are assembly provenance text; the
pinned production binary 81c32f38 was not rebuilt with official CMake
COMMIT/BUILD_VERSION in this unit; the old strip result 874d83df is
preserved.  Read-only `grep -a` on the actual binary found
`switch_rumble_mode`, `evdev_legacy`, `frequency_bands`,
`rumble_amplitude`, and `decode_switch_rumble`; the P13a/P13b function/patch
signature strings (e.g. P13a/P13b, dispatch_rumble, switch_left_only/
right_only/both, hid-nintendo) were not found by that grep.  Signatures/
strings alone are not complete functional measurement.  The 0.0.0/not-run
label means the assembly unit did not run the source build, not that the
patch is absent; the provenance is mixed/inherited (self-patched production
81c32f38... vs the old strip result 874d83df...), and the functional
evdev_legacy measurement was pending.  No separate build is asserted for the
current v3.  The existing v3 image is used as-is; no rebuild/registry
update; the only rebuild is the small ff_producer fixture.  The upstream
PR description is not re-posted; it should distinguish patch provenance
from functional unmeasured.  The #6454 body's "includes separate compatibility patches" is
supported for the production/two-container build 81c32f38... (self-patched
P13b per NOTICE/FILE-LICENSES/REPRO-MANIFEST); the AIO runtime 874d83df...
has the P13-related strings, but full functional inclusion is not measured.
If truly missing, prepare the diff reason/next build proposal only; no
public changes now.  The canonical `aio-sunshine-conf-merge.sh` manages
`switch_rumble_mode` and only emits it when `SUNSHINE_SWITCH_RUMBLE_MODE` is
non-empty (lines 15/45).  At baseline the mode was not `evdev_legacy`, so
the container was not changed until the owner's explicit approval.

After the owner-approved restart (approved 20:10 JST; executed immediately
after), the disposable container was stopped normally (AutoRemove removed
it; the volume was kept) and a new container with the same
name/digest/ports/volume was started with the same image digest
`sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`
(ID `392c440...`), the same 127.0.0.1 ports (47984/47989/48010/47990 TCP,
47998-48000 UDP, optional 18096->8080), the same volume
`lvi-native-check-data` mounted at `/data`, and
`-e SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy -e GAMEPAD=switch`.  The
entrypoint detected the existing certificate/pair/MWS state and skipped
fresh setup/pair.  Readback: `/tmp/aio-ready` shows
`fresh_setup=0` (existing state preserved) and CPU/libx264; the runtime
`/tmp/aio-runtime/state/ready` is READY; `/data/sunshine/sunshine.conf`
has `gamepad = switch` and `switch_rumble_mode = evdev_legacy`; the MWS
pair checker reports `MWS_STATE_OK users=1 hosts=1 paired=1
internal_paired=yes` with the same pair/init/MWS file hashes as the baseline
(pair.ok `25e0d4c3...`, aio-init-complete `bc1c3a77...`,
data.json `e2182108...`); 47989 `/serverinfo` returns 200 XML (531 bytes)
and 47990 `/api/pin` returns 200 (15 bytes) with demo/demo.  The final
fixture was copied to `/tmp/ff_producer` (SHA
`32e07fe56c2e8602a0a8b2247cd043a693387730387c2ea089cd0a7b8d16e37a`,
size 16992, BuildID `18db3a85...`) and runs as UID 1000 (no-arg usage and
invalid-node/pre-open failure; no real pad node, so no FF was sent).
A cosmetic merge artifact is present: the merge preserved its own two
managed-by header comments, so the restarted config has a duplicated header
block; the functional keys are correct.  The new container was left running
and handed to the owner as the 20:10 Linux FF comparison handoff.  Real FF
was not sent or measured; the owner would operate the physical FF test and
select the real virtual pad node during the native stream.  First trial:
expect the existing pairing to be saved; if it fails, use a new PIN.  The
21:01 approval later replaced this Linux comparison container with the
LAN-only Windows handoff above; these FF/first-trial notes are historical
for the Linux comparison.

The owner's 20:09 JST native report confirms the real client connection,
operation, and physical rumble arrival; the browser route did not react on
Linux; the rumble strength varied.  At 20:58-21:00 JST the owner reported two
physical vibration events; left/right and strength were not distinguishable,
and the Linux host alone was ambiguous while Windows was reported to clarify.
This distinguishes observed Linux native FF arrival from unmeasured
left/right separation and exact amplitude; no cause is asserted.  Machine-side
FF measurement is still pending; the owner report and machine evidence are
separate.  The 20:10 Linux evdev_legacy container was the FF comparison
handoff; at 21:01 JST it was replaced by the LAN-only Windows handoff below.
No Windows connection/stream/FF was measured by the agent.

### Windows/LAN-only handoff (owner approval 21:01 JST)

Purpose: Linux trial ended; hand the same Debian host/volume to a Windows
client over the private LAN.  The 21:01 approval was explicit and limited to
same-LAN Windows native connection.

- Preflight/network: the host's normal LAN interface has a private RFC1918
  IPv4 and the default route via the LAN gateway; tailscale/docker/lxc/virbr
  addresses were not used.  No LAN-IP listeners on the trial ports before
  start; 18095/other containers/services preserved.  No host firewall/router/
  Port forward/privileged changes (nft/iptables were not available/modified).
  UPnP off.
- Execution: stopped only `lvi-native-check` (AutoRemove; volume
  `lvi-native-check-data` kept), started a new container with the same exact
  digest `sha256:bd7c67d9...`, volume, env
  `SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy`/`GAMEPAD=switch`, native TCP
  47984/47989/48010 and UDP 47998-48000 bound to the host's private LAN
  IPv4, while 47990/18096 remained `127.0.0.1`-only.  New container ID
  `6d3b32fa14da`.
- Readback: `/tmp/aio-ready` `fresh_setup=0`, CPU/libx264, runtime ready/no
  failure; config `gamepad = switch`, `port = 47989`,
  `switch_rumble_mode = evdev_legacy`; MWS checker
  `MWS_STATE_OK users=1 hosts=1 paired=1 internal_paired=yes` with unchanged
  pair/init/MWS hashes (`25e0d4c3...`, `bc1c3a77...`, `e2182108...`).
  Fixture `/tmp/ff_producer` re-copied (hold3 SHA
  `32e07fe5...`/16992) and UID1000 no-args/invalid-node usage checks passed
  (no real node/FF).
- Ports/listeners: native 47984/47989/48010 TCP and 47998-48000 UDP on the
  private LAN IPv4; 47990/18096 on 127.0.0.1.  Host rootlessport listeners
  match; container Sunshine listens 0.0.0.0:47984/47989/47990/48010 and
  web-server 0.0.0.0:8080.  LAN 47989 `/serverinfo` returned 200 (532 bytes;
  hostname `6d3b32fa14da`, ExternalPort 47989, HttpsPort 47984).  Loopback
  47990 `/api/pin` returned 200 (15 bytes, `{"pairings":[]}`); 18096
  `/api/login` POST returned 200 + `mlSession` cookie, and `/api/hosts`
  returned 200 NDJSON (218 bytes) with that cookie (manual Cookie header;
  curl's cookie jar did not auto-send it in this check).  LAN 47990/18096
  connection refused (non-publish).  UDP: host rootlessport LAN forwards
  47998-48000 exist; container app had no UDP listeners before a session
  (pre-session forward vs app distinction).
- Before the Windows client: `vinputctl list` is revision 4 / 0 devices.  The
  FF event node must be re-checked after the new client connection with
  `vinputctl ... list --json`; only the owner should send pulse.  No auto
  native pairing/stream/FF; no host physical-pad FF.  MWS pair is not the
  Windows client PIN; the Windows client needs a new individual PIN via the
  loopback admin.  The new container is left running/handed to the owner.
- The owner's 21:28-21:29 report accepted Windows native Moonlight
  connection/operation; vibration strength still felt random, while the
  Windows browser felt correct.  This is owner observation, not a quantitative
  PASS; the Linux-driver-alone cause was not determined.  At 21:30 the owner
  said further rumble pursuit is unnecessary (environment-dependent, no known
  correct answer); an earlier additional-investigation note was withdrawn/
  overridden.  No additional rumble/source/tests/fixes; existing tests/results/
  prior upstream PRs retained.  The current Windows lvi-native-check container
  and its volume/digest/config/ports are preserved; no restart/cleanup/public
  changes.  The 21:37-21:38 Google Cloud Shell manual smoke is documented in
  the top-level/AIO READMEs and is a separate manual technical check, not a
  support/performance/FF claim.  18095/other data/GPU/LFM3/old archives/public
  packages unchanged; no rebuild/re-pull/public image/upstream repost.  Docs
  updated generically (no personal IP/secret/raw log).

Existing FF tester/producer (current public v3; no rebuild/FF sent):

- `tests/upstream/p13c/ff_producer.c` / `run.sh`: E2E producer; usage
  `ff_producer <node> <scenario> [args...]`.  The `pulse S W [hold_ms]`
  scenario (source L165-170) has an optional hold_ms; the hold/argument
  validation now runs before device open/upload/play.  Invalid hold/args
  (non-integer, outside 500-3000, too many/missing S/W) exit with the
  usage/error before the open; valid/default pass validation then open.
  It plays S/W, stops, observes zero, and erases.  The default `pulse S W` is
  500 ms play -> STOP -> ERASE; `pulse S W <hold_ms>` (bounded 500-3000 ms)
  uses the same fd, explicit STOP, a 900 ms zero observation, ERASE, and a
  300 ms tail.  `explicit_stop` is left-only play/STOP/zero/ERASE;
  `seq_rl` is right -> left -> stop; `seq` is left -> right -> both ->
  stop -> both -> stop; `single S W LEN_MS [sleep_ms]` is one effect without
  an explicit stop.  The existing run.sh `pulse 40000 0` calls keep the
  default 500 ms behavior.  Run it with `LD_PRELOAD=<libvinput-preload.so>
  VINPUT_MODE=virtual VINPUT_ROLE=consumer VINPUT_REAL_INPUT=deny` against
  the broker socket (same UID), select the virtual FF node with
  `vinputctl list --json` after the real gamepad is connected, and do not
  confuse the generated virtual pad with the physical pad.  The p13c
  README/run.sh reports L1/L2 PASS, L3 BLOCKED, L4/L5 out of scope.  There
  is no single existing ff_producer scenario that is exactly
  left-only-stop-right-only-stop; `pulse`/`explicit_stop` cover the
  left-only stop and `seq_rl`/`seq` cover right/left sequences.  A single
  invocation for that exact order would need a new scenario (not added).
  The modified ff_producer compiles as a glibc dynamic x86-64 ELF.  The
  owner prebuilt `/tmp/opencode/ff_producer_hold2` (BuildID
  18db3a85ef536b30bbd6b2497d47b4e250ebad3f, SHA
  32e07fe56c2e8602a0a8b2247cd043a693387730387c2ea089cd0a7b8d16e37a,
  size 16992) was used for the invalid-arg/usage/compile/parser checks
  without a real device: hold 400/abc and too-many/missing S/W exited with
  the usage/error before the open (no open perror), while valid/default
  passed validation then failed at the open with no real device.  A final
  rebuild from source f9f0454
  (`/tmp/opencode/ff_producer_hold3`) is byte-identical (same BuildID/SHA/
  size), so the same fixture/hash applies.  The existing p13c parser
  selftests pass.  General-user build: from source,
  `gcc -O2 -Wall -Wextra -o ff_producer
  tests/upstream/p13c/ff_producer.c` (glibc dynamic); the owner procedure
  uses the prebuilt/copy of hold2/hold3 (byte-identical), while general
  users should build from source.
- Actual container tool/path/compatibility (read-only): vinputd/vinputctl are
  present at `/opt/libvirtualinput/public-core-0.1.0/bin/` (and
  `/opt/libvirtualinput/current/bin/vinputctl` via
  `/usr/local/bin/aio-consumer-run`), runtime UID 1000 (vinput), broker
  socket `/tmp/aio-runtime/control.sock` (mode 0600, owner vinput), and the
  64-bit preload
  `/opt/libvirtualinput/public-core-0.1.0/lib/libvinput-preload.so` (and
  i386).  ff_producer/pad_rumble are not in the container.  After the
  owner's trial ended, with approval, the final fixture was copied in
  (`podman cp /tmp/opencode/ff_producer_hold3 lvi-native-check:/tmp/ff_producer`)
  and verified executable as UID 1000 (no-arg usage; invalid-node/pre-open
  failure), with no real pad node and no FF sent.  For a future run, copy a
  built binary in (e.g. the source build above) and run as UID 1000 through
  the container's consumer path, e.g.
  `podman exec -u 1000 lvi-native-check /usr/local/bin/aio-consumer-run /tmp/ff_producer <node> pulse 40000 0`
  or the direct env equivalent:
  `podman exec -u 1000 -e LD_PRELOAD=/opt/libvirtualinput/public-core-0.1.0/lib/libvinput-preload.so -e VINPUT_MODE=virtual -e VINPUT_ROLE=consumer -e VINPUT_REAL_INPUT=deny -e VINPUT_SOCKET=/tmp/aio-runtime/control.sock lvi-native-check /tmp/ff_producer <node> pulse 40000 0`
  Select the real virtual pad FF node with
  `podman exec -u 1000 lvi-native-check /opt/libvirtualinput/public-core-0.1.0/bin/vinputctl --socket /tmp/aio-runtime/control.sock list --json`
  (at handoff the list is empty until the real pad is connected; the owner
  selects the real node during the stream), then use left/right `pulse` once
  each with a gap; `pulse 40000 0 2000` / `pulse 0 40000 2000` for a 2 s
  hold if needed.  General users should build their own `ff_producer` from source
  as above and copy that binary; the current owner procedure uses the
  prebuilt/copy of hold2/hold3 (byte-identical).  Do not write the host-only
  relative `build/pad_rumble` path as the container command.  Do not send
  FF to the real node without the owner's explicit operation; this run sent
  none.
- `tests/tools/pad_rumble.c` / built `build/pad_rumble`: SDL gamecontroller
  rumble by index, usage `pad_rumble <index> <strong> <weak> [ms]`, prints
  `RUMBLE_RC`.  It closes/quits immediately after SDL_GameControllerRumble
  and does not wait 2 s; four separate launches do not guarantee a 2 s
  physical vibration/stop.  It is not the broker-FF-node tool; for this use
  the ff_producer pulse with the real broker FF node is preferred.  The
  p13c machine-side expectations (`40000/0 -> 40809/0`,
  `0/40000 -> 0/40809`, stop `0/0`, dedup) are separate from what the owner
  feels; record both.

  No FF was sent by this run; the fixture was only used for usage/invalid-node
  checks.  With the owner's explicit approval, the disposable trial container
  was stopped/restarted with evdev_legacy; the baseline was preserved, the
  new container was the 20:10 Linux FF comparison handoff, and real FF
  remained unmeasured.  The 21:01 restart replaced it with the LAN-only
  Windows handoff above; no Windows FF was measured.  No image
  rebuild/re-pull/registry update was done; only the small ff_producer
  compile/copy and post-restart endpoint readback.  Preserve the existing Web
  18095/other environment.

### Post-trial FF switching runbook (Linux evdev_legacy comparison; superseded by the 21:01 Windows/LAN handoff for the current container)

After the owner's native stream trial ends, and only with the owner's
explicit permission:
1. Stop only the current container (`podman stop lvi-native-check`; with
   `--rm`/AutoRemove it is removed; if it remains, remove only this
   container with `podman rm lvi-native-check`, keeping the dedicated
   volume `lvi-native-check-data`).  Do not touch other
   containers/18095/other environment.
2. Run the same exact v3 digest
   `sha256:bd7c67d9a0b2b7dfbd45163082c27da771667ddef49a137adeb3345a778cb173`,
   the same loopback ports (47984/47989/48010/47990 TCP, 47998-48000 UDP,
   optional 18096->8080), and the same dedicated volume
   `lvi-native-check-data:/data`, adding
   `-e SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy -e GAMEPAD=switch`; wait for
   `/tmp/aio-ready` (LVI_READY) and `/tmp/aio-runtime/state/ready`, then
   read back the real config (`gamepad=switch`,
   `switch_rumble_mode=evdev_legacy`) and the pair/MWS state.  The entrypoint
   preserves existing cert/pair/MWS state and skips fresh setup/pair.
3. Copy the fixture into the container (post-trial only), reconnect the
   owner, and run the real physical FF test with the owner selecting the
   real virtual pad node during the native stream.

Approved by the owner at 20:10 JST; executed in this run:
the old container was stopped (AutoRemove; volume kept), the new container
started with the same digest/ports/volume and the two env vars, LVI_READY
showed `fresh_setup=0`, the config had `switch_rumble_mode=evdev_legacy`,
the pair checker was OK, 47989/47990 returned 200, and the fixture was
copied and UID1000-run checked.  No real FF was sent/measured.  The new
container was the 20:10 Linux evdev_legacy FF comparison handoff.

The 21:01 approval ended the Linux trial and replaced this Linux
evdev_legacy FF comparison handoff with the LAN-only Windows handoff above;
this runbook remains the Linux comparison procedure, not the current
container's purpose.  The 21:01 restart used the same stop/keep-volume/same
digest pattern with native LAN IPv4 binds and loopback admin/Web, documented
in the Windows/LAN-only handoff subsection.

Do not reuse this restart without the owner's explicit approval; for a
future rerun, repeat the same steps.  The FF trial is operated by the owner
during the native stream with the real node selection.  First trial: expect
the existing pairing to be saved; if it fails, use a new PIN.  The owner's
operation is later.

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
  container and on the host.  Idle RTSP `OPTIONS /`/`DESCRIBE /` empty/reset
  is the expected Sunshine 30662b32 `rtsp.cpp` `handle_accept` L514-539
  idle-close behavior, not a fault; actual app session/stream requires a
  native pair/launch.  Container UDP 47998-48000 was not bound before/after;
  host UDP are rootlessport forwards.  UDP app session/stream/input/FF remain
  unconfirmed.  The original trial container was stopped and, with owner
  approval, restarted with the same digest/ports/volume and `evdev_legacy`;
  the new container is `fresh_setup=0` and running/handed to the owner.  The
  new run's 47989/47990 readback was 200; the pair/MWS checker was OK with
  unchanged pair/init/MWS hashes.  Real FF was not sent/measured.
  At 21:01 JST the owner ended the Linux trial and approved a LAN-only
  Windows handoff: the old container was stopped (AutoRemove; volume kept)
  and a new container started with the same digest/volume/env, native
  47984/47989/48010 TCP + 47998-48000 UDP on the host's private LAN IPv4,
  47990/18096 on 127.0.0.1; LVI_READY fresh_setup=0, config evdev_legacy,
  MWS checker OK with unchanged hashes, fixture re-copied/UID1000 usage,
  LAN 47989 200, loopback admin/API 200, LAN 47990/18096 non-publish, UDP
  pre-session forwards vs no app UDP listeners, vinput list revision 4/0
  before the Windows client.  Real Windows FF was not measured.
- Native stream/keyboard/mouse/pad/FF: the owner's 20:09 JST native
  client/pad trial report confirms real connection/operation and physical
  rumble arrival; the browser route did not react on Linux and the rumble
  strength varied.  Left/right separation, intensity, received values, and
  behavior after the config change were not verified; no cause is asserted.
  Machine-side native stream/UDP/app session/input/FF measurement is still
  UNC/pending; port/listener/MWS checks are not native PASS.  The original
  trial container was stopped/restarted with owner approval; the 20:10
  evdev_legacy container was the Linux FF comparison handoff.  At 20:58-21:00
  JST the owner reported two physical vibration events; left/right and
  strength were not distinguishable, and the Linux host alone was ambiguous
  while Windows was reported to clarify.  This distinguishes observed Linux
  native FF arrival from unmeasured left/right separation/exact amplitude.
  The current container is the 21:01 LAN-only Windows handoff; no Windows
  connection/stream/FF was measured by the agent.
- FF config/producer evidence: baseline (read-only, before the approved
  restart) had `gamepad=switch` and no `switch_rumble_mode`, with
  `GAMEPAD=switch` and no `SUNSHINE_SWITCH_RUMBLE_MODE`; after the approved
  restart the current config has `gamepad = switch` and
  `switch_rumble_mode = evdev_legacy`, and `/tmp/aio-ready` is
  `fresh_setup=0`.  The actual `/usr/bin/sunshine` and the running Sunshine
  process's `/proc/<pid>/exe` are SHA `874d83df...`/48,773,800 (UID 1000);
  build-info records `sunshine_production_patch=06cd6db7...` (P13b),
  `sunshine_input` 81c32f38.../73,738,952 (self-patched production per
  NOTICE/FILE-LICENSES/REPRO-MANIFEST), `sunshine_binary`
  874d83df.../48,773,800 (old strip result preserved per known_limitation),
  `sunshine_source_build=not-run-in-this-unit`; the actual binary contains
  `switch_rumble_mode`/`evdev_legacy`/`frequency_bands`/
  `rumble_amplitude`/`decode_switch_rumble` strings, while P13a/P13b
  function/patch signature strings were not found by the grep; signatures/
  strings alone are not full functional measurement.  The 0.0.0/not-run
  label means the assembly unit did not run the source build, not patch
  absence; no separate build is asserted for the current v3; provenance is
  mixed/inherited (self-patched production 81c32f38... vs old strip result
  874d83df...), and functional evdev_legacy measurement is pending (owner
  report separate).  The #6454 body's patch-includes statement is supported
  for the production/two-container build 81c32f38...; the AIO runtime
  874d83df... has the P13-related strings but full functional inclusion is
  not measured.  If truly missing, prepare the diff reason/next build
  proposal only; no public changes now.  The ff_producer optional hold_ms
  validation was moved before device open/upload/play; the modified source
  compiles as a glibc dynamic x86-64 ELF, the owner prebuilt
  `/tmp/opencode/ff_producer_hold2` and the final source-f9f0454 rebuild
  `/tmp/opencode/ff_producer_hold3` (byte-identical; BuildID
  18db3a85ef536b30bbd6b2497d47b4e250ebad3f) passed the
  invalid-arg/usage/compile/parser checks without a real device (invalid
  hold/args exited before the open; valid/default passed validation then
  failed at the open with no real device), and the existing p13c parser
  selftests pass.  The existing v3 image is used as-is; no image
  rebuild/registry update; the only rebuild/copy is the small ff_producer
  fixture.  The upstream PR description is not re-posted; it should
  distinguish patch provenance from functional unmeasured.  The post-trial
  runbook was executed for the 20:10 Linux comparison with the owner's
  explicit approval (old container stopped with volume kept; new container
  started with the same digest/ports/volume and the two env vars; LVI_READY
  fresh_setup=0; config evdev_legacy; pair checker OK; 47989/47990 200;
  fixture copied/UID1000 run checked).  Real FF was not sent/measured; that
  Linux comparison container was replaced by the 21:01 LAN/Windows handoff
  above.  The container has
  vinputd/vinputctl at
  `/opt/libvirtualinput/public-core-0.1.0/bin`, UID 1000,
  `/tmp/aio-runtime/control.sock`, and the 64-bit preload, but no
  ff_producer/pad_rumble; the post-trial podman cp/consumer-run procedure is
  documented.  No FF was sent and no image rebuild/re-pull/registry update
  was done; only the small fixture compile/copy and post-restart endpoint
  readback.  FF settings/restart used the owner-approved future separate run
  with `-e SUNSHINE_SWITCH_RUMBLE_MODE=evdev_legacy -e GAMEPAD=switch` (do
  not claim UI mode selection; manual edits may be overwritten).  The
  post-trial runbook was executed for the 20:10 Linux comparison; the 21:01
  restart is a separate LAN/Windows handoff with native LAN IPv4 binds,
  loopback 47990/18096, same digest/volume/env, config evdev_legacy, MWS
  hashes unchanged, fixture re-copy/UID1000 usage, and endpoint/listener/UDP
  readback.  The current container is that LAN-only Windows handoff; no
  Windows FF was sent/measured.  Machine-side native stream/FF measurement
  may be a separate proposal; the owner's physical report is separate.
- No new image build; no changes to the owner 18095 AIO/data/other
  containers/volumes/ports/GPU/LFM3; the disposable `lvi-native-check` /
  `lvi-native-check-data` are new and owned by this test.  No deletions of
  owner resources; no public image/tag changes.  With the owner's explicit
  approval, only the disposable `lvi-native-check` was stopped/restarted
  (same digest/ports/volume, evdev_legacy); the baseline pair/init/MWS file
  hashes were unchanged, the config gained `switch_rumble_mode=evdev_legacy`
  (plus a duplicated cosmetic managed-by header from the merge), and the
  fixture was copied/UID1000-run checked.  At 21:01 JST the owner approved
  a LAN-only Windows handoff: only the disposable `lvi-native-check` was
  stopped/restarted again (same digest/volume/env; native 47984/47989/48010
  TCP + 47998-48000 UDP on the host's private LAN IPv4, 47990/18096 on
  127.0.0.1); the baseline pair/init/MWS hashes stayed unchanged, the config
  kept `switch_rumble_mode=evdev_legacy`, the fixture was re-copied/
  UID1000-run checked, and LAN/loopback/UDP readback was recorded (LAN 47989
  200, loopback admin/API 200, LAN admin/Web non-publish, UDP pre-session
  forwards vs no app UDP listeners, vinput list revision 4/0 before the
  Windows client).  No real Windows FF was sent/measured; no image
  rebuild/re-pull/registry update; only fixture copy and readback were done.
