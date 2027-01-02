#!/usr/bin/env python3
# Derived from libvirtualinput tests/playwright/menu_launch.py (commit 9a4ae40),
# test-only.  AIO adaptation: --mws/--ca/--index/--parent/--item-index and
# glmark2/vkcube entries, real Woof Exec, physical keyboard/#input focus,
# new-PID command-line verification, and optional per-game quit/return.
"""Launch a Labwc game via the GUI menu using the established keyboard sequence.

Menu keyboard semantics (labwc 0.8.3, verified in src/input/keyboard.c):
  Down/Up = move selection, Right = enter submenu, Return = execute, Esc = close.

The AIO runner passes the real generated-menu path from tests/aio_menu_index.py
(--parent/--parent-index/--item-index/--in-submenu) instead of a fixed
Down3/Games/flattened index.  The default path remains Games/Down3/Right/Down k.

Verification: the expected process must appear as a NEW PID whose command line
contains the real menu Exec, corroborated by screenshots.  The process check
uses podman exec (host side) only as evidence; the launch itself is via the
web-stream GUI input.  With --quit-return, non-Woof games are closed with
Alt+F4 and the new PIDs must disappear plus a post-exit screenshot; Woof is
reported UNC (quit/confirm prompt not established; no send) rather than faking
PASS/FAIL.

Run:
  python tests/playwright/menu_launch.py --game glmark2 \
      --host-id ... --app-id ... --parent Graphics --parent-index 4 \
      --item-index 0 --in-submenu --quit-return \
      --creds ... --out ...
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import (  # noqa: E402
    DEFAULT_CA, DEFAULT_CRED, launch_browser, login, parse_first_json,
    screenshot, stream_url,
)
import stream  # noqa: E402

# game -> (default Games-submenu item index k, expected process command pattern,
#         default container).  The runner passes the real generated-menu path
# and container; the real Woof Exec is /usr/games/woof with the Freedoom WADs.
GAMES = {
    "vulkan": (0, "/opt/gzdoom-stable/bin/gzdoom", "lvi-p22-cpu"),
    "woof": (1, "/usr/games/woof", "lvi-p22-cpu"),
    "woof2": (3, "/usr/games/woof", "lvi-p22-cpu"),
    "gamepad": (2, "gamepad_tester", "lvi-p22-cpu"),
    "glmark2": (0, "glmark2", "lvi-p22-cpu"),
    "vkcube": (1, "vkcube", "lvi-p22-cpu"),
}

POINTER = (1000, 500)


_PROC_SCRIPT = (
    'pattern="$1"; '
    'for d in /proc/[0-9]*; do '
    'cmd=$(tr "\\0" " " < "$d/cmdline" 2>/dev/null) || continue; '
    'case "$cmd" in *"$pattern"*) echo "${d#/proc/} $cmd";; esac; '
    'done'
)


def _proc_run(container: str, script: str, arg: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["podman", "exec", container, "sh", "-c", script, "sh", arg],
        capture_output=True, text=True,
    )


def new_pid_map(container: str, pattern: str) -> dict[str, str]:
    """Return pid -> args for processes whose cmdline contains pattern.

    Uses /proc/<pid>/cmdline inside the same container instead of ps, so the
    observation works in the read-only image and does not depend on procps
    options.  An empty result is reported as empty; the caller records the
    raw command/stderr rather than treating it as a launch.
    """
    proc = _proc_run(container, _PROC_SCRIPT, pattern)
    result: dict[str, str] = {}
    for line in proc.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2:
            result[parts[0]] = parts[1]
    if proc.returncode != 0:
        result.setdefault("__error__", f"rc={proc.returncode} {proc.stderr.strip()[:400]}")
    return result


def process_list(container: str) -> list[str]:
    proc = _proc_run(
        container,
        'pattern="$1"; '
        'for d in /proc/[0-9]*; do '
        'cmd=$(tr "\\0" " " < "$d/cmdline" 2>/dev/null) || continue; '
        'case "$cmd" in *gzdoom*|/doom*|*woof*|*gamepad_tester*|*retroarch*) '
        'echo "${d#/proc/} $cmd";; esac; done',
        'x',
    )
    return [ln for ln in proc.stdout.splitlines() if ln.strip()]


def resolve_ids(page, args) -> tuple[str, str]:
    if args.host_id and args.app_id:
        return args.host_id, args.app_id
    hosts = parse_first_json(page.evaluate(
        "() => fetch('/api/hosts', {credentials:'same-origin'}).then(r => r.text())"))
    if isinstance(hosts, dict) and "hosts" in hosts:
        hosts = hosts["hosts"]
    if not isinstance(hosts, list) or not hosts:
        raise RuntimeError(f"unexpected /api/hosts schema: {type(hosts).__name__}")
    host_id = str(hosts[0]["host_id"])
    apps = parse_first_json(page.evaluate(
        f"() => fetch('/api/apps?host_id={host_id}', {{credentials:'same-origin'}})"
        ".then(r => r.text())"))
    if isinstance(apps, dict) and "apps" in apps:
        apps = apps["apps"]
    if not isinstance(apps, list) or not apps:
        raise RuntimeError(f"unexpected /api/apps schema: {type(apps).__name__}")
    app_id = str(apps[0]["app_id"])
    return host_id, app_id


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--game", required=True, choices=sorted(GAMES))
    ap.add_argument("--creds", default=str(DEFAULT_CRED))
    ap.add_argument("--out", default="/tmp/aio-menu-out")
    ap.add_argument("--container", default=None)
    ap.add_argument("--mws", default="http://127.0.0.1:8080",
                    help="AIO MWS base URL (HTTP; default internal/published 8080)")
    ap.add_argument("--ca", default=None,
                    help="AIO demo public certificate (default: /tmp/aio-crt.pem)")
    ap.add_argument("--index", type=int, default=None,
                    help="legacy Games-submenu 0-based item index")
    ap.add_argument("--parent", default=None,
                    help="real generated-menu parent submenu label (e.g. Games/Graphics)")
    ap.add_argument("--parent-index", type=int, default=None,
                    help="root index of --parent")
    ap.add_argument("--item-index", type=int, default=None,
                    help="0-based index among the parent's direct item children")
    ap.add_argument("--in-submenu", action="store_true",
                    help="the target is inside a submenu (navigate Right after the parent)")
    ap.add_argument("--quit-return", action="store_true",
                    help="after launch, close non-Woof with Alt+F4 and verify exit/return; "
                         "Woof is reported UNC (no prompt send)")
    ap.add_argument("--host-id", default=None)
    ap.add_argument("--app-id", default=None)
    ap.add_argument("--debug", action="store_true", help="capture per-layer video/menu/process evidence")
    args = ap.parse_args()

    default_k, pattern, default_container = GAMES[args.game]
    if args.item_index is not None:
        k = args.item_index
    elif args.index is not None:
        k = args.index
    else:
        k = default_k
    container = args.container or default_container
    ca = args.ca or "/tmp/aio-crt.pem"
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    from common import load_credentials  # noqa: E402
    user, password = load_credentials(args.creds)
    creds = (user, password)

    before_map = new_pid_map(container, pattern)
    before = set(before_map)
    print(f"before pids: {sorted(before)}")

    browser = launch_browser(ca, headless=True)
    ctx = browser.new_context(viewport={"width": 1920, "height": 1080})
    page = ctx.new_page()
    page.goto(args.mws + "/", timeout=20000)
    ok = login(page, *creds)
    if not ok:
        result = {"game": args.game, "container": container, "pass": False,
                  "error": "MWS login failed", "host_id": args.host_id,
                  "app_id": args.app_id, "quit_return": bool(args.quit_return)}
        (out / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))
        print(json.dumps(result, ensure_ascii=False, indent=2))
        browser.close()
        return 1
    host_id, app_id = resolve_ids(page, args)
    (out / "host-app").write_text(f"{host_id} {app_id}\n")
    url = stream_url(args.mws, host_id, app_id,
                    width=1920, height=1080, fps=60, bitrate_kbps=20000,
                    codec="h264", transport="websocket")
    page.goto(url, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_function(
        "() => { const v=document.querySelector('video');"
        " return v && v.readyState >= 2 && v.videoWidth > 0; }", timeout=30000)
    page.wait_for_timeout(3000)

    # Normal physical keyboard mode with #input focused before menu keys.
    keyboard_setup = {}
    try:
        keyboard_setup = stream._enable_physical_keyboard(page)
        focus = stream._input_focus_ready(page)
        keyboard_setup["input_focus"] = focus
        if not (focus.get("input_focused") or focus.get("native_focused")):
            raise RuntimeError(f"#input not focused after physical keyboard setup: {focus}")
    except Exception as exc:  # noqa: BLE001
        keyboard_setup = {"error": f"{type(exc).__name__}: {exc}"[:600]}

    # Real mouse lock (MWS sidebar + trusted Lock Mouse click), using the
    # focused test's helper.  Pointer lock must be engaged before the menu /
    # game launch; lock_ok is part of the pass contract.
    mouse_lock: dict = {}
    try:
        # The keyboard setup above already hides the on-screen keyboard and
        # focuses #input; the module-level helper name changed to the stream
        # helper and is not part of this harness contract.  Only the real
        # sidebar/Lock Mouse click is required here.
        from mws_input_focused_one_cycle_test import ensure_mouse_lock
        mouse_lock["keyboard_hidden"] = bool(
            keyboard_setup.get("physical", {}).get("keyboard", {}).get("hidden", False)
        )
        mouse_lock["lock_ok"] = ensure_mouse_lock(page, mouse_lock)
    except Exception as exc:  # noqa: BLE001
        mouse_lock["error"] = f"{type(exc).__name__}: {exc}"[:600]

    video_state = None
    if args.debug:
        video_state = page.evaluate("""() => { const v=document.querySelector('video');
            return v ? {readyState:v.readyState, paused:v.paused, currentTime:v.currentTime,
                        width:v.videoWidth, height:v.videoHeight} : null; }""")
        print("DEBUG video_ready:", json.dumps(video_state))
        screenshot(page, out / "00_video_ready.png")
    process_before = process_list(container) if args.debug else []
    if args.debug:
        print("DEBUG process_before:", json.dumps(process_before))

    # 1) clean menu state, fixed pointer position
    page.keyboard.press("Escape")
    page.wait_for_timeout(1000)
    page.keyboard.press("Escape")
    page.wait_for_timeout(1000)
    page.mouse.move(*POINTER)
    page.wait_for_timeout(1000)

    # 2) open root menu with the C-A-Space ShowMenu keybind
    page.keyboard.down("Control")
    page.keyboard.down("Alt")
    page.keyboard.press("Space")
    page.keyboard.up("Alt")
    page.keyboard.up("Control")
    page.wait_for_timeout(2000)
    screenshot(page, out / "01_menu_open.png")
    if args.debug:
        screenshot(page, out / "01b_menu_open_confirm.png")

    # 3/4/5) navigate the real parent/item path and execute
    if args.parent is not None or args.parent_index is not None or args.item_index is not None:
        parent = args.parent or "Games"
        pidx = args.parent_index if args.parent_index is not None else 3
        iidx = args.item_index if args.item_index is not None else k
        in_sub = bool(args.in_submenu)
    else:
        parent = "Games"
        pidx = 3
        iidx = k
        in_sub = True
    for _ in range(pidx):
        page.keyboard.press("ArrowDown")
        page.wait_for_timeout(1500)
    if args.debug:
        screenshot(page, out / "02_after_downs.png")
    if in_sub:
        page.keyboard.press("ArrowRight")
        page.wait_for_timeout(2000)
        if args.debug:
            screenshot(page, out / "03_after_right.png")
    for _ in range(iidx):
        page.keyboard.press("ArrowDown")
        page.wait_for_timeout(1500)
    page.keyboard.press("Enter")
    if args.debug:
        screenshot(page, out / "04_after_enter.png")
    page.wait_for_timeout(12000)
    screenshot(page, out / "02_after_launch.png")

    after_map = new_pid_map(container, pattern)
    new = sorted(set(after_map) - before)
    new_pid_args = {pid: after_map[pid] for pid in new}
    process_after = process_list(container) if args.debug else []
    pattern_ok = bool(new) and all(pattern in a for a in new_pid_args.values())
    result = {
        "game": args.game, "container": container, "k": k,
        "parent": parent, "parent_index": pidx, "item_index": iidx,
        "in_submenu": in_sub, "pattern": pattern,
        "new_pids": new, "new_pid_args": new_pid_args,
        "menu_open_shot": str(out / "01_menu_open.png"),
        "after_shot": str(out / "02_after_launch.png"),
        "pass": bool(pattern_ok and mouse_lock.get("lock_ok")),
        "mouse_lock": mouse_lock,
        "quit_return": bool(args.quit_return),
        "keyboard_setup": keyboard_setup,
        "host_id": host_id, "app_id": app_id,
        "exit_info": {"requested": bool(args.quit_return), "mode": None,
                      "exit_pass": None, "post_exit_shot": None, "note": None},
        "debug": bool(args.debug),
        "layers": {
            "video_ready": video_state,
            "menu_open_shot": str(out / "01_menu_open.png"),
            "menu_open_confirm_shot": str(out / "01b_menu_open_confirm.png") if args.debug else None,
            "after_downs_shot": str(out / "02_after_downs.png") if args.debug else None,
            "after_right_shot": str(out / "03_after_right.png") if args.debug else None,
            "after_enter_shot": str(out / "04_after_enter.png") if args.debug else None,
            "after_launch_shot": str(out / "02_after_launch.png"),
            "process_list_before": process_before,
            "process_list_after": process_after,
            "mouse_lock": mouse_lock,
        },
    }

    if args.quit_return:
        if args.game in ("woof", "woof2"):
            result["exit_info"] = {
                "requested": True, "mode": "woof-prompt-UNC", "exit_pass": None,
                "post_exit_shot": None,
                "note": "Woof quit/confirm prompt not established; no send (per review)",
            }
        else:
            # Normal close via Alt+F4; the new PID must disappear.
            page.keyboard.down("Alt")
            page.keyboard.press("F4")
            page.keyboard.up("Alt")
            deadline = time.time() + 15
            gone = False
            remaining: list[str] = []
            while time.time() < deadline:
                after_exit = new_pid_map(container, pattern)
                remaining = sorted(pid for pid in new if pid in after_exit)
                if not remaining:
                    gone = True
                    break
                page.wait_for_timeout(500)
            post_shot = out / "05_after_exit.png"
            screenshot(page, post_shot)
            video_after = page.evaluate("""() => { const v=document.querySelector('video');
                return v ? {readyState:v.readyState, paused:v.paused,
                            currentTime:v.currentTime, width:v.videoWidth,
                            height:v.videoHeight} : null; }""")
            result["exit_info"] = {
                "requested": True, "mode": "alt+f4", "exit_pass": bool(gone),
                "post_exit_shot": str(post_shot), "remaining_new": remaining,
                "video_after_exit": video_after,
                "note": None if gone else "new PIDs remained after Alt+F4",
            }

    (out / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))
    print(json.dumps(result, ensure_ascii=False, indent=2))
    browser.close()
    # The launch pass is the immediate contract; the runner inspects exit_info
    # for the per-game quit/return (including Woof UNC) before counting success.
    return 0 if result["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())