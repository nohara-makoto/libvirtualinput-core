#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Unit test for the C helper's pure parsers/cert DER/durable-pair logic.

Covers NDJSON/first-line parsing, key=value ready markers, NUL environ parsing
(the stack child's inherited env, not PID 1), log key=value parsing, PEM
certificate DER -> SHA256, and durable internal-host selection from
pair_info/address/http_port plus the Sunshine named_devices registry match.
No live container or network is used.
"""
from __future__ import annotations

import hashlib
import importlib.util
import os
import pathlib
import ssl
import subprocess
import tempfile
import urllib.request


def load_helper():
    root = pathlib.Path(__file__).resolve().parents[1]
    spec = importlib.util.spec_from_file_location(
        "aio_c_postconditions", root / "tests/aio_c_postconditions.py"
    )
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def write(path: pathlib.Path, text: str) -> None:
    path.write_text(text)


def main() -> int:
    mod = load_helper()

    # NDJSON / first-line JSON parsing.
    assert mod.parse_json_body(b'{"hosts":[]}\n{"second":true}\n') == {"hosts": []}
    assert mod.parse_json_body(b'\n  {"hosts":[]}  \n') == {"hosts": []}
    assert mod.parse_json_body(b'not json') is None

    # MWS protected-API cookie-jar opener.  Regression: the module-level
    # `http` function shadows the http.cookiejar module, so the opener must
    # be built through an explicit alias/helper (previously AttributeError).
    opener = mod.mws_opener()
    assert isinstance(opener, urllib.request.OpenerDirector)
    assert any(isinstance(h, urllib.request.HTTPCookieProcessor)
               for h in opener.handlers)

    # key=value ready marker (the bare READY line is ignored).
    with tempfile.NamedTemporaryFile("w", delete=False) as tf:
        write_path = tf.name
        tf.write("READY\nmode=cpu\nencoder=libx264\npid=123\nsocket=wayland-0\n")
    try:
        kv = mod.read_kv(write_path)
        assert kv == {"mode": "cpu", "encoder": "libx264",
                      "pid": "123", "socket": "wayland-0"}, kv
    finally:
        os.unlink(write_path)

    # NUL-separated environ, including values containing '='.
    env = mod.parse_environ(
        b"LVI_MODE=cpu\0LVI_ENCODER=libx264\0LVI_FINAL_MODE=a=b\0PATH=/x\0")
    assert env == {"LVI_MODE": "cpu", "LVI_ENCODER": "libx264",
                   "LVI_FINAL_MODE": "a=b", "PATH": "/x"}, env

    # Log key=value parsing (fixed order not required).
    fields = mod.log_kv(
        "stack READY mode=cpu encoder=libx264 final=cpu fallback=no "
        "socket=wayland-0")
    assert (fields.get("mode"), fields.get("encoder"), fields.get("final"),
            fields.get("fallback")) == ("cpu", "libx264", "cpu", "no"), fields

    # PEM -> cert DER -> SHA256; non-cert strings fail closed.
    with tempfile.TemporaryDirectory() as d:
        cert = os.path.join(d, "cert.pem")
        key = os.path.join(d, "key.pem")
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
             "-keyout", key, "-out", cert, "-days", "1", "-subj", "/CN=test"],
            check=True, capture_output=True)
        pem = open(cert, encoding="utf-8").read()
        der = mod.cert_der(pem)
        assert der == ssl.PEM_cert_to_DER_cert(pem)
        assert mod.der_sha256(der) == hashlib.sha256(der).hexdigest()
        assert mod.cert_der("not a certificate") is None
        assert mod.cert_der("") is None
        assert mod.cert_der(None) is None
        assert mod.der_sha256(None) is None

        # A second certificate for a negative registry match.
        cert2 = os.path.join(d, "cert2.pem")
        key2 = os.path.join(d, "key2.pem")
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
             "-keyout", key2, "-out", cert2, "-days", "1", "-subj", "/CN=test2"],
            check=True, capture_output=True)
        pem2 = open(cert2, encoding="utf-8").read()

        # Durable internal host selection: pair_info + address/http_port are
        # authoritative; API-derived "paired" is not consulted.  A host with
        # Paired but no pair_info must be ignored, and a different port must
        # not be selected.
        data = {
            "users": {"demo": {"password": {"salt": "00" * 16,
                                            "hash": "00" * 32,
                                            "iterations": 150000},
                              "client_unique_id": "u"}},
            "hosts": {
                "internal": {
                    "host_id": "internal", "address": "127.0.0.1",
                    "http_port": 47989, "paired": "NotPaired",
                    "pair_info": {
                        "client_private_key": open(key, encoding="utf-8").read(),
                        "client_certificate": pem,
                        "server_certificate": pem,
                    },
                },
                "external": {
                    "host_id": "external", "address": "127.0.0.1",
                    "http_port": 47990, "paired": "Paired",
                    "pair_info": {
                        "client_private_key": open(key2, encoding="utf-8").read(),
                        "client_certificate": pem2,
                        "server_certificate": pem2,
                    },
                },
                "nopair": {
                    "host_id": "nopair", "address": "127.0.0.1",
                    "http_port": 47989, "paired": "Paired",
                },
            },
        }
        assert mod.select_internal_host(data["hosts"])["host_id"] == "internal"
        assert mod.select_internal_host({"x": {"address": "127.0.0.1",
                                             "http_port": "bad",
                                             "pair_info": {}}}) is None
        assert mod.select_internal_host({}) is None

        # API /api/hosts schema: the real API returns a list of hosts with
        # host_id/paired (and optionally address/port), while the durable
        # data.json has the authoritative pair_info/address/http_port and may
        # have no host_id.  The API host is selected by address/port when
        # present, else by the single host with a host_id; derived `paired`
        # is not required for the durable pair.
        internal_api = {"host_id": None, "address": "127.0.0.1",
                        "http_port": 47989, "pair_info": {}}
        api_one = [{"host_id": "1898491364", "name": "demo", "owner": "demo",
                    "paired": "Paired", "server_state": "running"}]
        assert mod.select_api_host(api_one, internal_api)["host_id"] == "1898491364"
        api_pending = [{"host_id": "2", "address": "127.0.0.1",
                        "http_port": 47989, "paired": "Pending"}]
        assert mod.select_api_host(api_pending, internal_api)["host_id"] == "2"
        api_multi = [{"host_id": "1", "paired": "Paired"},
                     {"host_id": "2", "paired": "Paired"}]
        assert mod.select_api_host(api_multi, internal_api) is None
        api_pref = [{"host_id": "1", "paired": "Paired"},
                    {"host_id": "2", "address": "127.0.0.1",
                     "http_port": 47989, "paired": "Paired"}]
        assert mod.select_api_host(api_pref, internal_api)["host_id"] == "2"
        assert mod.select_api_host([{"paired": "Paired"}], internal_api) is None

        # Entrypoint log: the "stack READY marker after Ns" line precedes the
        # key=value READY line; the helper must pick the actual field line
        # (0300Z false negative: first substring match had no mode/final).
        log_text = ("[aio] stack READY marker after 3s\n"
                    "[aio] stack READY mode=cpu encoder=libx264 final=cpu "
                    "fallback=no socket=wayland-0\n")
        assert mod.stack_ready_log_line(log_text) == (
            "[aio] stack READY mode=cpu encoder=libx264 final=cpu "
            "fallback=no socket=wayland-0")
        assert mod.stack_ready_log_line(
            "[aio] stack READY marker after 3s\n") is None

        # Sunshine named_devices registry: exactly one matching client cert.
        state = {"root": {"named_devices": [
            {"cert": pem}, {"cert": pem2}, {"cert": "not a pem"},
            {"cert": "/nonexistent/cert.pem"},
        ]}}
        assert mod.registry_match_count(mod.named_device_certs(state), der) == 1
        assert mod.registry_match_count(mod.named_device_certs(state), None) == 0
        assert mod.registry_match_count([], der) == 0
        state2 = {"root": {"named_devices": [{"cert": pem}, {"cert": pem}]}}
        assert mod.registry_match_count(mod.named_device_certs(state2), der) == 2

        # The real Sunshine state path (verified against a previous live volume).
        assert mod.SUN_STATE == "/data/sunshine/sunshine-state.json"

    print("ENV_UNIT_TEST_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())