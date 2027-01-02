#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Validate the pinned MWS data.json durable state without printing secrets.

Usage: aio-mws-state-check.py --data FILE [--pair-marker FILE] [--require-pair]

Pinned schema (MrCreativ3001/moonlight-web-stream a3c4e21b, v3.1.0):
  V3/V2 users[].password = {salt: hex 32 chars (16 bytes),
                           hash: hex 64 chars (32 bytes),
                           iterations: u32, missing -> 150000}
  V3/V2 hosts[].pair_info = {client_private_key, client_certificate,
                            server_certificate} (PEM)
The pinned quickstart-pair default internal host is 127.0.0.1:47989, so at
least one paired host must reference that internal address/port; extra custom
users/external hosts are allowed and preserved.

Requires: a user credential and a fully paired internal host whose client key
matches its client certificate and whose server certificate parses.  Both public
keys must be available and equal; None==None is not accepted.  V1 is fail-closed
(no user credentials).  Secrets are never printed; output is reason/counts only.

Exit: 0 ok; 2 malformed/empty/marker-only/unknown/legacy/shape/password;
3 no paired host or internal host not paired; 4 no user credentials;
5 pair marker missing/empty with --require-pair; 6 PEM/pubkey/key mismatch.
"""
from __future__ import annotations

import argparse
import json
import string
import subprocess
import sys

PEM_KEYS = ("client_private_key", "client_certificate", "server_certificate")
INTERNAL_ADDRESSES = {"127.0.0.1", "localhost", "::1"}
INTERNAL_PORT = 47989
DEFAULT_ITERATIONS = 150_000
OPENSSL_TIMEOUT = 5


def fail(code: int, reason: str, **counts: int) -> None:
    msg = f"MWS_STATE_FAIL reason={reason}"
    if counts:
        msg += " " + " ".join(f"{k}={v}" for k, v in counts.items())
    print(msg, file=sys.stderr)
    sys.exit(code)


def openssl(args: list[str], data: str) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(["openssl", *args], input=data.encode(),
                              capture_output=True, check=False, timeout=OPENSSL_TIMEOUT)
    except (subprocess.TimeoutExpired, OSError):
        class _Timeout:
            returncode = 124
            stdout = b""
        return _Timeout()  # type: ignore[return-value]


def private_pub_der(pem: str) -> bytes | None:
    # -passin pass: avoids an interactive passphrase prompt on encrypted keys
    # (they will fail closed instead of blocking).
    p = openssl(["pkey", "-passin", "pass:", "-pubout", "-outform", "DER"], pem)
    return p.stdout if p.returncode == 0 and p.stdout else None


def cert_pub_der(pem: str) -> bytes | None:
    p = openssl(["x509", "-pubkey", "-noout"], pem)
    if p.returncode != 0 or not p.stdout:
        return None
    # The input is a public key PEM; use -pubin (plain `pkey -pubout` expects
    # a private key and would fail).
    q = openssl(["pkey", "-pubin", "-pubout", "-outform", "DER"],
                p.stdout.decode("utf-8", "replace"))
    return q.stdout if q.returncode == 0 and q.stdout else None


def cert_valid(pem: str) -> bool:
    return openssl(["x509", "-noout"], pem).returncode == 0


def valid_password(pw: object) -> bool:
    if not isinstance(pw, dict):
        return False
    salt = pw.get("salt")
    h = pw.get("hash")
    it = pw.get("iterations", DEFAULT_ITERATIONS)
    if not isinstance(salt, str) or not isinstance(h, str):
        return False
    # Pinned hex arrays: salt [u8;16] -> 32 hex chars, hash [u8;32] -> 64.
    if len(salt) != 32 or len(h) != 64:
        return False
    # hex::decode rejects whitespace; enforce canonical lowercase/uppercase hex.
    if any(c not in string.hexdigits for c in salt + h):
        return False
    try:
        # Lengths above guarantee decoded 16/32 bytes for canonical hex.
        bytes.fromhex(salt)
        bytes.fromhex(h)
    except ValueError:
        return False
    # bool is a subclass of int in Python; reject it, zero (cannot authenticate),
    # and out-of-range values. Missing iterations uses the pinned default 150000.
    if isinstance(it, bool) or not isinstance(it, int):
        return False
    if it <= 0 or it > 0xFFFFFFFF:
        return False
    return True


def pair_ok(pi: object) -> bool:
    if not isinstance(pi, dict):
        return False
    if not all(isinstance(pi.get(k), str) and pi.get(k) for k in PEM_KEYS):
        return False
    priv = private_pub_der(pi["client_private_key"])
    cert = cert_pub_der(pi["client_certificate"])
    if priv is None or cert is None:
        return False
    if priv != cert:
        return False
    return cert_valid(pi["server_certificate"])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--pair-marker")
    ap.add_argument("--require-pair", action="store_true")
    args = ap.parse_args()

    try:
        with open(args.data, encoding="utf-8") as f:
            obj = json.load(f)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        fail(2, "MALFORMED_OR_UNREADABLE_JSON", error=type(exc).__name__)

    if not isinstance(obj, dict):
        fail(2, "NOT_OBJECT")
    if not obj:
        fail(2, "EMPTY_OBJECT")
    if not any(k in obj for k in ("version", "users", "hosts", "roles")):
        fail(2, "MARKER_ONLY")

    ver = obj.get("version")
    if ver == "3":
        if not isinstance(obj.get("users"), dict) or not isinstance(obj.get("hosts"), dict):
            fail(2, "V3_USERS_HOSTS_NOT_OBJECTS")
        if not obj.get("roles"):
            fail(2, "V3_MISSING_ROLES")
        users, hosts = obj["users"], obj["hosts"]
    elif ver == "2":
        if not isinstance(obj.get("users"), dict) or not isinstance(obj.get("hosts"), dict):
            fail(2, "V2_USERS_HOSTS_NOT_OBJECTS")
        users, hosts = obj["users"], obj["hosts"]
    elif ver == "1" or (ver is None and isinstance(obj.get("hosts"), list)):
        fail(2, "LEGACY_V1_NO_USER_CREDENTIALS")
    else:
        fail(2, "UNKNOWN_VERSION")

    users_list = list(users.values())
    hosts_list = list(hosts.values())
    has_invalid_shape = any(
        isinstance(u, dict)
        and u.get("password") is not None
        and not valid_password(u.get("password"))
        for u in users_list
    )
    if not any(
        isinstance(u, dict)
        and u.get("password") is not None
        and valid_password(u.get("password"))
        and isinstance(u.get("client_unique_id"), str)
        and u.get("client_unique_id")
        for u in users_list
    ):
        fail(4, "BAD_PASSWORD_SHAPE" if has_invalid_shape else "NO_USER_CREDENTIALS",
             users=len(users_list), hosts=len(hosts_list))

    paired = [h for h in hosts_list if isinstance(h, dict) and isinstance(h.get("pair_info"), dict)]
    if not paired:
        fail(3, "NO_PAIRED_HOST", users=len(users_list), hosts=len(hosts_list))

    # The internal Sunshine host (pinned quickstart-pair default 127.0.0.1:47989)
    # must be paired; extra external hosts may also be paired.
    internal_paired = False
    for h in paired:
        addr = str(h.get("address", ""))
        port = h.get("http_port", h.get("port", None))
        try:
            port_i = int(port)
        except (TypeError, ValueError):
            continue
        if addr in INTERNAL_ADDRESSES and port_i == INTERNAL_PORT:
            internal_paired = True
            break
    if not internal_paired:
        fail(3, "INTERNAL_HOST_NOT_PAIRED", users=len(users_list), hosts=len(hosts_list),
             internal_port=INTERNAL_PORT)

    for h in paired:
        if not pair_ok(h.get("pair_info")):
            # Distinguish incomplete/non-object/invalid pubkeys/mismatch without
            # printing owner IDs or PEM material.
            pi = h.get("pair_info")
            if not isinstance(pi, dict):
                fail(6, "PAIR_INFO_NOT_OBJECT")
            if not all(isinstance(pi.get(k), str) and pi.get(k) for k in PEM_KEYS):
                fail(6, "PAIR_PEM_INCOMPLETE")
            if private_pub_der(pi["client_private_key"]) is None or cert_pub_der(pi["client_certificate"]) is None:
                fail(6, "PAIR_PUBKEY_UNAVAILABLE")
            fail(6, "PAIR_CERT_KEY_MISMATCH")

    if args.require_pair:
        if not args.pair_marker:
            fail(5, "PAIR_MARKER_PATH_MISSING")
        try:
            with open(args.pair_marker, encoding="utf-8") as f:
                marker = f.read()
        except OSError:
            fail(5, "PAIR_MARKER_MISSING")
        if not marker.strip():
            fail(5, "PAIR_MARKER_EMPTY")

    print(f"MWS_STATE_OK users={len(users_list)} hosts={len(hosts_list)} paired={len(paired)} internal_paired=yes")
    return 0


if __name__ == "__main__":
    sys.exit(main())