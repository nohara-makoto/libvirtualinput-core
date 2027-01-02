#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# Labwc pipe-menu helper: emits <openbox_pipe_menu> for one submenu
# (games|emulators|accessories|multimedia|system|settings) built from
# the upstream labwc-menu-generator output plus direct .desktop
# parsing for the Emulators category.  Only installed applications
# are listed (Hidden/NoDisplay/TryExec honoured; no dead links).
import glob
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape

MODE = sys.argv[1] if len(sys.argv) > 1 else "games"
LABELS = {
    "games": "Games",
    "graphics": "Graphics",
    "emulators": "Emulators",
    "accessories": "Accessories",
    "multimedia": "Multimedia",
    "system": "System",
    "settings": "Settings",
}
GEN_ID = {
    "games": "Games",
    "accessories": "Accessories",
    "multimedia": "Multimedia",
    "system": "System",
    "settings": "Settings",
}


def generator_menus():
    if shutil.which("labwc-menu-generator") is None:
        return {}
    env = dict(os.environ)
    env["LANG"] = "C.UTF-8"
    try:
        proc = subprocess.run(
            ["labwc-menu-generator", "-p", "-n", "-I"],
            capture_output=True, text=True, env=env,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    if proc.returncode != 0:
        return {}
    out = proc.stdout
    i = out.find("<openbox_pipe_menu>")
    if i >= 0:
        out = out[i:]
    try:
        root = ET.fromstring(out)
    except ET.ParseError:
        return {}
    menus = {}
    for m in root.iter("menu"):
        mid = m.get("id")
        if mid:
            menus[mid] = m
    return menus


def item_xml(label, command, icon=None):
    icon_attr = f' icon="{escape(icon, {chr(34): "&quot;"})}"' if icon else ""
    return (
        f'    <item label="{escape(label, {chr(34): "&quot;"})}"{icon_attr}>\n'
        f'      <action name="Execute"><command>{escape(command)}</command></action>\n'
        f'    </item>'
    )


def menu_items_xml(menu_el):
    parts = []
    for item in menu_el.iter("item"):
        cmd_el = item.find(".//command")
        if cmd_el is None or not (cmd_el.text or "").strip():
            continue
        parts.append(item_xml(item.get("label", "?"), cmd_el.text.strip(), item.get("icon")))
    return parts


def parse_desktop(path):
    data = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            in_main = False
            for line in f:
                line = line.strip()
                if line.startswith("["):
                    in_main = line == "[Desktop Entry]"
                    continue
                if in_main and "=" in line:
                    k, v = line.split("=", 1)
                    data[k.strip()] = v.strip()
    except OSError:
        return None
    return data


def clean_exec(exec_line):
    tokens = [t for t in exec_line.split() if not re.fullmatch(r"%[fFuUick]", t)]
    return " ".join(tokens).strip()


def emulator_items():
    items = []
    seen = set()
    paths = sorted(glob.glob("/usr/share/applications/*.desktop"))
    paths += sorted(glob.glob(os.path.expanduser("~/.local/share/applications/*.desktop")))
    for path in paths:
        d = parse_desktop(path)
        if not d:
            continue
        if d.get("Hidden") == "true" or d.get("NoDisplay") == "true":
            continue
        cats = d.get("Categories", "")
        if "Emulator" not in cats:
            continue
        tryexec = d.get("TryExec", "")
        if tryexec and not shutil.which(tryexec):
            continue
        exe = clean_exec(d.get("Exec", ""))
        if not exe:
            continue
        dedup = exe.split()[0]
        if dedup in seen:
            continue
        seen.add(dedup)
        arch = ""
        if "*.desktop" in path:
            arch = ""
        items.append(item_xml(d.get("Name", "?"), exe, d.get("Icon")))
    return items


T7G_DIR = os.environ.get("T7G_APPS_DIR", "/usr/share/applications/t7g")
T7G_CATEGORY = "X-T7G-Category"


def t7g_entries(category):
    """(label, executable, icon) entries from the read-only test-profile dir.

    Entries are registered only when they are visible and their launcher
    exists; missing/undiscovered applications must not appear in the menu.
    """
    entries = []
    seen = set()
    for path in sorted(glob.glob(os.path.join(T7G_DIR, "*.desktop"))):
        d = parse_desktop(path)
        if not d:
            continue
        if d.get("Hidden") == "true" or d.get("NoDisplay") == "true":
            continue
        if d.get(T7G_CATEGORY) != category:
            continue
        exe = clean_exec(d.get("Exec", ""))
        if not exe:
            continue
        tryexec = d.get("TryExec", "")
        if tryexec:
            if not (shutil.which(tryexec) or os.path.exists(tryexec)):
                continue
        else:
            first = exe.split()[0]
            if not (shutil.which(first) or os.path.exists(first)):
                continue
        if exe in seen:
            continue
        seen.add(exe)
        entries.append((d.get("Name", "?"), exe, d.get("Icon")))
    return entries


def t7g_items(category, exclude=None):
    items = []
    exclude = exclude or set()
    for label, exe, icon in t7g_entries(category):
        if exe in exclude or exe.split()[0] in exclude:
            continue
        items.append(item_xml(label, exe, icon))
    return items


def desktop_items_for_categories(categories, exclude_exes=None):
    """Direct .desktop fallback used when labwc-menu-generator is absent.

    Only installed/visible entries are included; Hidden/NoDisplay and a
    missing TryExec/executable are skipped so the menu has no dead links.
    """
    wanted = set(categories)
    exclude = exclude_exes or set()
    items = []
    seen = set()
    paths = sorted(glob.glob("/usr/share/applications/*.desktop"))
    paths += sorted(glob.glob(os.path.expanduser("~/.local/share/applications/*.desktop")))
    for path in paths:
        d = parse_desktop(path)
        if not d:
            continue
        if d.get("Hidden") == "true" or d.get("NoDisplay") == "true":
            continue
        cats = {c for c in d.get("Categories", "").split(";") if c}
        if not (cats & wanted):
            continue
        exe = clean_exec(d.get("Exec", ""))
        if not exe:
            continue
        first = exe.split()[0]
        if first in exclude or exe in exclude:
            continue
        tryexec = d.get("TryExec", "")
        if tryexec and not shutil.which(tryexec):
            continue
        if not (shutil.which(first) or os.path.exists(first)):
            continue
        if first in seen:
            continue
        seen.add(first)
        items.append(item_xml(d.get("Name", "?"), exe, d.get("Icon")))
    return items


def static_item(label, command, icon=None):
    return item_xml(label, command, icon)


TERMINAL = os.environ.get("LABWC_TERMINAL") or next(
    (t for t in ("xfce4-terminal", "weston-terminal") if shutil.which(t)), ""
)


def terminal_command(*args):
    """Wayland-native terminal command.

    DISPLAY is unset so the terminal cannot fall back to Xwayland and
    GDK_BACKEND=wayland forces the native backend.  labwc exports the
    actual compositor socket to its children, so the socket name is not
    hardcoded here.
    """
    if not TERMINAL:
        return "true"
    prefix = "env -u DISPLAY GDK_BACKEND=wayland"
    if TERMINAL == "xfce4-terminal":
        cmd = f"{prefix} {TERMINAL} --disable-server"
    else:
        cmd = f"{prefix} {TERMINAL}"
    if args:
        cmd += " " + " ".join(args)
    return cmd


def wrap_terminal_commands(xml):
    """Wrap terminal commands that came from .desktop Exec lines."""

    def repl(m):
        cmd = m.group(1)
        toks = cmd.split()
        if not toks:
            return m.group(0)
        if toks[0] == "env" and "-u" in toks and "GDK_BACKEND=wayland" in toks:
            return m.group(0)
        exe = toks[0]
        terminal = None
        if exe == "env":
            terminal = next(
                (t for t in toks[1:]
                 if t.endswith("xfce4-terminal") or t.endswith("weston-terminal")),
                None,
            )
        elif exe.endswith("xfce4-terminal") or exe.endswith("weston-terminal"):
            terminal = exe
        if not terminal:
            return m.group(0)
        if terminal.endswith("xfce4-terminal") and "--disable-server" not in toks:
            cmd = cmd.replace(terminal, terminal + " --disable-server", 1)
        return f"<command>env -u DISPLAY GDK_BACKEND=wayland {cmd}</command>"

    return re.sub(r"<command>(.*?)</command>", repl, xml, flags=re.S)


def full_menu_xml():
    """Emit the complete root menu.xml.

    Static Terminal/Files/Web Browser/Gamepad Test are always present when
    their launchers exist.  Categories use the pinned labwc-menu-generator
    when it is available; otherwise the same categories are built with a
    normal .desktop parser (and the t7g entries), so an image without the
    generator still gets a valid, populated menu.  Only installed/visible
    entries are emitted (no dead links).
    """
    menus = generator_menus()
    gen_ok = shutil.which("labwc-menu-generator") is not None and bool(menus)
    out = ['<?xml version="1.0" encoding="UTF-8"?>', "<openbox_menu>", '  <menu id="root-menu">']
    out.append(static_item("Terminal", terminal_command(), "utilities-terminal"))
    out.append(static_item("Files", "thunar", "org.xfce.filemanager"))
    browser = next((b for b in ("chromium", "firefox-esr", "firefox", "epiphany")
                    if shutil.which(b)), None)
    if browser:
        out.append(static_item("Web Browser", browser, "web-browser"))

    t7g_games = t7g_entries("Games")
    t7g_graphics = t7g_entries("Graphics Tests")
    t7g_game_execs = {exe.split()[0] for _, exe, _ in t7g_games}

    # Games (generator Games items + conditional launchers + direct fallback)
    games_items = []
    if shutil.which("steam"):
        games_items.append(static_item("Steam", "steam", "steam"))
    wine = shutil.which("wine") or shutil.which("wine64")
    if wine:
        games_items.append(static_item("Wine Applications", f"{wine}cfg", "wine"))
    if gen_ok and "Games" in menus:
        games_items += menu_items_xml(menus["Games"])
        _games_cmds = set()
        for _it in menus["Games"].iter("item"):
            _c = _it.find(".//command")
            if _c is not None and _c.text:
                _games_cmds.add(_c.text.strip())
    else:
        _games_cmds = set()
        games_items += desktop_items_for_categories({"Game"}, exclude_exes=t7g_game_execs)
    games_items.extend(item_xml(label, exe, icon) for label, exe, icon in t7g_games)
    if shutil.which("gamepad_tester"):
        games_items.append(static_item("Gamepad Test", "gamepad_tester", "input-gaming"))
    if games_items:
        out.append('    <menu id="games" label="Games">')
        out += ["    " + i.replace("\n", "\n    ") for i in games_items]
        out.append("    </menu>")

    # Graphics (t7g first; direct .desktop fallback when empty)
    graphics_items = [item_xml(label, exe, icon) for label, exe, icon in t7g_graphics]
    if not graphics_items:
        graphics_items = desktop_items_for_categories({"Graphics", "3DGraphics"})
    if graphics_items:
        out.append('    <menu id="graphics" label="Graphics">')
        out += ["    " + i.replace("\n", "\n    ") for i in graphics_items]
        out.append("    </menu>")

    # Emulators (direct .desktop scan; omit submenu when empty)
    emu_items = emulator_items()
    if emu_items:
        out.append('    <menu id="emulators" label="Emulators">')
        out += ["    " + i.replace("\n", "\n    ") for i in emu_items]
        out.append("    </menu>")

    for mode, gen_id, label, categories in [
        ("accessories", "Accessories", "Accessories",
         {"Utility", "FileManager", "TerminalEmulator", "Network", "WebBrowser"}),
        ("multimedia", "Multimedia", "Multimedia", {"AudioVideo", "Audio"}),
        ("system", "System", "System", {"System"}),
        ("settings", "Settings", "Settings", {"Settings"}),
    ]:
        if gen_ok and gen_id in menus:
            items = menu_items_xml(menus[gen_id])
        else:
            items = desktop_items_for_categories(categories)
        if mode == "system":
            web_port = os.environ.get("LVI_CSRF_WEB_PORT", "47990")
            web_bin = browser or "chromium"
            items.append(static_item("Sunshine Web UI",
                                     f"{web_bin} --no-sandbox --disable-gpu --no-first-run https://127.0.0.1:{web_port}/",
                                     "dev.lizardbyte.app.Sunshine"))
            if TERMINAL == "xfce4-terminal":
                diag = terminal_command("-e", "/usr/local/bin/vinput-diagnostics")
            else:
                diag = terminal_command("--shell=/usr/local/bin/vinput-diagnostics")
            items.append(static_item("System Diagnostics", diag, "utilities-terminal"))
        if not items:
            continue
        out.append(f'    <menu id="{mode}" label="{label}">')
        out += ["    " + i.replace("\n", "\n    ") for i in items]
        out.append("    </menu>")
    out.append("    <separator/>")
    # NOTE: labwc's built-in client-list-combined-menu already exists;
    # redeclaring it errors ("menu id ... already exists") and a
    # ShowMenu action inside a menu item is invalid in labwc.  Window
    # switching is covered by the default Alt+Tab keybinds instead.
    out.append(static_item("Reconfigure", "labwc -r") if False else
               '    <item label="Reconfigure">\n      <action name="Reconfigure"/>\n    </item>')
    out.append("  </menu>")
    out.append("</openbox_menu>")
    return wrap_terminal_commands("\n".join(out) + "\n")


def main():
    if MODE == "full":
        sys.stdout.write(full_menu_xml())
        return
    label = LABELS.get(MODE, MODE)
    items = []
    menus = generator_menus()
    if MODE == "graphics":
        items = t7g_items("Graphics Tests")
        if not items:
            items = [item_xml("No graphics tests installed", "true")]
    elif MODE == "emulators":
        items = emulator_items()
        if not items:
            items = [item_xml("No emulators installed", "true")]
    else:
        gen_id = GEN_ID.get(MODE)
        if gen_id and gen_id in menus:
            items = menu_items_xml(menus[gen_id])
        elif gen_id == "Games":
            items = []
            if shutil.which("steam"):
                items.append(item_xml("Steam", "steam", "steam"))
            wine = shutil.which("wine") or shutil.which("wine64")
            if wine:
                items.insert(0 if not items else 1, item_xml("Wine Applications", f"{wine}cfg", "wine"))
            t7g_execs = {exe.split()[0] for _, exe, _ in t7g_entries("Games")}
            items += desktop_items_for_categories({"Game"}, exclude_exes=t7g_execs)
            items += t7g_items("Games")
            if shutil.which("gamepad_tester"):
                items.append(item_xml("Gamepad Test", "gamepad_tester", "input-gaming"))
        elif gen_id == "Graphics Tests":
            items = t7g_items("Graphics Tests")
            if not items:
                items = desktop_items_for_categories({"Graphics", "3DGraphics"})
        elif gen_id:
            cats = {
                "Accessories": {"Utility", "FileManager", "TerminalEmulator", "Network", "WebBrowser"},
                "Multimedia": {"AudioVideo", "Audio"},
                "System": {"System"},
                "Settings": {"Settings"},
            }.get(gen_id, set())
            items = desktop_items_for_categories(cats)
        else:
            items = []
        if MODE == "games" and not any("Gamepad Test" in it for it in items) \
                and shutil.which("gamepad_tester"):
            items.append(item_xml("Gamepad Test", "gamepad_tester", "input-gaming"))
    out = ['<openbox_pipe_menu>', f'  <menu id="{MODE}" label="{escape(label)}">']
    out += items
    out += ['  </menu>', '</openbox_pipe_menu>']
    sys.stdout.write(wrap_terminal_commands("\n".join(out) + "\n"))


if __name__ == "__main__":
    main()
