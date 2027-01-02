#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Test-only AIO C postcondition checker (runs inside the container).

Uses the actual MWS paired-host pair_info (client/server certificates) and the
Sunshine named_devices registry; compares certificate DER SHA-256 (not SPKI and
not PEM strings), verifies the real Sunshine TLS endpoint with the MWS server
certificate as CA and hostname/IP verification, checks Sunshine/MWS protected
API (NDJSON /api/hosts and /api/apps) auth success plus unauthenticated
rejection; the API /api/hosts schema is a list of host_id/paired hosts
(address/port optional), while the durable pair_info/address/http_port is
canonical and the derived API paired is recorded but not required.  It also
checks the actual stack child PID/startup env plus the ephemeral
mode/encoder/final/fallback and the stack log's pixman/libx264 evidence.  It
never prints PEM/private-key material or fingerprint values, only booleans/counts/reasons.

Exit 0 only if all required checks pass; 6 on any failure.
"""
from __future__ import annotations

import base64
import hashlib
import http.cookiejar as http_cookiejar
import json
import os
import re
import socket
import ssl
import sys
import tempfile
import urllib.error
import urllib.request

DATA = "/data/mws/data.json"
SUN_STATE = "/data/sunshine/sunshine-state.json"
STACK_READY = "/tmp/aio-runtime/state/ready"
EPHEMERAL_READY = "/tmp/aio-ready"
ENTRYPOINT_LOG = "/tmp/aio-entrypoint.log"
STACK_LOG_CANDIDATES = ("/data/sunshine/rootful.log", "/tmp/state/rootful.log")
SUN_HOST, SUN_PORT, SUN_SNI = "127.0.0.1", 47990, "localhost"
MWS_HOST, MWS_PORT = "127.0.0.1", 8080
USER, PASSWORD = "demo", "demo"
INTERNAL_PORT = 47989
INTERNAL_ADDRESSES = {"127.0.0.1", "localhost", "::1"}


def fail(reason: str) -> int:
    print(f"C_POSTCONDITIONS_FAIL reason={reason}")
    return 6


def parse_json_body(body: bytes):
    """MWS /api/hosts and /api/apps are newline-delimited JSON; accept a single
    object or the first non-empty JSON line."""
    text = body.decode("utf-8", "replace")
    try:
        return json.loads(text)
    except Exception:
        pass
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            return json.loads(line)
        except Exception:
            continue
    return None


def cert_der(value: str) -> bytes | None:
    if not isinstance(value, str) or not value.strip():
        return None
    text = value.strip()
    if not text.startswith("-----BEGIN"):
        return None
    try:
        return ssl.PEM_cert_to_DER_cert(text)
    except ValueError:
        return None


def der_sha256(der: bytes | None) -> str | None:
    if not der:
        return None
    return hashlib.sha256(der).hexdigest()


def cert_from_entry(entry: str) -> str | None:
    if entry.startswith("-----BEGIN"):
        return entry
    try:
        return open(entry, encoding="utf-8").read()
    except OSError:
        return None


def load_json(path: str):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def read_kv(path: str) -> dict[str, str]:
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return {}
    out: dict[str, str] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        out[key.strip()] = value.strip()
    return out


def parse_environ(raw: bytes) -> dict[str, str]:
    out: dict[str, str] = {}
    for item in raw.split(b"\0"):
        if b"=" in item:
            key, value = item.split(b"=", 1)
            out[key.decode(errors="replace")] = value.decode(errors="replace")
    return out


def proc_env(pid: int) -> dict[str, str]:
    try:
        raw = open(f"/proc/{pid}/environ", "rb").read()
    except OSError:
        return {}
    return parse_environ(raw)


def log_kv(line: str) -> dict[str, str]:
    return {key: value for key, value in
            re.findall(r"(?<!\w)([A-Za-z_][A-Za-z0-9_]*)=(\S+)", line)}


def stack_ready_log_line(log_text: str) -> str | None:
    """Return the last entrypoint 'stack READY' line with the actual fields.

    The entrypoint also logs a short 'stack READY marker after Ns' line; that
    line has no mode/encoder/final/fallback and must not be selected as the
    READY evidence (0300Z false negative).
    """
    wanted = ("mode=", "encoder=", "final=", "fallback=")
    candidates = [line for line in log_text.splitlines()
                  if "stack READY" in line and all(k in line for k in wanted)]
    return candidates[-1] if candidates else None


def mws_opener():
    """Build the MWS opener with a cookie jar.

    The module-level ``http`` request helper shadows the ``http`` package, so
    use the explicit ``http_cookiejar`` alias; ``http.cookiejar`` would raise
    AttributeError here.
    """
    return urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(http_cookiejar.CookieJar()))


def select_internal_host(hosts: dict, port: int = INTERNAL_PORT) -> dict | None:
    """Pick the durable internal paired host by raw pair_info + address/port.

    The API-derived ``paired`` field is deliberately not consulted: it may be
    derived, while pair_info/address/http_port are the durable source.
    """
    if not isinstance(hosts, dict):
        return None
    for h in hosts.values():
        if not isinstance(h, dict) or not isinstance(h.get("pair_info"), dict):
            continue
        addr = str(h.get("address", ""))
        try:
            p = int(h.get("http_port", h.get("port", 0)) or 0)
        except (TypeError, ValueError):
            continue
        if addr in INTERNAL_ADDRESSES and p == port:
            return h
    return None


def select_api_host(api_hosts, internal: dict | None,
                    port: int = INTERNAL_PORT) -> dict | None:
    """Select the API host used for /api/apps.

    The real API /api/hosts returns a list of hosts with host_id/paired (and
    optionally address/port), while the durable data.json is authoritative for
    pair_info/address/http_port and may have no host_id.  Prefer an API host
    whose address/port matches the durable internal host; otherwise, if the
    durable host has an ID, match that ID; otherwise, if there is exactly one
    API host with an ID, use it.  The derived ``paired`` field is not required.
    """
    if isinstance(api_hosts, dict):
        items = list(api_hosts.values())
    elif isinstance(api_hosts, list):
        items = api_hosts
    else:
        return None
    valid = [h for h in items
             if isinstance(h, dict) and h.get("host_id") not in (None, "")]
    for h in valid:
        addr = str(h.get("address", ""))
        try:
            p = int(h.get("http_port", h.get("port", 0)) or 0)
        except (TypeError, ValueError):
            continue
        if addr in INTERNAL_ADDRESSES and p == port:
            return h
    did = internal.get("host_id") if isinstance(internal, dict) else None
    if did is not None and str(did) != "":
        for h in valid:
            if str(h.get("host_id")) == str(did):
                return h
    if len(valid) == 1:
        return valid[0]
    return None


def named_device_certs(state: dict | None) -> list[str]:
    devices: list[str] = []
    if isinstance(state, dict):
        root = state.get("root", {})
        if isinstance(root, dict):
            for d in root.get("named_devices", []) or []:
                if not isinstance(d, dict):
                    continue
                cert = d.get("cert")
                if not isinstance(cert, str):
                    continue
                pem = cert_from_entry(cert)
                if pem:
                    devices.append(pem)
    return devices


def registry_match_count(devices: list[str], client_der: bytes | None) -> int:
    if not client_der:
        return 0
    fp = der_sha256(client_der)
    return sum(1 for pem in devices if der_sha256(cert_der(pem)) == fp)


def tls_peer_der(ca_pem: str) -> bytes | None:
    with tempfile.NamedTemporaryFile("w", delete=False) as tf:
        tf.write(ca_pem)
        ca_path = tf.name
    try:
        ctx = ssl.create_default_context(cafile=ca_path)
        with socket.create_connection((SUN_HOST, SUN_PORT), timeout=10) as sock:
            with ctx.wrap_socket(sock, server_hostname=SUN_SNI) as ss:
                return ss.getpeercert(binary_form=True)
    except Exception:
        return None
    finally:
        try:
            os.unlink(ca_path)
        except OSError:
            pass


def http(url: str, *, context=None, auth: tuple[str, str] | None = None,
        data: bytes | None = None, timeout: float = 10.0):
    headers = {"Accept": "application/json"}
    if auth:
        headers["Authorization"] = "Basic " + base64.b64encode(
            f"{auth[0]}:{auth[1]}".encode()).decode()
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers,
                                method="POST" if data is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=context) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except Exception:
        return 0, b""


def main() -> int:
    data = load_json(DATA)
    if not isinstance(data, dict) or not data:
        return fail("DATA_EMPTY_OR_MALFORMED")
    users = data.get("users")
    hosts = data.get("hosts")
    if not isinstance(users, dict) or not users or not isinstance(hosts, dict) or not hosts:
        return fail("DATA_EMPTY_OR_MALFORMED")

    # Durable state: the raw pair is presence of pair_info, not the API-derived
    # "paired" field.  Select the internal host by address/port.
    internal = select_internal_host(hosts)
    if internal is None:
        return fail("NO_INTERNAL_PAIRED_HOST")
    pi = internal["pair_info"]
    client_pem = pi.get("client_certificate")
    server_pem = pi.get("server_certificate")
    if not isinstance(client_pem, str) or not isinstance(server_pem, str):
        return fail("PAIR_INFO_CERT_MISSING")
    client_der = cert_der(client_pem)
    server_der = cert_der(server_pem)
    if not client_der or not server_der:
        return fail("PAIR_CERT_DER_UNAVAILABLE")
    client_fp = der_sha256(client_der)
    server_fp = der_sha256(server_der)
    if not client_fp or not server_fp:
        return fail("PAIR_CERT_DER_UNAVAILABLE")

    state = load_json(SUN_STATE)
    devices = named_device_certs(state)
    registry_matches = registry_match_count(devices, client_der)
    if registry_matches != 1:
        return fail("SUNSHINE_CLIENT_REGISTRY_MATCH")

    peer_der = tls_peer_der(server_pem)
    peer_fp = der_sha256(peer_der)
    if not peer_fp or peer_fp != server_fp:
        return fail("SUNSHINE_TLS_SERVER_CERT_MATCH")

    # Use the server cert as CA for the Sunshine protected API (IP SAN 127.0.0.1).
    with tempfile.NamedTemporaryFile("w", delete=False) as tf:
        tf.write(server_pem)
        sun_ca = tf.name
    try:
        ctx = ssl.create_default_context(cafile=sun_ca)
        status_auth, _ = http(f"https://{SUN_HOST}:{SUN_PORT}/api/pin", context=ctx,
                             auth=(USER, PASSWORD))
        status_no, _ = http(f"https://{SUN_HOST}:{SUN_PORT}/api/pin", context=ctx)
    finally:
        try:
            os.unlink(sun_ca)
        except OSError:
            pass
    if status_auth != 200:
        return fail("SUNSHINE_AUTH_FAILED")
    if status_no not in (401, 403):
        return fail("SUNSHINE_UNAUTH_NOT_REJECTED")

    # MWS protected API: unauth rejected; login + NDJSON /api/hosts + /api/apps.
    mws_base = f"http://{MWS_HOST}:{MWS_PORT}"
    status_no_mws, _ = http(f"{mws_base}/api/hosts")
    if status_no_mws not in (401, 403):
        return fail("MWS_UNAUTH_NOT_REJECTED")
    opener = mws_opener()

    def mws_req(path: str, data: bytes | None = None):
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(mws_base + path, data=data, headers=headers,
                                    method="POST" if data is not None else "GET")
        try:
            with opener.open(req, timeout=10) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()
        except Exception:
            return 0, b""

    status_login, _ = mws_req("/api/login",
                             json.dumps({"name": USER, "password": PASSWORD}).encode())
    if status_login != 200:
        return fail("MWS_LOGIN_FAILED")
    status_hosts, body_hosts = mws_req("/api/hosts")
    if status_hosts != 200:
        return fail("MWS_PROTECTED_API_FAILED")
    payload = parse_json_body(body_hosts)
    if not isinstance(payload, dict):
        return fail("MWS_HOSTS_MALFORMED")
    # The API host may omit address/port (real schema: host_id/paired only),
    # so use select_api_host; the durable pair_info/address/port is canonical
    # and the derived API paired is not required.
    api_host = select_api_host(payload.get("hosts", []), internal)
    if api_host is None:
        return fail("MWS_INTERNAL_HOST_MISSING")
    host_id = api_host.get("host_id")
    if not host_id:
        return fail("MWS_HOST_ID_MISSING")
    api_paired = api_host.get("paired")
    status_apps, body_apps = mws_req(f"/api/apps?host_id={host_id}")
    if status_apps != 200:
        return fail("MWS_APPS_FAILED")
    apps_payload = parse_json_body(body_apps)
    apps = apps_payload.get("apps", []) if isinstance(apps_payload, dict) else []
    if not apps:
        return fail("MWS_APPS_EMPTY")

    # Actual stack child: ready marker pid= is the stack shell; its startup
    # inherited env must carry the exported LVI_* values.  Do not read PID 1's
    # initial environ (exports after exec are not reflected there).
    ready = read_kv(STACK_READY)
    try:
        stack_pid = int(ready.get("pid", "0") or 0)
    except ValueError:
        stack_pid = 0
    if stack_pid <= 0:
        return fail("STACK_READY_PID_MISSING")
    if not os.path.isdir(f"/proc/{stack_pid}"):
        return fail("STACK_PROCESS_NOT_RUNNING")
    stack_env = proc_env(stack_pid)
    if (stack_env.get("LVI_MODE"), stack_env.get("LVI_ENCODER"),
            stack_env.get("LVI_FINAL_MODE")) != ("cpu", "libx264", "cpu"):
        return fail("STACK_ENV_MISMATCH")

    ephemeral = read_kv(EPHEMERAL_READY)
    if ephemeral.get("mode") != "cpu" or ephemeral.get("encoder") != "libx264":
        return fail("EPHEMERAL_READY_MISMATCH")

    try:
        entrypoint_log = open(ENTRYPOINT_LOG, encoding="utf-8",
                             errors="replace").read()
    except OSError:
        entrypoint_log = ""
    ready_log_line = stack_ready_log_line(entrypoint_log)
    if ready_log_line is None:
        return fail("STACK_READY_LOG_MISSING")
    log_fields = log_kv(ready_log_line)
    if (log_fields.get("mode"), log_fields.get("encoder"),
            log_fields.get("final"), log_fields.get("fallback")) != (
            "cpu", "libx264", "cpu", "no"):
        return fail("STACK_READY_EPHEMERAL_MISMATCH")

    stack_log = ""
    for path in STACK_LOG_CANDIDATES:
        try:
            stack_log = open(path, encoding="utf-8", errors="replace").read()
            break
        except OSError:
            continue
    if "renderer=pixman" not in stack_log:
        return fail("CPU_RENDERER_LOG_MISSING")
    if "Found H.264 encoder: libx264 [software]" not in stack_log:
        return fail("SUNSHINE_ENCODER_LOG_MISSING")

    print(f"DATA_NONEMPTY=1 SUNSHINE_REGISTRY_MATCHES={registry_matches} "
          f"SERVER_TLS_MATCH=1 CLIENT_CERT_DER_MATCH=1 SERVER_CERT_DER_MATCH=1 "
          f"SUN_AUTH_OK=1 SUN_UNAUTH_REJECTED=1 MWS_AUTH_OK=1 "
          f"MWS_UNAUTH_REJECTED=1 MWS_API_HOST_ID_OK=1 "
          f"MWS_API_PAIRED_SEEN={1 if api_paired == 'Paired' else 0} "
          f"MWS_APPS_OK=1 STACK_ENV_OK=1 "
          f"READY_EPHEMERAL_OK=1 LVI_ENV_OK=1")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())