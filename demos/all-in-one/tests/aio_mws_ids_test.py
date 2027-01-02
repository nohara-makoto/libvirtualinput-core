#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Unit test for aio_mws_ids.py host selection (no network/login).

The real API /api/hosts is a list of host_id/paired entries and may omit
address/port; the durable internal host is 127.0.0.1:47989.  Selection must
prefer an address/port match when present, use the single host with an ID
when the API omits location, and refuse ambiguity/no-ID.
"""
from __future__ import annotations

import importlib.util
import pathlib


def load_tool():
    root = pathlib.Path(__file__).resolve().parents[1]
    spec = importlib.util.spec_from_file_location(
        "aio_mws_ids", root / "tests/aio_mws_ids.py")
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    mod = load_tool()

    # Actual fresh-run schema: one host, no address/port, has host_id.
    api_one = [{"host_id": "1898491364", "name": "demo", "owner": "demo",
                "paired": "Paired", "server_state": "running"}]
    assert mod.select_host(api_one, "127.0.0.1", 47989)["host_id"] == "1898491364"

    # Address/port match wins when present among multiple hosts.
    api_loc = [
        {"host_id": "1", "address": "127.0.0.1", "http_port": 47990,
         "paired": "Paired"},
        {"host_id": "2", "address": "127.0.0.1", "http_port": 47989,
         "paired": "Paired"},
    ]
    assert mod.select_host(api_loc, "127.0.0.1", 47989)["host_id"] == "2"

    # Multiple hosts with no location are ambiguous -> None.
    api_ambig = [{"host_id": "1", "paired": "Paired"},
                 {"host_id": "2", "paired": "Paired"}]
    assert mod.select_host(api_ambig, "127.0.0.1", 47989) is None

    # Located but no match -> None (do not guess).
    api_wrong = [{"host_id": "1", "address": "127.0.0.1",
                  "http_port": 47990, "paired": "Paired"}]
    assert mod.select_host(api_wrong, "127.0.0.1", 47989) is None

    # Missing host_id is not usable.
    assert mod.select_host([{"paired": "Paired"}], "127.0.0.1",
                          47989) is None

    print("IDS_UNIT_TEST_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
