#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Create a realistic pinned-MWS v3 data.json fixture for the AIO mocks.

Usage: make_valid_mws_state.py OUT [--extra-user] [--extra-host]
                              [--modify-password] [--unpaired] [--no-password]
                              [--old-lengths] [--both-bad-keys]
                              [--one-bad-key] [--external-only]

The fixture mirrors the pinned MWS v3.1.0 schema (MrCreativ3001/moonlight-web-stream
a3c4e21b): salt is hex 32 chars (16 bytes), hash hex 64 chars (32 bytes),
iterations defaults to 150000; hosts have pair_info with client key/cert and
server cert PEMs; the internal host is 127.0.0.1:47989.  Variants are for
fail-closed fixtures: --old-lengths uses the incorrect 64/128-char hex strings,
--both-bad-keys/--one-bad-key break the pair key material, --external-only
pairs an external host but leaves the internal host unpaired.  --unpaired/
--no-password/--extra-user/--extra-host/--modify-password cover the other
fixtures.  No secrets are printed.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys


def sh(args: list[str]) -> str:
    return subprocess.run(args, check=True, capture_output=True).stdout.decode()


def make_cert_pair(cn: str) -> tuple[str, str, str]:
    key = sh(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"])
    open("/tmp/fixture.key", "wb").write(key.encode())
    subprocess.run(["openssl", "req", "-new", "-x509", "-key", "/tmp/fixture.key",
                   "-out", "/tmp/fixture-client.crt", "-days", "1", "-subj", f"/CN={cn}"], check=True)
    subprocess.run(["openssl", "req", "-new", "-x509", "-key", "/tmp/fixture.key",
                   "-out", "/tmp/fixture-server.crt", "-days", "1", "-subj", f"/CN={cn}-server"], check=True)
    return (key,
            open("/tmp/fixture-client.crt", encoding="utf-8").read(),
            open("/tmp/fixture-server.crt", encoding="utf-8").read())


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--extra-user", action="store_true")
    ap.add_argument("--extra-host", action="store_true")
    ap.add_argument("--modify-password", action="store_true")
    ap.add_argument("--unpaired", action="store_true")
    ap.add_argument("--no-password", action="store_true")
    ap.add_argument("--old-lengths", action="store_true")
    ap.add_argument("--both-bad-keys", action="store_true")
    ap.add_argument("--one-bad-key", action="store_true")
    ap.add_argument("--external-only", action="store_true")
    ap.add_argument("--whitespace-hex", action="store_true")
    ap.add_argument("--iterations-zero", action="store_true")
    args = ap.parse_args()

    salt_len = 32 if args.old_lengths else 16
    hash_len = 64 if args.old_lengths else 32
    salt = "ab" * salt_len
    h = ("ef" * hash_len) if args.modify_password else ("cd" * hash_len)
    if args.whitespace_hex:
        # same visual length, but a space makes hex::decode fail (unlike bytes.fromhex)
        salt = salt[:15] + " " + salt[16:] if len(salt) >= 17 else salt + " "
    password = None if args.no_password else {"salt": salt, "hash": h, "iterations": 150000}
    if args.iterations_zero and password is not None:
        password = {**password, "iterations": 0}

    users = {
        "1": {
            "role_id": 1,
            "name": "demo",
            "password": password,
            "client_unique_id": "u1",
        }
    }
    if args.extra_user:
        users["2"] = {
            "role_id": 2,
            "name": "extra",
            "password": {"salt": "11" * 16, "hash": "22" * 32, "iterations": 150000},
            "client_unique_id": "u2",
        }

    permissions = {
        "allow_add_hosts": True,
        "maximum_bitrate_kbps": None,
        "allow_codec_h264": True,
        "allow_codec_h265": True,
        "allow_codec_av1": True,
        "allow_hdr": True,
        "allow_transport_webrtc": True,
        "allow_transport_websockets": True,
    }
    roles = {
        "0": {"name": "Admin", "ty": "Admin", "default_settings": {}, "permissions": permissions},
        "1": {"name": "User", "ty": "User", "default_settings": {}, "permissions": permissions},
    }

    internal_key, internal_cert, internal_server = make_cert_pair("client")
    if args.both_bad_keys:
        internal_pair = {"client_private_key": "not-a-pem",
                        "client_certificate": "not-a-pem",
                        "server_certificate": "not-a-pem"}
    elif args.one_bad_key:
        internal_pair = {"client_private_key": "not-a-pem",
                        "client_certificate": internal_cert,
                        "server_certificate": internal_server}
    else:
        internal_pair = {"client_private_key": internal_key,
                        "client_certificate": internal_cert,
                        "server_certificate": internal_server}

    hosts = {
        "1": {
            "owner": None,
            "address": "127.0.0.1",
            "http_port": 47989,
            "pair_info": None if args.unpaired else internal_pair,
            "cache": {"name": "local", "mac": None},
        }
    }
    if args.extra_host:
        hosts["2"] = {
            "owner": None,
            "address": "127.0.0.2",
            "http_port": 47991,
            "pair_info": None,
            "cache": {"name": "extra", "mac": None},
        }
    if args.external_only:
        ext_key, ext_cert, ext_server = make_cert_pair("external")
        hosts["1"]["pair_info"] = None
        hosts["2"] = {
            "owner": None,
            "address": "127.0.0.2",
            "http_port": 47991,
            "pair_info": {"client_private_key": ext_key,
                          "client_certificate": ext_cert,
                          "server_certificate": ext_server},
            "cache": {"name": "external", "mac": None},
        }

    data = {
        "version": "3",
        "users": users,
        "hosts": hosts,
        "roles": roles,
        "default_role_id": 0,
        "default_user_id": 1,
    }
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(data, f)
    return 0


if __name__ == "__main__":
    sys.exit(main())