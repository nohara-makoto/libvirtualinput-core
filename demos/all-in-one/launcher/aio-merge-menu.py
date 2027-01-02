#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Merge static menu items into an existing labwc menu without replacing it.

Usage: aio-merge-menu.py EXISTING CANDIDATE OUTPUT

Reads the existing (user-edited) menu and the freshly generated candidate.
For every required static item present in the candidate but missing from the
existing root menu by label, inserts a copy before the root menu's closing
tag.  All existing elements, comments and formatting outside the insertion
are preserved.  OUTPUT is written atomically and validated before being
renamed into place.  If nothing is missing, OUTPUT is a copy of EXISTING.
"""
from __future__ import annotations

import copy
import os
import sys
import tempfile
import xml.etree.ElementTree as ET

STATIC_LABELS = {"Terminal", "Files", "Web Browser", "Gamepad Test"}


def _root_menu(root: ET.Element) -> ET.Element:
    if root.tag == "menu":
        return root
    for menu in root.iter("menu"):
        if menu.get("id") == "root-menu":
            return menu
    return root


def main() -> int:
    if len(sys.argv) != 4:
        print("usage: aio-merge-menu.py EXISTING CANDIDATE OUTPUT", file=sys.stderr)
        return 64
    existing_path, candidate_path, out_path = sys.argv[1:4]
    try:
        existing = open(existing_path, encoding="utf-8").read()
        candidate = open(candidate_path, encoding="utf-8").read()
        old_root = ET.fromstring(existing)
        new_root = ET.fromstring(candidate)
    except (OSError, ET.ParseError) as exc:
        print(f"aio-merge-menu: parse error: {exc}", file=sys.stderr)
        return 1

    menu = _root_menu(old_root)
    existing_labels = {item.get("label") for item in menu.iter("item")}

    additions = []
    for item in new_root.iter("item"):
        label = item.get("label")
        if label not in STATIC_LABELS or label in existing_labels:
            continue
        cmd = item.find(".//command")
        if cmd is None or not (cmd.text or "").strip():
            continue
        additions.append(copy.deepcopy(item))

    if not additions:
        # No change: still produce OUTPUT so the caller can atomically install.
        out = existing
    else:
        block = "\n".join("    " + ET.tostring(item, encoding="unicode") for item in additions)
        # The root menu is the outermost <menu>; its closing tag is the last
        # one in the document (nested submenus close earlier).
        idx = existing.rfind("</menu>")
        if idx < 0:
            print("aio-merge-menu: root menu closing tag not found", file=sys.stderr)
            return 1
        out = existing[:idx] + block + "\n" + existing[idx:]
        try:
            ET.fromstring(out)
        except ET.ParseError as exc:
            print(f"aio-merge-menu: merged XML invalid: {exc}", file=sys.stderr)
            return 1

    try:
        _mode = os.stat(existing_path).st_mode & 0o777
    except OSError:
        _mode = 0o644
    out_dir = os.path.dirname(os.path.abspath(out_path)) or "."
    fd, tmp = tempfile.mkstemp(prefix=".menu.aio.", dir=out_dir)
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