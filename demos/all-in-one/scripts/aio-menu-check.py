#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Validate the restored AIO payload, menu and desktop entries.

Usage: aio-menu-check.py [--root DIR] [--menu FILE]

The check is intentionally independent for OpenGL and Vulkan: either one
missing is a failure.  It verifies installed executables, WAD readability,
desktop Exec resolution (including the Wayland vkcube argument), menu labels
and the restored app commands.  It does not launch a GPU/display; that is a
runtime/manual acceptance matter, not a static existence check.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import xml.etree.ElementTree as ET


def fail(msg: str) -> None:
    print(f"AIO_MENU_CHECK_FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def exists(root: str, path: str) -> bool:
    return os.path.isfile(os.path.join(root, path.lstrip("/")))


def executable(root: str, path: str) -> bool:
    p = os.path.join(root, path.lstrip("/"))
    return os.path.isfile(p) and os.access(p, os.X_OK)


def resolve(root: str, command: str) -> str | None:
    """Resolve the first real executable in a menu command (handles env/args)."""
    parts = command.split()
    i = 0
    while i < len(parts):
        tok = parts[i]
        if tok in ("env", "nice", "ionice", "stdbuf", "timeout", "xargs"):
            i += 1
            # skip environment assignments for env
            if tok == "env":
                while i < len(parts) and "=" in parts[i] and not parts[i].startswith("="):
                    i += 1
            continue
        break
    if i >= len(parts):
        return None
    exe = parts[i]
    candidates = [exe]
    for d in ("usr/bin", "usr/sbin", "usr/local/bin", "usr/local/sbin", "bin", "sbin", "usr/games", "usr/local/games"):
        candidates.append(os.path.join(root, d, exe))
    for c in candidates:
        if os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default="/")
    ap.add_argument("--menu", default="/tmp/aio-menu-check.xml")
    args = ap.parse_args()
    root = os.path.abspath(args.root)

    # 1. restored executables (GL and Vulkan are separate, mandatory items)
    required_execs = {
        "GL": "/usr/bin/glmark2-wayland",
        "Vulkan": "/usr/bin/vkcube",
        "Woof": "/usr/games/woof",
        "Firefox": "/usr/bin/firefox-esr",
        "Gamepad Test": "/usr/local/bin/gamepad_tester",
        "File Manager": "/usr/bin/thunar",
        "Terminal": "/usr/bin/xfce4-terminal",
        "consumer wrapper": "/usr/local/bin/aio-consumer-run",
    }
    for name, path in required_execs.items():
        if not executable(root, path):
            fail(f"missing executable {name}: {path}")

    # 2. Freedoom WADs: readable data, not executable
    for wad in ("/usr/share/games/doom/freedoom1.wad", "/usr/share/games/doom/freedoom2.wad"):
        p = os.path.join(root, wad.lstrip("/"))
        if not os.path.isfile(p) or not os.access(p, os.R_OK):
            fail(f"missing/unreadable WAD: {wad}")
        if os.access(p, os.X_OK):
            fail(f"WAD is executable (unexpected): {wad}")

    # 3. desktop entries: Exec resolves individually, and the GL/Vulkan
    #    entries carry the expected Wayland invocation.
    desktop_dir = os.path.join(root, "usr/share/applications/t7g")
    if not os.path.isdir(desktop_dir):
        fail(f"missing desktop directory: {desktop_dir}")
    desktops = sorted(f for f in os.listdir(desktop_dir) if f.endswith(".desktop"))
    if not desktops:
        fail("no t7g desktop entries")
    for name in desktops:
        text = open(os.path.join(desktop_dir, name), encoding="utf-8").read()
        exec_line = next((ln for ln in text.splitlines() if ln.startswith("Exec=")), None)
        if not exec_line:
            fail(f"desktop without Exec=: {name}")
        command = exec_line[len("Exec="):].strip()
        if not resolve(root, command):
            fail(f"desktop Exec not resolvable: {name}: {command}")
    vk = os.path.join(desktop_dir, "31-aio-vkcube.desktop")
    if not os.path.isfile(vk):
        fail("missing 31-aio-vkcube.desktop")
    vk_text = open(vk, encoding="utf-8").read()
    vk_exec = next((ln for ln in vk_text.splitlines() if ln.startswith("Exec=")), "")
    if vk_exec != "Exec=vkcube --wsi wayland":
        fail(f"vkcube desktop Exec must be 'vkcube --wsi wayland', got {vk_exec!r}")
    gl = os.path.join(desktop_dir, "30-aio-glmark2-wayland.desktop")
    if not os.path.isfile(gl):
        fail("missing 30-aio-glmark2-wayland.desktop")
    gl_text = open(gl, encoding="utf-8").read()
    gl_exec = next((ln for ln in gl_text.splitlines() if ln.startswith("Exec=")), "")
    if gl_exec != "Exec=glmark2-wayland":
        fail(f"glmark2 desktop Exec must be 'glmark2-wayland', got {gl_exec!r}")

    # 4. the real vkcube binary supports the pinned Wayland WSI argument
    vkcube = os.path.join(root, "usr/bin/vkcube")
    try:
        help_out = subprocess.run(
            [vkcube, "--help"], capture_output=True, text=True, timeout=10
        ).stdout + subprocess.run(
            [vkcube, "--help"], capture_output=True, text=True, timeout=10
        ).stderr
    except (OSError, subprocess.SubprocessError) as exc:
        fail(f"vkcube --help failed: {exc}")
    if "--wsi" not in help_out or "wayland" not in help_out.lower():
        fail("vkcube does not advertise --wsi wayland")

    # 5. menu: parse, required labels, independent GL and Vulkan items,
    #    and the restored app commands actually present in the menu.
    try:
        tree = ET.parse(args.menu)
    except (OSError, ET.ParseError) as exc:
        fail(f"menu XML parse error: {exc}")
    menu = tree.getroot().find("menu")
    if menu is None:
        fail("menu has no root-menu element")
    labels = {item.get("label") for item in menu.iter("item")}
    required_labels = {"Terminal", "Files", "Gamepad Test"}
    missing = required_labels - labels
    if missing:
        fail(f"menu missing static items: {sorted(missing)}")
    if not any(label in ("Woof! Freedoom Phase 1", "Woof! Freedoom Phase 2") for label in labels):
        fail("menu lacks Woof/Freedoom items")
    # GL and Vulkan are independent requirements (not OR).
    if "glmark2 Wayland" not in labels:
        fail("menu lacks the GL item (glmark2 Wayland)")
    if "vkcube" not in labels:
        fail("menu lacks the Vulkan item (vkcube)")
    # restored app commands present in the menu
    menu_commands = {
        " ".join((cmd.text or "").split())
        for cmd in menu.iter("command")
        if cmd.text
    }
    for command in (
        "vkcube --wsi wayland",
        "glmark2-wayland",
        "woof",
        "gamepad_tester",
        "firefox-esr",
        "thunar",
        "xfce4-terminal",
    ):
        if not any(command in mc for mc in menu_commands):
            fail(f"menu lacks restored command: {command}")
    print(f"AIO_MENU_CHECK_OK items={len(list(menu.iter('item')))} "
          f"gl={'yes' if 'glmark2 Wayland' in labels else 'no'} "
          f"vulkan={'yes' if 'vkcube' in labels else 'no'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())