#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Test-only helper: resolve the paired MWS host/app IDs for the AIO runner.

Logs in with demo/demo against the published MWS HTTP port, reuses the existing
paired host (no re-pair/reset), and prints only IDs/counts/booleans.  This is an
adapter for the existing Playwright harnesses, not a new product path.
"""
from __future__ import annotations

import argparse
import http.cookiejar
import json
import sys
import urllib.error
import urllib.request


def select_host(hosts, host_address: str, host_port: int):
    """Select the API host for /api/apps.

    The real API /api/hosts is a list of host_id/paired entries and may omit
    address/port.  Prefer a host with location fields matching the internal
    address/port; if no host has location fields, use the single host with a
    host_id; otherwise return None (ambiguous/unmatchable).
    """
    if isinstance(hosts, dict):
        items = list(hosts.values())
    elif isinstance(hosts, list):
        items = hosts
    else:
        return None
    valid = [h for h in items
             if isinstance(h, dict) and h.get("host_id") not in (None, "")]
    located = []
    for h in valid:
        if not ("address" in h or "http_port" in h or "port" in h):
            continue
        addr = str(h.get("address", ""))
        try:
            p = int(h.get("http_port", h.get("port", 0)) or 0)
        except (TypeError, ValueError):
            p = -1
        located.append((h, addr, p))
    for h, addr, p in located:
        if addr == host_address and p == host_port:
            return h
    if located:
        return None
    if len(valid) == 1:
        return valid[0]
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default="http://127.0.0.1:8080")
    ap.add_argument("--user", default="demo")
    ap.add_argument("--password", default="demo")
    ap.add_argument("--host-address", default="127.0.0.1")
    ap.add_argument("--host-port", type=int, default=47989)
    args = ap.parse_args()

    base = args.mws.rstrip("/")
    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def req(path: str, data: bytes | None = None, timeout: float = 10.0):
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = "application/json"
        r = urllib.request.Request(base + path, data=data, headers=headers,
                                  method="POST" if data is not None else "GET")
        try:
            with opener.open(r, timeout=timeout) as resp:
                return resp.status, resp.read()
        except urllib.error.HTTPError as exc:
            return exc.code, exc.read()

    def parse(body: bytes):
        text = body.decode("utf-8", "replace")
        try:
            return json.loads(text)
        except Exception:
            for line in text.splitlines():
                line = line.strip()
                if line:
                    try:
                        return json.loads(line)
                    except Exception:
                        pass
        return None

    status, body = req("/api/login", json.dumps({"name": args.user, "password": args.password}).encode())
    if status != 200:
        print(f"IDS_FAIL login_http={status}")
        return 2
    status, body = req("/api/hosts")
    payload = parse(body) if status == 200 else None
    if not isinstance(payload, dict):
        print(f"IDS_FAIL hosts_http={status}")
        return 2
    hosts = payload.get("hosts", [])
    host = select_host(hosts, args.host_address, args.host_port)
    if host is None:
        print("IDS_FAIL no_selectable_host")
        return 3
    host_id = host.get("host_id")
    if host_id is None:
        print("IDS_FAIL no_host_id")
        return 3
    status, body = req(f"/api/apps?host_id={host_id}")
    apps = parse(body).get("apps", []) if status == 200 else None
    if not isinstance(apps, list) or not apps:
        print(f"IDS_FAIL apps_http={status} count={0 if apps is None else len(apps)}")
        return 4
    print(f"HOST_ID={host_id}")
    print(f"APP_ID={apps[0].get('app_id')}")
    print(f"PAIRED={host.get('paired')}")
    print(f"APP_COUNT={len(apps)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
