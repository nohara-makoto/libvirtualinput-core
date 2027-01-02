#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Add only the agreed managed keybindings to a user-owned Labwc rc.xml.

Usage: aio-merge-rc.py EXISTING OUTPUT TERMINAL_COMMAND

The existing file is parsed for validation and for the two agreed keybindings
(A-Return terminal, C-A-Space root menu).  Missing ones are inserted before
</keyboard>; all other elements, comments and formatting are preserved.  If
both are already present, OUTPUT is a copy of EXISTING.  OUTPUT is atomic.
"""
from __future__ import annotations

import os
import sys
import tempfile
import xml.etree.ElementTree as ET


def _keybinds(root: ET.Element) -> set[str]:
    keys = set()
    for kb in root.iter("keybind"):
        key = kb.get("key")
        if key:
            keys.add(key)
    return keys


def main() -> int:
    if len(sys.argv) != 4:
        print("usage: aio-merge-rc.py EXISTING OUTPUT TERMINAL_COMMAND", file=sys.stderr)
        return 64
    existing_path, out_path, terminal_cmd = sys.argv[1:4]
    try:
        existing = open(existing_path, encoding="utf-8").read()
        root = ET.fromstring(existing)
    except (OSError, ET.ParseError) as exc:
        print(f"aio-merge-rc: parse error: {exc}", file=sys.stderr)
        return 1
    keys = _keybinds(root)
    missing = [k for k in ("A-Return", "C-A-Space") if k not in keys]
    if not missing:
        out = existing
    else:
        pieces = []
        if "A-Return" in missing:
            pieces.append(
                '    <keybind key="A-Return">\n'
                f"      <action name=\"Execute\"><command>{terminal_cmd}</command></action>\n"
                "    </keybind>"
            )
        if "C-A-Space" in missing:
            pieces.append(
                "    <keybind key=\"C-A-Space\">\n"
                "      <action name=\"ShowMenu\"><menu>root-menu</menu></action>\n"
                "    </keybind>"
            )
        idx = existing.find("</keyboard>")
        if idx < 0:
            print("aio-merge-rc: </keyboard> not found", file=sys.stderr)
            return 1
        out = existing[:idx] + "\n" + "\n".join(pieces) + "\n" + existing[idx:]
        try:
            ET.fromstring(out)
        except ET.ParseError as exc:
            print(f"aio-merge-rc: merged XML invalid: {exc}", file=sys.stderr)
            return 1
    try:
        _mode = os.stat(existing_path).st_mode & 0o777
    except OSError:
        _mode = 0o644
    out_dir = os.path.dirname(os.path.abspath(out_path)) or "."
    fd, tmp = tempfile.mkstemp(prefix=".rc.aio.", dir=out_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(out)
        os.replace(tmp, out_path)
        os.chmod(out_path, _mode)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return 0


if __name__ == "__main__":
    sys.exit(main())