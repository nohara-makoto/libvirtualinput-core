#!/usr/bin/env python3
"""Real-mouse GUI flow for the fresh CPU acceptance (one browser stream).

Sequence (human-like):
  right-click blank desktop -> displayed Labwc root menu -> Graphics submenu ->
  one real graphic (vkcube or glmark2) -> real process/render -> normal exit/
  desktop return -> root menu -> Games submenu -> Woof! Freedoom Phase 1 ->
  launch -> real play (HUD/screen change) -> normal quit/return -> desktop.

All menu coordinates come from observed screenshots (coord files), never fixed
guesses.  A process must exist before any exit/quit; Alt+F4/exit_pass=true is
never used on an empty newPID.  Per-stage JSON and demo screenshots are saved.
"""
from __future__ import annotations

import base64
import json
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402
from common import stream_url  # noqa: E402

MWS_DEFAULT = "http://127.0.0.1:18091"
CONTAINER_DEFAULT = ""

GRAB_FRAME_JS = """() => new Promise((resolve) => {
  const v = document.querySelector('video');
  if (!v || v.readyState < 2 || !v.videoWidth) { resolve(null); return; }
  const c = document.createElement('canvas');
  c.width = v.videoWidth;
  c.height = v.videoHeight;
  const ctx = c.getContext('2d');
  const draw = () => {
    try { ctx.drawImage(v, 0, 0); resolve(c.toDataURL('image/png')); }
    catch (e) { resolve(null); }
  };
  if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(draw);
  else setTimeout(draw, 500);
})"""


def log(msg: str) -> None:
    print(f"[mouse-gui {time.strftime('%H:%M:%S')}] {msg}", flush=True)


def write_status(out: Path, **kw) -> None:
    p = out / "mouse-gui-status.json"
    d = json.loads(p.read_text()) if p.exists() else {}
    d.update(kw)
    p.write_text(json.dumps(d, ensure_ascii=False, indent=2))
    log(f"status: {json.dumps(kw, ensure_ascii=False)[:800]}")


def wait_path(p: Path, deadline: float) -> Path:
    timeout = max(0.0, deadline - time.time())
    if timeout <= 0:
        raise TimeoutError("global deadline reached")
    deadline_abs = time.time() + timeout
    while time.time() < deadline_abs:
        if p.exists() and p.read_text().strip():
            return p
        time.sleep(1)
    raise TimeoutError(str(p))


def coords(path: Path) -> tuple[int, int]:
    return tuple(int(x) for x in path.read_text().replace(",", " ").split()[:2])  # type: ignore[return-value]


def podman_ps(container: str) -> str:
    return subprocess.run(
        ["podman", "exec", container, "sh", "-c",
         "ps -eo pid,args | grep -Ei 'vkcube|glmark2|woof|aio-consumer-run|gamepad_tester' | grep -v grep"],
        capture_output=True, text=True).stdout


def proc_detail(container: str, pid: str) -> dict:
    exe = subprocess.run(["podman", "exec", container, "sh", "-c",
                          f"readlink /proc/{pid}/exe 2>/dev/null"],
                         capture_output=True, text=True).stdout.strip()
    cmd = subprocess.run(["podman", "exec", container, "sh", "-c",
                         f"tr '\\0' ' ' < /proc/{pid}/cmdline 2>/dev/null"],
                        capture_output=True, text=True).stdout.strip()
    return {"pid": pid, "exe": exe, "cmdline": cmd}


