#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""One input-focused cycle for the AIO on-screen keyboard.

Static known targets are launched by the runner as local test prep (not input
PASS): a terminal running ``read line; printf ... > /tmp/lvi-token.txt`` for
the keyboard phase, and a static terminal for the mouse phase.  This test
drives the real browser stream path:

* keyboard: click the known terminal window, type one short alphanumeric token
  + Enter, and require the exact pre-prepared file content (pre-input/no-token
  control is the absent/empty file before typing).
* mouse: decoded video frames (canvas drawImage) before/after a blank-area
  drag (negative control) and a title-bar drag on the known static terminal
  (positive control).  PASS requires a large positive frame delta and a
  negative control that is clearly smaller; page screenshots/page-diff
  thresholds are deliberately not used.

The P23 observer is reused for a sanitized keyboard-send boundary; it never
records key values, cookies, or full payloads.  One cycle only: the runner
enforces a one-attempt marker and does not retry.
"""
from __future__ import annotations

import argparse
import base64
import io
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402
import stream  # noqa: E402
from PIL import Image, ImageChops, ImageStat  # noqa: E402

OBSERVER_JS = Path(__file__).with_name("mws_input_observer_init.js")
KEY_PROBE_JS = Path(__file__).with_name("mws_input_key_probe.js")
KEY_EVENT_PROBE_JS = Path(__file__).with_name("mws_input_key_event_probe.js")


def stream_url(base: str, host_id: str, app_id: str) -> str:
    base = base.rstrip("/")
    return (f"{base}/stream.html?hostId={host_id}&appId={app_id}"
            f"&dataTransport=websocket&videoSize=custom"
            f"&videoSizeCustom.width=1280&videoSizeCustom.height=720"
            f"&fps=60&bitrate=10000&videoCodec=h264")


def read_file(main: str, path: str) -> dict:
    try:
        p = subprocess.run(["podman", "exec", main, "cat", path],
                          capture_output=True, text=True, timeout=10, check=False)
        return {"exists": p.returncode == 0, "content": p.stdout,
                "error": "" if p.returncode == 0 else p.stderr[:300]}
    except Exception as exc:
        return {"exists": False, "content": "", "error": str(exc)[:300]}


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


def grab_frame(page) -> str | None:
    try:
        data = page.evaluate(GRAB_FRAME_JS)
        return data if isinstance(data, str) and data.startswith("data:") else None
    except Exception:
        return None


def diff_b64(a: str | None, b: str | None) -> dict:
    if not a or not b:
        return {"available": False, "reason": "frame unavailable"}
    try:
        ia = Image.open(io.BytesIO(base64.b64decode(a.split(",", 1)[1]))).convert("RGB")
        ib = Image.open(io.BytesIO(base64.b64decode(b.split(",", 1)[1]))).convert("RGB")
        if ia.size != ib.size:
            ib = ib.resize(ia.size)
        d = ImageChops.difference(ia, ib)
        s = ImageStat.Stat(d)
        return {"available": True, "mean": round(sum(s.mean) / 3, 3),
                "rms": round((sum(x * x for x in s.rms) / 3) ** 0.5, 3),
                "size": list(ia.size)}
    except Exception as exc:
        return {"available": False, "error": str(exc)[:300]}


def map_video(page, vx: float, vy: float) -> list[float]:
    return page.evaluate("""([vx, vy]) => {
        const v = document.querySelector('video');
        const r = v.getBoundingClientRect();
        return [r.left + (vx / v.videoWidth) * r.width,
                r.top + (vy / v.videoHeight) * r.height];
    }""", [vx, vy])


def video_stamp(page) -> dict:
    try:
        return page.evaluate("() => { const v = document.querySelector('video');"
                            " return {ct: v ? v.currentTime : null,"
                            " rvf: (window.__p22 || {}).rvfFrames || 0,"
                            " rs: v ? v.readyState : null,"
                            " paused: v ? v.paused : null}; }")
    except Exception:
        return {}


KEY_WIN = (80, 80, 640, 360)       # runner static target VINPUT_KEY
MOUSE_WIN = (700, 150, 480, 240)   # runner static target VINPUT_MOUSE; labwc rule MoveTo y=150


def remote_resolution(main: str) -> dict:
    """Read the Wayland resolution logged by the diagnosis container.

    The static windows are positioned in the remote desktop coordinate space;
    the MWS video is 1280x720.  This makes the coordinate mapping explicit
    instead of assuming 1:1.  It only reads a log; the container is unchanged.
    """
    try:
        p = subprocess.run(
            ["podman", "exec", main, "sh", "-c",
             "grep 'Resolution:' /data/sunshine/rootful.log 2>/dev/null | tail -1"],
            capture_output=True, text=True, timeout=15, check=False)
        m = re.search(r"Resolution:\s*(\d+)x(\d+)", p.stdout)
        if m:
            return {"width": int(m.group(1)), "height": int(m.group(2)),
                    "source": "sunshine rootful.log Resolution:"}
    except Exception as exc:  # noqa: BLE001
        pass
    return {"width": None, "height": None, "source": "unavailable"}


def _video_size(page) -> dict:
    return page.evaluate("() => { const v = document.querySelector('video');"
                        " return {w: v ? v.videoWidth : 0, h: v ? v.videoHeight : 0}; }")


def remote_to_video(page, rx: float, ry: float,
                    remote_w: int | None, remote_h: int | None) -> tuple[float, float]:
    """Map a remote-desktop point to MWS video pixels (scale from the log)."""
    v = _video_size(page)
    if not v.get("w") or not v.get("h"):
        raise stream.HarnessError("video size unavailable for coordinate mapping")
    if not remote_w or not remote_h:
        # Do not silently invent a scale: use 1:1 only when the remote size is
        # unknown, and let the caller record that the scale is not verified.
        return float(rx), float(ry)
    return (rx * v["w"] / remote_w, ry * v["h"] / remote_h)


def map_remote_point(page, rx: float, ry: float,
                    remote_w: int | None, remote_h: int | None) -> tuple[float, float]:
    vx, vy = remote_to_video(page, rx, ry, remote_w, remote_h)
    return map_video(page, vx, vy)


def _observer_summary(page) -> dict:
    """Transport-only summary: counts/types/sizes, never key values/payload."""
    try:
        snap = page.evaluate("() => window.__vinputObserverSnapshot"
                            " ? window.__vinputObserverSnapshot() : null")
        if not snap:
            return {"available": False}
        sends = snap.get("sends") or []
        kinds = sorted({(s.get("transport"), s.get("type")) for s in sends})
        return {"available": True, "count": len(sends), "kinds": kinds,
                "last": sends[-3:] if sends else []}
    except Exception as exc:  # noqa: BLE001
        return {"available": False, "error": str(exc)[:300]}


def _sidebar_visible(page) -> bool:
    try:
        return bool(page.evaluate("() => { const s = document.querySelector('#sidebar-root');"
                                 " return !!(s && s.classList.contains('sidebar-show')); }"))
    except Exception:
        return False


def _click_sidebar_toggle(page) -> bool:
    loc = page.locator("#sidebar-button").first
    if not loc.count():
        return False
    try:
        loc.click(timeout=3000)
        return True
    except Exception:
        b = loc.bounding_box()
        if b:
            page.mouse.click(b["x"] + b["width"] / 2, b["y"] + b["height"] / 2)
            return True
    return False


def _lock_button_box(page):
    loc = page.get_by_role("button", name="Lock Mouse")
    if not loc.count():
        return None
    try:
        loc.first.scroll_into_view_if_needed(timeout=2000)
    except Exception:
        pass
    return loc.first.bounding_box()


def ensure_mouse_lock(page, mouse_result: dict) -> bool:
    """Open the MWS sidebar and trusted-click Lock Mouse.

    Moonlight Web's Lock Mouse button lives in the left sidebar, which starts
    translated off-screen (translateX(-100%)).  A DOM .click() has no user
    activation, so requestPointerLock() is rejected and synthetic mouse events
    are not forwarded.  Use the real sidebar toggle and a trusted mouse click,
    then verify document.pointerLockElement === #input.  The sidebar may hide
    itself after locking; the input layer/pointer lock remains active.
    """
    mouse_result["lock_clicked"] = False
    mouse_result["pointer_lock"] = False
    for attempt in range(2):
        if not _sidebar_visible(page):
            if not _click_sidebar_toggle(page):
                mouse_result["lock_error"] = "sidebar toggle not found"
                return False
            page.wait_for_timeout(1200)
        box = _lock_button_box(page)
        if (not box or box["x"] < 0 or box["y"] < 0
                or box["x"] + box["width"] > 1280 or box["y"] + box["height"] > 900):
            # The sidebar may have closed (or started hidden); toggle again.
            if attempt == 0:
                _click_sidebar_toggle(page)
                page.wait_for_timeout(1200)
                box = _lock_button_box(page)
        if not box:
            mouse_result["lock_error"] = "Lock Mouse button not visible"
            return False
        mouse_result["lock_box"] = {"x": box["x"], "y": box["y"],
                                   "width": box["width"], "height": box["height"]}
        # Trusted click (CDP input) provides the user activation required by
        # requestPointerLock(); a DOM .click() does not.
        page.mouse.click(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
        mouse_result["lock_clicked"] = "mouse"
        page.wait_for_timeout(1500)
        locked = page.evaluate("() => { const i = document.getElementById('input');"
                              " return !!(document.pointerLockElement && document.pointerLockElement === i); }")
        mouse_result["pointer_lock"] = bool(locked)
        if locked:
            return True
        # Fallback: focus the video/input, reopen the sidebar if it closed, and
        # click Lock Mouse once more.  Do not retry blindly forever.
        try:
            page.mouse.click(640, 450)
            page.wait_for_timeout(500)
        except Exception:
            pass
        if not _sidebar_visible(page):
            _click_sidebar_toggle(page)
            page.wait_for_timeout(1200)
        box = _lock_button_box(page)
        if box:
            page.mouse.click(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
            mouse_result["lock_clicked"] = "mouse-retry"
            page.wait_for_timeout(1500)
            locked = page.evaluate("() => { const i = document.getElementById('input');"
                                  " return !!(document.pointerLockElement && document.pointerLockElement === i); }")
            mouse_result["pointer_lock"] = bool(locked)
            if locked:
                return True
    mouse_result["lock_error"] = "pointer lock not engaged after attempts"
    return False


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default="http://127.0.0.1:18080")
    ap.add_argument("--host-id", required=True)
    ap.add_argument("--app-id", required=True)
    ap.add_argument("--main", required=True)
    ap.add_argument("--ca", required=True)
    ap.add_argument("--out", default="/tmp/lvi/mws-input-focused")
    ap.add_argument("--token-file", default="/tmp/lvi-token.txt")
    ap.add_argument("--wait-ms", type=int, default=5000)
    ap.add_argument("--phases", default="keyboard,mouse",
                    help="comma-separated subset: keyboard,mouse (default both)")
    args = ap.parse_args()
    phases = [p.strip() for p in args.phases.split(",") if p.strip()]
    if not phases or any(p not in ("keyboard", "mouse") for p in phases):
        print(json.dumps({"error": f"invalid --phases: {args.phases}",
                         "phases": phases}, ensure_ascii=False))
        return 64

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    result: dict = {
        "suite": "onscreen-keyboard",
        "mws": args.mws,
        "host_id": args.host_id,
        "app_id": args.app_id,
        "main": args.main,
        "token_file": args.token_file,
        "mouse_mode": {},
        "keyboard": {},
        "mouse": {},
        "phases": phases,
        "video": None,
    }

    browser = common.launch_browser(args.ca)
    context = common.new_context(browser)
    page = context.new_page()
    page.add_init_script(common.COUNTERS_INIT)
    page.add_init_script(OBSERVER_JS.read_text(encoding="utf-8"))
    # Separate DOM key-contract probe (real mousedown/up/click + source listener
    # counts).  The transport observer remains transport-only.
    page.add_init_script(KEY_PROBE_JS.read_text(encoding="utf-8"))
    # The source dispatches KeyboardEvent objects directly to its listeners;
    # this wrapping constructor (delegating, statics/prototype preserved)
    # counts those constructions.  No key values are stored.
    page.add_init_script(KEY_EVENT_PROBE_JS.read_text(encoding="utf-8"))
    try:
        page.goto(args.mws.rstrip("/") + "/", wait_until="domcontentloaded", timeout=30000)
        if not common.login(page, "demo", "demo", timeout_ms=30000):
            result["error"] = "MWS login failed"
            print(json.dumps(result, ensure_ascii=False))
            return 2
        page.goto(stream_url(args.mws, args.host_id, args.app_id),
                  wait_until="domcontentloaded", timeout=30000)
        try:
            page.wait_for_function(
                "() => { const v = document.querySelector('video');"
                " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                timeout=30000)
        except Exception:
            pass
        try:
            page.wait_for_function("() => (window.__p22?.rvfFrames || 0) > 5", timeout=30000)
        except Exception:
            pass
        page.wait_for_timeout(2000)
        snap = common.snapshot(page)
        result["video"] = snap.get("video")
        result["rvf_frames"] = (snap.get("rvf") or {}).get("frames")
        if not result.get("video") or not result["video"].get("w"):
            result["error"] = "stream video not available"
            print(json.dumps(result, ensure_ascii=False))
            return 2

        # Preflight: keyboard implementation/sidebar/toggle and the remote
        # coordinate scale.  The keyboard is enabled but NOT hidden here; the
        # physical helper is a distinct operation.  No blind retry: a failure
        # is recorded at its first boundary.
        result["remote_resolution"] = remote_resolution(args.main)
        remote_w = result["remote_resolution"]["width"]
        remote_h = result["remote_resolution"]["height"]
        result["token_pre"] = read_file(args.main, args.token_file)
        keyboard_ev: dict = {}
        key_clicks: list[dict] = []
        keyboard_ok = False
        token: str | None = None
        try:
            keyboard_ev = stream._show_on_screen_keyboard(page)
            page.wait_for_timeout(500)
            # Known terminal A center (runner launcher geometry), scaled to
            # the video by the remote resolution logged by Sunshine.
            kcx = KEY_WIN[0] + KEY_WIN[2] / 2
            kcy = KEY_WIN[1] + KEY_WIN[3] / 2
            kx_v, ky_v = remote_to_video(page, kcx, kcy, remote_w, remote_h)
            ax, ay = map_video(page, kx_v, ky_v)
            result["keyboard"]["target_window"] = {
                "name": "VINPUT_KEY",
                "remote_rect": {"x": KEY_WIN[0], "y": KEY_WIN[1],
                                "width": KEY_WIN[2], "height": KEY_WIN[3]},
                "remote_center": [kcx, kcy],
                "video_center": [kx_v, ky_v],
                "screen_center": [ax, ay],
                "coordinate_scale": {
                    "video_w": result["video"]["w"], "video_h": result["video"]["h"],
                    "remote_w": remote_w, "remote_h": remote_h,
                    "source": result["remote_resolution"]["source"],
                },
            }
            page.mouse.click(ax, ay)  # real click to focus the static terminal
            page.wait_for_timeout(700)
            # The source on-screen keys are uppercase (simulated_keyboard.ts
            # displayName "A"/"L"/...), but the observed "A" click sends
            # lowercase "a".  Expect a lowercase lvi+hex token and look up
            # the uppercase on-screen key for each letter, with no Shift/CapsLock.
            token = "lvi" + os.urandom(3).hex()
            pre = result.get("token_pre") or {}
            pre_ok = (not pre.get("exists")) or (pre.get("content", "") == "")
            if not pre_ok:
                raise AssertionError("pre-token not fresh (absent/empty required)")
            for ch in token:
                lookup = ch.upper() if ch.isalpha() else ch
                key_clicks.append(stream._click_key_real(page, lookup, lookup))
            key_clicks.append(stream._click_key_real(page, "ENTER", "ENTER"))
            page.wait_for_timeout(max(3000, args.wait_ms))
            result["token_post"] = read_file(args.main, args.token_file)
            post = result["token_post"].get("content", "")
            result["token_match"] = bool(
                result["token_post"].get("exists") and post == token + "\n")
            result["keyboard"]["pre_ok"] = pre_ok
            result["keyboard"]["key_lookup"] = "uppercase"
            result["keyboard"]["token_case"] = "lowercase"
            result["keyboard"]["shift_used"] = False
            keyboard_ok = result["token_match"]
            result["keyboard"] = {
                "token": token,
                "token_pre": result["token_pre"],
                "token_post": result["token_post"],
                "token_match": result["token_match"],
                "key_clicks": key_clicks,
                "keyboard_setup": keyboard_ev,
                "observer_sends": _observer_summary(page),
            }
        except Exception as exc:  # noqa: BLE001
            result["keyboard"] = {
                "error": f"{type(exc).__name__}: {exc}"[:600],
                "token_pre": result.get("token_pre"),
                "token_post": result.get("token_post"),
                "token_match": result.get("token_match", False),
                "key_clicks": key_clicks,
                "keyboard_setup": keyboard_ev,
                "observer_sends": _observer_summary(page),
            }
        # DOM key-contract evidence: real mousedown/up/click on each clicked
        # key and the source listeners the simulated keyboard attached.  This
        # separates a UI/click problem from the input/transport boundary.
        probe = page.evaluate("() => window.__vinputKeyProbeSnapshot"
                             " ? window.__vinputKeyProbeSnapshot() : null")
        dom_events = (probe or {}).get("events") or []
        listener_counts = (probe or {}).get("listenerCounts") or {}
        clicked_labels = list(dict.fromkeys(
            c.get("label") for c in key_clicks if isinstance(c, dict) and c.get("label")))
        missing_listener = []
        missing_phase = []
        for label in clicked_labels:
            lc = listener_counts.get(label) or {}
            if any(lc.get(k, 0) < 1 for k in ("mousedown", "mouseup")):
                missing_listener.append(label)
            if not any(e.get("label") == label and e.get("type") in
                       ("mousedown", "mouseup", "click") for e in dom_events):
                missing_phase.append(label)
        result.setdefault("keyboard", {})
        result["keyboard"]["key_dom_events"] = dom_events[-80:]
        result["keyboard"]["key_listener_counts"] = listener_counts
        result["keyboard"]["dom_contract_ok"] = not missing_listener and not missing_phase
        result["keyboard"]["dom_contract_missing"] = sorted(
            set(missing_listener) | set(missing_phase))
        key_events_probe = page.evaluate("() => window.__vinputKeyEventProbeSnapshot"
                                        " ? window.__vinputKeyEventProbeSnapshot() : null")
        result["keyboard"]["key_event_constructions"] = key_events_probe
        result.setdefault("token_post", read_file(args.main, args.token_file))
        result["token_match"] = bool(result.get("token_match"))

        # Mouse: decoded frames, blank-area negative control then a title-bar
        # drag on the known static terminal.  Runs only after the keyboard
        # phase matched (one input at a time; no blind retry).
        mouse_ok = False
        result["mouse"] = {}
        if "mouse" in phases:
            if not keyboard_ok:
                result["mouse"] = {
                    "skipped": True,
                    "reason": "keyboard phase did not match; one input at a time "
                            "(no blind retry)",
                }
            else:
                try:
                    # The UI exposes Point and Drag as an <option
                    # value="pointAndDrag"> inside a <select>, not a clickable
                    # text label.  Select it (with an evaluate fallback).
                    mode = {"control_found": False, "method": None, "value": None}
                    try:
                        opt = page.locator("option[value='pointAndDrag']").first
                        if opt.count():
                            sel = opt.locator("xpath=ancestor::select[1]")
                            if sel.count():
                                try:
                                    sel.select_option("pointAndDrag", timeout=3000)
                                    mode = {"control_found": True,
                                            "method": "select_option",
                                            "value": "pointAndDrag"}
                                except Exception:
                                    ok = page.evaluate("""() => {
                                        const o = document.querySelector("option[value='pointAndDrag']");
                                        if (!o) return false;
                                        const s = o.closest('select');
                                        if (!s) return false;
                                        s.value = 'pointAndDrag';
                                        s.dispatchEvent(new Event('change', {bubbles: true}));
                                        return true;
                                    }""")
                                    mode = {"control_found": bool(ok),
                                            "method": "evaluate",
                                            "value": "pointAndDrag" if ok else None}
                            else:
                                mode = {"control_found": False,
                                        "error": "option has no select ancestor"}
                        else:
                            mode = {"control_found": False}
                    except Exception as exc:  # noqa: BLE001
                        mode = {"control_found": False, "error": str(exc)[:300]}
                    result["mouse_mode"] = mode

                    # Hide the on-screen keyboard before locking (the sidebar/keyboard
                    # hide control is reliable while the input panel is in its
                    # normal state); Lock Mouse then engages pointer lock and
                    # the sidebar may auto-hide, but the keyboard stays hidden.
                    result["mouse"]["keyboard_hidden"] = stream._hide_on_screen_keyboard(
                        page, focus_video=False)
                    page.wait_for_timeout(500)
                    result["mouse"]["lock_ok"] = ensure_mouse_lock(
                        page, result["mouse"])
                    page.wait_for_timeout(1000)
                    if not result["mouse"].get("keyboard_hidden"):
                        result["mouse"]["keyboard_hidden"] = stream._hide_on_screen_keyboard(
                            page, focus_video=False)
                    page.wait_for_timeout(500)
                    if not result["mouse"].get("keyboard_hidden"):
                        raise RuntimeError(
                            "keyboard still visible after source hide control: "
                            + repr(result["mouse"].get("keyboard_setup")))

                    # Wait for a live video stamp first so a frozen stream is
                    # not mistaken for a mouse result.
                    live = video_stamp(page)
                    for _ in range(50):
                        cur = video_stamp(page)
                        if cur.get("ct") != live.get("ct") or cur.get("rvf") != live.get("rvf"):
                            break
                        page.wait_for_timeout(100)
                    before_stamp = video_stamp(page)
                    before = grab_frame(page)

                    # Negative control: blank lower-left area (below VINPUT_KEY
                    # and left of VINPUT_MOUSE at the launcher geometry).
                    n1 = map_remote_point(page, 100, 600, remote_w, remote_h)
                    n2 = map_remote_point(page, 200, 650, remote_w, remote_h)
                    page.mouse.move(*n1)
                    page.mouse.down()
                    page.mouse.move(*n2, steps=8)
                    page.mouse.up()
                    page.wait_for_timeout(1500)
                    neg_stamp = video_stamp(page)
                    neg = grab_frame(page)

                    # Positive: title-bar drag on VINPUT_MOUSE.  Start 80px
                    # right / 12px down from its top-left (inside the title
                    # bar), end inside the window.
                    bx, by, bw, bh = MOUSE_WIN
                    p1 = map_remote_point(page, bx + 80, by + 12, remote_w, remote_h)
                    p2 = map_remote_point(page, bx + 280, by + 110, remote_w, remote_h)
                    page.mouse.move(*p1)
                    page.mouse.down()
                    page.mouse.move(*p2, steps=16)
                    page.mouse.up()
                    page.wait_for_timeout(2000)
                    pos_stamp = video_stamp(page)
                    pos = grab_frame(page)

                    result["mouse"] = {
                        "keyboard_hidden": result["mouse"].get("keyboard_hidden"),
                        "lock_ok": result["mouse"].get("lock_ok"),
                        "lock_clicked": result["mouse"].get("lock_clicked"),
                        "pointer_lock": result["mouse"].get("pointer_lock"),
                        "lock_box": result["mouse"].get("lock_box"),
                        "lock_error": result["mouse"].get("lock_error"),
                        "mouse_mode": mode,
                        "windows": {
                            "VINPUT_KEY": {"remote_rect": {
                                "x": KEY_WIN[0], "y": KEY_WIN[1],
                                "width": KEY_WIN[2], "height": KEY_WIN[3]}},
                            "VINPUT_MOUSE": {"remote_rect": {
                                "x": bx, "y": by, "width": bw, "height": bh}},
                        },
                        "remote_resolution": result["remote_resolution"],
                        "coords": {"negative": [list(n1), list(n2)],
                                   "positive": [list(p1), list(p2)]},
                        "video_stamps": {"live": live, "before": before_stamp,
                                         "negative": neg_stamp, "positive": pos_stamp},
                        "negative_diff": diff_b64(before, neg),
                        "positive_diff": diff_b64(before, pos),
                    }
                    neg_mean = (result["mouse"]["negative_diff"] or {}).get("mean")
                    pos_mean = (result["mouse"]["positive_diff"] or {}).get("mean")
                    stamps = result["mouse"].get("video_stamps") or {}
                    stamp_values = [stamps.get(k) for k in
                                    ("live", "before", "negative", "positive")]
                    frozen = (len({json.dumps(x, sort_keys=True, default=str)
                                   for x in stamp_values}) == 1
                              and pos_mean == 0 and neg_mean == 0)
                    result["mouse"]["frozen"] = bool(frozen)
                    mouse_ok = bool(neg_mean is not None and pos_mean is not None
                                   and pos_mean > 5.0 and pos_mean > neg_mean + 5.0)
                except Exception as exc:  # noqa: BLE001
                    result["mouse"] = {
                        "error": f"{type(exc).__name__}: {exc}"[:600],
                        "criteria": {},
                    }

        result["mouse"]["criteria"] = {
            "positive_gt_5": bool((result["mouse"].get("positive_diff") or {})
                                  .get("mean") is not None
                                  and (result["mouse"]["positive_diff"] or {}).get("mean") > 5.0),
            "positive_gt_negative_plus_5": bool(
                (result["mouse"].get("negative_diff") or {}).get("mean") is not None
                and (result["mouse"].get("positive_diff") or {}).get("mean") is not None
                and (result["mouse"]["positive_diff"] or {}).get("mean")
                > (result["mouse"]["negative_diff"] or {}).get("mean") + 5.0),
            "negative_mean": (result["mouse"].get("negative_diff") or {}).get("mean"),
            "positive_mean": (result["mouse"].get("positive_diff") or {}).get("mean"),
        }

        if "keyboard" in phases and "mouse" in phases:
            if keyboard_ok and mouse_ok:
                result["verdict"] = "PASS"
                result["reason"] = ("keyboard exact token match; mouse positive window "
                                    "drag frame delta exceeds blank-area negative control")
            elif not keyboard_ok:
                result["verdict"] = "BLOCKED"
                result["reason"] = ("keyboard token file did not match exactly; first "
                                    "boundary recorded in keyboard/key_clicks/setup "
                                    "(no blind retry)")
            else:
                result["verdict"] = "FAIL"
                result["reason"] = ("keyboard token matched but mouse positive frame "
                                    "delta did not exceed the blank-area negative control")
        elif "keyboard" in phases:
            if keyboard_ok:
                result["verdict"] = "PASS"
                result["reason"] = "keyboard exact token match (keyboard-only bounded diagnosis)"
            else:
                result["verdict"] = "BLOCKED"
                result["reason"] = ("keyboard token file did not match exactly; first "
                                    "boundary recorded in keyboard/key_clicks/setup "
                                    "(no blind retry)")
        else:  # mouse only
            if mouse_ok:
                result["verdict"] = "PASS"
                result["reason"] = ("mouse positive window drag frame delta exceeds "
                                    "blank-area negative control (mouse-only)")
            else:
                result["verdict"] = "FAIL"
                result["reason"] = ("mouse positive frame delta did not exceed the "
                                    "blank-area negative control")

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

    (out / "mws_input_focused.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0 if result.get("verdict") == "PASS" else 2


if __name__ == "__main__":
    raise SystemExit(main())