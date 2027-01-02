#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Test-only helper: find a menu item by exact label in the generated menu XML.

Reads labwc menu XML on stdin.  The AIO menu is generated at runtime, so the
old "Games only / flattened descendant index" logic is replaced by the real
root -> submenu -> item hierarchy and direct sibling order.

Output (default, compatibility): the 0-based index of the item among its
parent menu's direct item children (or its root index for a top-level item).

Output (--json): a JSON object with the label, the menu path, the nearest
ancestor menu (or root-menu), that menu's root index, the item's direct-item
index, and whether it is inside a submenu.  The runner passes these to
menu_launch so the navigation follows the generated hierarchy instead of a
fixed Down3/Games/flattened index.
"""
from __future__ import annotations

import argparse
import json
import sys
import xml.etree.ElementTree as ET


def _direct_items(menu: ET.Element) -> list[ET.Element]:
    return [c for c in list(menu) if c.tag == "item"]


def _menu_label(menu: ET.Element) -> str:
    return menu.get("label") or menu.get("id") or "menu"


def _direct_item_index(menu: ET.Element, target: ET.Element) -> int:
    # Index among direct item children (menus are not items for the
    # submenu's Down/Enter sequence used by menu_launch).
    return sum(1 for c in list(menu) if c.tag == "item" and c is not target
               and list(menu).index(c) < list(menu).index(target))


def find(root: ET.Element, label: str) -> dict | None:
    hits: list[dict] = []

    def walk(node: ET.Element, chain: list[dict]) -> None:
        for i, child in enumerate(list(node)):
            if child.tag == "item":
                if (child.get("label") or "") == label:
                    # Nearest ancestor menu (excluding the root).
                    parent_entry = None
                    for entry in reversed(chain):
                        if entry["node"] is not root and entry["node"].tag == "menu":
                            parent_entry = entry
                            break
                    if parent_entry is None:
                        hits.append({
                            "label": label,
                            "path": [e["label"] for e in chain] + [label],
                            "parent": "root-menu",
                            "parent_index": 0,
                            "item_index": i,
                            "in_submenu": False,
                            "nested_submenu": False,
                        })
                    else:
                        menu = parent_entry["node"]
                        # The menu must be a direct child of root for the
                        # simple root->submenu->item navigation.
                        supported = any(
                            e["node"] is root for e in chain[:chain.index(parent_entry)]
                        )
                        hits.append({
                            "label": label,
                            "path": [e["label"] for e in chain] + [label],
                            "parent": _menu_label(menu),
                            "parent_index": parent_entry["index"],
                            "item_index": _direct_item_index(menu, child),
                            "in_submenu": True,
                            "nested_submenu": not supported,
                        })
            if child.tag == "menu":
                walk(child, chain + [{
                    "node": child,
                    "label": _menu_label(child),
                    "index": i,
                    "parent": node,
                }])

    walk(root, [{"node": root, "label": "root-menu", "index": 0, "parent": None}])
    if not hits:
        return None
    # Prefer a supported (root-level submenu, direct item) hit.
    supported = [h for h in hits if not h["nested_submenu"]]
    return (supported or hits)[0]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--label", required=True)
    ap.add_argument("--json", action="store_true",
                    help="emit the navigation path JSON instead of the integer index")
    args = ap.parse_args()
    try:
        root = ET.fromstring(sys.stdin.read())
    except Exception as exc:  # noqa: BLE001
        print(f"MENU_INDEX_PARSE_ERROR {exc}", file=sys.stderr)
        return 2
    hit = find(root, args.label)
    if hit is None:
        print(f"MENU_INDEX_LABEL_NOT_FOUND {args.label}", file=sys.stderr)
        return 4
    if args.json:
        print(json.dumps(hit, ensure_ascii=False, sort_keys=True))
        return 0
    # Compatibility: the direct item index (or root index for a top-level item).
    print(hit["item_index"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())