def main() -> int:
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default=MWS_DEFAULT)
    ap.add_argument("--container", required=True)
    ap.add_argument("--creds", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--blank-coords", required=True)
    ap.add_argument("--graphics-root-coords", required=True)
    ap.add_argument("--graphics-submenu-coords", required=True)
    ap.add_argument("--games-root-coords", required=True)
    ap.add_argument("--games-submenu-coords", required=True)
    ap.add_argument("--woof-coords", required=True)
    ap.add_argument("--graphic", choices=["vkcube", "glmark2"], default="vkcube")
    ap.add_argument("--host-id", default="2151280640")
    ap.add_argument("--app-id", default="881448767")
    ap.add_argument("--deadline", type=float, default=900)
    args = ap.parse_args()

    global_deadline = time.monotonic() + args.deadline
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    status: dict = {"start_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    write_status(out, **status)

    browser = common.launch_browser(args.ca)
    context = common.new_context(browser)
    page = context.new_page()
    try:
        page.goto(args.mws.rstrip("/") + "/", wait_until="domcontentloaded", timeout=30000)
        username, password = common.load_credentials(args.creds)
        if not common.login(page, username, password, timeout_ms=30000):
            write_status(out, error="login_failed")
            return 1
        page.goto(stream_url(args.mws, args.host_id, args.app_id,
                            width=1920, height=1080, fps=60,
                            bitrate_kbps=20000, codec="h264", transport="websocket"),
                  wait_until="domcontentloaded", timeout=30000)
        page.wait_for_function(
            "() => { const v=document.querySelector('video');"
            " return v && v.readyState >= 2 && v.videoWidth > 0; }", timeout=30000)
        page.wait_for_timeout(3000)
        # pointAndDrag (pinned MWS input.ts L225-273)
        try:
            page.locator("option[value='pointAndDrag']").first.select_option("pointAndDrag", timeout=3000)
        except Exception:
            page.evaluate("""() => { const o=document.querySelector("option[value='pointAndDrag']");
                if(!o) return false; const s=o.closest('select'); if(!s) return false;
                s.value='pointAndDrag'; s.dispatchEvent(new Event('change',{bubbles:true})); return true; }""")
        write_status(out, mouse_mode="pointAndDrag")

        # Capture the decoded remote frame (not the page UI) so observation
        # coordinates are remote-desktop coordinates, and map those to the
        # video's page bounding box before clicking.
        video = page.locator("video").first
        box = None
        for _ in range(30):
            box = video.bounding_box()
            if box:
                break
            page.wait_for_timeout(200)
        dims = page.evaluate("() => { const v=document.querySelector('video');"
                            " return {w:v.videoWidth,h:v.videoHeight}; }")
        if not box or not dims.get("w") or not dims.get("h"):
            raise RuntimeError("video mapping unavailable")
        rw, rh = int(dims["w"]), int(dims["h"])

        def remote_to_page(rx: int, ry: int) -> tuple[float, float]:
            return (box["x"] + rx / rw * box["width"],
                    box["y"] + ry / rh * box["height"])

        def grab(name: str) -> None:
            data = page.evaluate(GRAB_FRAME_JS)
            if isinstance(data, str) and data.startswith("data:"):
                (out / name).write_bytes(base64.b64decode(data.split(",", 1)[1]))
            else:
                page.screenshot(path=str(out / name))

        def click(name: str, path: Path, button: str = "left") -> None:
            # Wait for the observed coordinate file for this exact step (the
            # screenshot is taken before the next coord is requested).  Root-menu
            # openings (blank / games root) need button="right" (labwc Right Press).
            wait_path(path, time.time() + 600)
            rx, ry = coords(path)
            px = box["x"] + rx / rw * box["width"]
            py = box["y"] + ry / rh * box["height"]
            page.mouse.click(px, py, button=button)
            page.wait_for_timeout(2500)
            grab(name)

        # Wake a blank/DPMS screen without clicking (movement only) so the
        # baseline/root-menu evidence is not a black frame.
        page.mouse.move(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
        page.wait_for_timeout(1500)

        # Baseline (static) before any operation.
        grab("00_baseline.png")
        time.sleep(1.0)
        grab("01_baseline2.png")

        # Real blank right-click -> root menu -> Graphics -> one graphic.
        click("02_menu_open.png", Path(args.blank_coords), button="right")
        click("03_graphics_submenu.png", Path(args.graphics_root_coords))
        click("04_graphic_launched.png", Path(args.graphics_submenu_coords))

        def graphic_snapshot():
            ps = podman_ps(args.container)
            ids = []
            for line in ps.splitlines():
                parts = line.strip().split(None, 1)
                if len(parts) == 2 and (args.graphic in parts[1] or "woof" in parts[1]
                                        or "aio-consumer-run" in parts[1]):
                    ids.append(parts[0])
            return ps, ids

        ps, pids = graphic_snapshot()
        if not pids:
            # One verified re-click of the same item: the first click can be
            # lost while the flyout menu animates.  The same observed
            # coordinate is reused and the process is re-checked (not blind).
            page.mouse.click(*remote_to_page(*coords(Path(args.graphics_submenu_coords))))
            page.wait_for_timeout(1500)
        deadline = time.time() + 15
        while time.time() < deadline and not pids:
            page.wait_for_timeout(1000)
            ps, pids = graphic_snapshot()
        write_status(out, process_list=(ps or "").splitlines())
        grab("05_graphic_drawing.png")
        details = [proc_detail(args.container, p) for p in pids]
        write_status(out, graphic_processes=details)
        if not details:
            write_status(out, error="no_graphic_process",
                        note="re-click attempted; no Alt+F4/exit_pass=true")
            return 2

        # Normal exit/return only after the process/drawing is confirmed.
        page.keyboard.press("Alt+F4")
        deadline = time.time() + 15
        gone = False
        while time.time() < deadline:
            if not podman_ps(args.container).strip():
                gone = True
                break
            page.wait_for_timeout(500)
        page.wait_for_timeout(2000)
        grab("06_after_graphic_exit.png")
        write_status(out, graphic_exit_mode="alt+f4", graphic_exit_pass=bool(gone),
                    remaining_process_list=podman_ps(args.container).splitlines())
        if not gone:
            write_status(out, error="graphic_process_stuck", note="no repeat/restart")
            return 3

        # Woof! Freedoom Phase 1: root menu -> Games -> Phase 1 -> launch/play.
        # Wake again after the graphic exit so the Games root menu is not black.
        page.mouse.move(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
        page.wait_for_timeout(1500)
        click("07_games_root.png", Path(args.games_root_coords), button="right")
        click("08_games_submenu.png", Path(args.games_submenu_coords))
        click("09_woof_launched.png", Path(args.woof_coords))
        page.wait_for_timeout(6000)
        grab("10_woof_playing.png")
        ps2 = podman_ps(args.container)
        write_status(out, woof_process_list=ps2.splitlines())
        pids2 = []
        for line in ps2.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2 and ("woof" in parts[1] or "aio-consumer-run" in parts[1]):
                pids2.append(parts[0])
        details2 = [proc_detail(args.container, p) for p in pids2]
        write_status(out, woof_processes=details2)
        if not details2:
            write_status(out, error="no_woof_process")
            return 4
        # Normal quit/return (Woof may prompt; do not force/kill).
        page.keyboard.press("Alt+F4")
        deadline = time.time() + 15
        gone2 = False
        while time.time() < deadline:
            if not podman_ps(args.container).strip():
                gone2 = True
                break
            page.wait_for_timeout(500)
        page.wait_for_timeout(2000)
        grab("11_after_woof_exit.png")
        write_status(out, woof_exit_mode="alt+f4", woof_exit_pass=bool(gone2),
                    remaining_process_list=podman_ps(args.container).splitlines())
        write_status(out, done_utc=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                    ok=bool(gone and gone2))
        return 0 if (gone and gone2) else 5
    finally:
        try:
            page.close()
        except Exception:
            pass
        try:
            context.close()
        except Exception:
            pass
        try:
            browser.close()
        except Exception:
            pass


if __name__ == "__main__":
    raise SystemExit(main())