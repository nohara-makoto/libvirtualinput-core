#!/usr/bin/env python3
"""P22 Playwright real-streaming test (MWS web UI, WebSocket-only).

Config (JSON, external) provides base_url/host/app and per-case resolution,
FPS, bitrate, codec, transport, duration, dynamic commands and reconnect
settings. Credentials come from an external file. Logs, screenshots and a JSON
result are written to the output directory. No credentials/cookies are saved.

Run:
  python tests/playwright/stream.py --config tests/playwright/config.example.json \
      [--creds PATH] [--out DIR] [--headed]
"""
from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import (  # noqa: E402
    DEFAULT_CA, DEFAULT_CRED, DEFAULT_RESULTS, COUNTERS_INIT, attach_diagnostics, audio_decode_probe,
    collect, launch_browser, load_credentials, login, new_context, save_json, screenshot,
    snapshot,
)

try:  # optional pixel-diff helper for dynamic-content screenshots
    from PIL import Image, ImageChops, ImageStat
    HAVE_PIL = True
except Exception:  # noqa: BLE001
    HAVE_PIL = False


def container_stats(container: str) -> dict[str, Any]:
    try:
        out = subprocess.run(
            ["podman", "stats", "--no-stream", "--format", "{{.CPUPerc}}\t{{.MemUsage}}\t{{.PIDs}}", container],
            capture_output=True, text=True, timeout=15, check=False,
        )
        parts = out.stdout.strip().split("\t")
        return {"container": container, "cpu_percent": parts[0] if parts else None,
                "mem": parts[1] if len(parts) > 1 else None, "pids": parts[2] if len(parts) > 2 else None}
    except Exception as exc:  # noqa: BLE001
        return {"container": container, "error": str(exc)[:300]}


def chromium_cpu() -> dict[str, Any]:
    try:
        out = subprocess.run(["ps", "-eo", "pcpu,rss,comm", "--sort=-pcpu"], capture_output=True,
                             text=True, timeout=10, check=False)
        procs = [ln.split(None, 2) for ln in out.stdout.splitlines()[1:] if "chrom" in ln.lower()]
        return {"chromium_procs": procs[:10]}
    except Exception as exc:  # noqa: BLE001
        return {"error": str(exc)[:300]}


def sunshine_encoder(container: str) -> dict[str, str]:
    try:
        out = subprocess.run(
            ["podman", "exec", container, "sh", "-c",
             "grep -m1 -E 'Found (H.264|HEVC) encoder|encoder =' /tmp/state/sunshine.log 2>/dev/null | tail -2"],
            capture_output=True, text=True, timeout=15, check=False,
        )
        return {"container": container, "log": out.stdout.strip()[:1000]}
    except Exception as exc:  # noqa: BLE001
        return {"container": container, "error": str(exc)[:300]}


def pixel_diff(a: Path, b: Path) -> dict[str, Any]:
    if not HAVE_PIL or not a.exists() or not b.exists():
        return {"available": False}
    try:
        ia = Image.open(a).convert("RGB")
        ib = Image.open(b).convert("RGB")
        if ia.size != ib.size:
            ib = ib.resize(ia.size)
        diff = ImageChops.difference(ia, ib)
        stat = ImageStat.Stat(diff)
        return {"available": True, "mean": round(sum(stat.mean) / 3, 3), "rms": round((sum(s * s for s in stat.rms) / 3) ** 0.5, 3)}
    except Exception as exc:  # noqa: BLE001
        return {"available": False, "error": str(exc)[:300]}


class HarnessError(RuntimeError):
    """Explicit harness/UI failure; never swallowed as a successful click."""


_KEYBOARD_LABELS = ("Keyboard", "キーボード", "Clavier", "Teclado",
                   "Tastatur", "Klaviatur", "Tastatur")


def _js(page: Page, script: str, arg=None):
    return page.evaluate(script) if arg is None else page.evaluate(script, arg)


def keyboard_impl(page: Page) -> dict:
    """Mirror MWS stream.ts likelyHasNativeOnScreenKeyboard() and record the
    actual implementation element(s).  No product behavior is changed."""
    return _js(page, """() => {
      const touch = navigator.maxTouchPoints != null ? navigator.maxTouchPoints > 0 : false;
      const coarse = !!(window.matchMedia && window.matchMedia('(pointer: coarse)').matches);
      const nativeEl = document.querySelector('.stream-keyboard-native');
      const simulatedEl = document.querySelector('.stream-keyboard-simulated');
      const vis = (el) => {
        if (!el) return false;
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none';
      };
      return {
        touch, coarse,
        native_element: !!nativeEl, simulated_element: !!simulatedEl,
        native_visible: vis(nativeEl), simulated_visible: vis(simulatedEl),
        impl: (touch && coarse) ? 'native' : 'simulated',
      };
    }""")


def _sidebar_open(page: Page) -> bool:
    # Source: component/sidebar/index.ts toggleSidebar -> setSidebarExtended
    # adds/removes "sidebar-show" on #sidebar-root.  The parent #sidebar-parent
    # is mounted even when collapsed, so its size is not a valid open test;
    # the translated .sidebar-background is what must be in view.
    return bool(_js(page, """() => document.getElementById('sidebar-root')
      ?.classList.contains('sidebar-show') === true"""))


def _keyboard_button(page: Page) -> dict | None:
    """Find the source ViewerSidebar keyboard button by exact localized text.

    Source: web/stream.ts ViewerSidebar constructor: keyboardButton.innerText =
    I.stream.keyboard; click calls app.getScreenKeyboard().setVisible(true).
    The button lives in .sidebar-stream-buttons.  Returning the index lets the
    caller use a real Playwright click (trusted mousedown/up/click), not an
    evaluate() click.
    """
    return _js(page, """(labels) => {
      const buttons = Array.from(document.querySelectorAll('.sidebar-stream-buttons button'));
      for (const label of labels) {
        for (let i = 0; i < buttons.length; i++) {
          const b = buttons[i];
          if ((b.textContent || '').trim() !== label) continue;
          const r = b.getBoundingClientRect();
          const cs = getComputedStyle(b);
          const visible = r.width > 0 && r.height > 0 &&
            cs.visibility !== 'hidden' && cs.display !== 'none';
          return {index: i, text: label, visible,
                  box: {x: r.x, y: r.y, width: r.width, height: r.height}};
        }
      }
      return null;
    }""", list(_KEYBOARD_LABELS))


def _click_keyboard_toggle(page: Page) -> dict:
    """Open the MWS sidebar and click the Keyboard button (source-verified).

    This only enables the on-screen keyboard.  It never clicks a hide control;
    the focused harness needs the keyboard open, while the physical helper
    explicitly hides it afterwards.  Raises HarnessError instead of returning a
    false success when the control/visibility cannot be established.
    """
    if not _sidebar_open(page):
        page.locator("#sidebar-button").click(timeout=3000)  # real click
        for _ in range(50):
            if _sidebar_open(page):
                break
            page.wait_for_timeout(100)
        if not _sidebar_open(page):
            raise HarnessError("sidebar did not open (sidebar-show not set)")
    btn = _keyboard_button(page)
    if not btn or not btn.get("visible"):
        texts = _js(page, """() => Array.from(document.querySelectorAll('.sidebar-stream-buttons button'))
          .map(b => (b.textContent || '').trim().slice(0, 40))""")
        raise HarnessError(f"keyboard toggle not found/visible; sidebar buttons={texts[:20]}")
    page.locator(".sidebar-stream-buttons button").nth(btn["index"]).click(timeout=3000)
    page.wait_for_timeout(400)
    return {"sidebar_open": True, "toggle_text": btn["text"], "toggle_box": btn["box"]}


def _keyboard_visible(page: Page) -> dict:
    return _js(page, """() => {
      const vis = (el) => {
        if (!el) return false;
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none';
      };
      const sim = document.querySelector('.stream-keyboard-simulated');
      const nat = document.querySelector('.stream-keyboard-native');
      const close = Array.from(document.querySelectorAll('.stream-keyboard-simulated-key'))
        .find(b => (b.textContent || '').trim() === 'CLOSE') || null;
      const floating = nat ? nat.querySelector('button.visible') : null;
      return {
        simulated_visible: vis(sim),
        native_visible: vis(nat),
        native_floating_visible: !!floating && vis(floating),
        close_visible: !!close && vis(close),
        simulated_key_count: document.querySelectorAll('.stream-keyboard-simulated-key').length,
      };
    }""")


def _input_focus_ready(page: Page) -> dict:
    return _js(page, """() => {
      const input = document.getElementById('input');
      const nativeTa = document.querySelector('.stream-keyboard-native textarea.hiddeninput');
      const active = document.activeElement;
      return {
        active_tag: active ? active.tagName : null,
        active_id: active ? (active.id || null) : null,
        input_focused: !!input && active === input,
        native_focused: !!nativeTa && active === nativeTa,
        body_focused: active === document.body,
      };
    }""")


def _show_on_screen_keyboard(page: Page) -> dict:
    """Enable the MWS on-screen keyboard and verify it is visible.

    Used by the focused harness: it clicks real on-screen keys and must NOT
    hide the keyboard.  Raises HarnessError if the source toggle/visible state
    cannot be established.
    """
    toggle = _click_keyboard_toggle(page)
    impl = keyboard_impl(page)
    last = {}
    for _ in range(60):
        last = _keyboard_visible(page)
        if impl["impl"] == "simulated":
            if last["simulated_visible"] and last["close_visible"]:
                return {**toggle, "impl": impl, "keyboard": last}
        else:
            if last["native_visible"] or last["native_floating_visible"]:
                return {**toggle, "impl": impl, "keyboard": last}
        page.wait_for_timeout(100)
    raise HarnessError(f"on-screen keyboard not visible after toggle: {last}")


def _hide_on_screen_keyboard(page: Page, focus_video: bool = True) -> dict:
    """Hide the on-screen keyboard with the source control.

    With focus_video=True (physical mode), click the video after hiding so the
    source focusInput() focuses #input, then verify focus.  With
    focus_video=False (mouse phase), only verify the keyboard is hidden and do
    not inject a stray video click.
    """
    impl = keyboard_impl(page)
    if impl["impl"] == "simulated":
        check = _js(page, """() => {
          const b = Array.from(document.querySelectorAll('.stream-keyboard-simulated-key'))
            .find(x => (x.textContent || '').trim() === 'CLOSE');
          if (!b) return {ok:false, reason:'missing'};
          const r = b.getBoundingClientRect();
          const cs = getComputedStyle(b);
          const visible = r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' &&
            cs.display !== 'none' && cs.opacity !== '0' && cs.pointerEvents !== 'none';
          if (!visible) return {ok:false, reason:'not visible/enabled',
            box:{x:r.x,y:r.y,width:r.width,height:r.height}};
          const cx = r.x + r.width / 2, cy = r.y + r.height / 2;
          const top = document.elementFromPoint(cx, cy);
          if (!top || !(b === top || b.contains(top))) {
            return {ok:false, reason:'overlay', top: top ? top.tagName : null};
          }
          return {ok:true, text:(b.textContent||'').trim(),
            box:{x:r.x,y:r.y,width:r.width,height:r.height}, center:[cx,cy]};
        }""")
        if not check.get("ok"):
            raise HarnessError(f"cannot hide simulated keyboard: {check}")
        page.mouse.move(*check["center"])
        page.mouse.down()
        page.wait_for_timeout(30)
        page.mouse.up()
        page.wait_for_timeout(300)
    else:
        # Native implementation: the source floating "⌨×" button hides it.
        btn = page.locator(".stream-keyboard-native button").first
        if btn.count() != 1:
            raise HarnessError(f"native floating keyboard button count={btn.count()}")
        btn.click(timeout=3000)
        page.wait_for_timeout(300)
    hidden = _keyboard_visible(page)
    still_visible = (hidden["simulated_visible"] if impl["impl"] == "simulated"
                     else (hidden["native_visible"] or hidden["native_floating_visible"]))
    if still_visible:
        raise HarnessError(f"keyboard still visible after source hide control: {hidden}")
    if not focus_video:
        return {"impl": impl, "hidden": True, "focus_requested": False,
                "keyboard": hidden}
    # Physical mode: click the video (normal user interaction) so the source
    # focusInput() focuses #input; verify, do not assume.
    try:
        page.locator("video").first.click(position={"x": 320, "y": 180}, timeout=5000)
    except Exception as exc:  # noqa: BLE001
        raise HarnessError(f"video focus click failed: {exc}") from exc
    focus = {}
    for _ in range(60):
        focus = _input_focus_ready(page)
        if focus["input_focused"] or focus["native_focused"]:
            return {"impl": impl, "hidden": True, "focus_requested": True,
                    "focus": focus, "keyboard": hidden}
        page.wait_for_timeout(100)
    raise HarnessError(f"#input not focused after hiding keyboard: {focus}")


def _enable_physical_keyboard(page: Page) -> dict:
    """Distinct operation: enable the keyboard, then hide it via the source
    control and verify #input focus.  Returns evidence or raises."""
    toggle = _click_keyboard_toggle(page)
    impl = keyboard_impl(page)
    if impl["impl"] == "simulated":
        # Open (toggle) then hide via CLOSE; the focused harness must not do
        # both implicitly.
        last = {}
        for _ in range(60):
            last = _keyboard_visible(page)
            if last["simulated_visible"] and last["close_visible"]:
                break
            page.wait_for_timeout(100)
        else:
            raise HarnessError(f"simulated keyboard did not become visible: {last}")
    else:
        last = _keyboard_visible(page)
        if not (last["native_visible"] or last["native_floating_visible"]):
            raise HarnessError(f"native keyboard did not become visible: {last}")
    hidden = _hide_on_screen_keyboard(page)
    return {**toggle, "impl": impl, "keyboard": last, "physical": hidden}


# Compatibility alias: older harness callers (notably the quickstart input path)
# call _open_keyboard.  The canonical implementation is the distinct
# enable/hide/focus operation above; keeping this alias prevents a NameError in
# send_command/type_commands without changing the focused harness, which calls
# _show_on_screen_keyboard directly.
_open_keyboard = _enable_physical_keyboard


def _click_key(page: Page, label: str, expected_text: str | None = None) -> dict:
    """Click one visible on-screen key with real mouse mousedown/up/click.

    Source: web/keyboard/simulated_keyboard.ts builds <button class=
    "stream-keyboard-simulated-key"> with innerText = key.displayName and
    mousedown/mouseup handlers.  Requires exactly one exact-text match, a
    visible/enabled element, no overlay at the center, then real mouse events.
    """
    return _js(page, """([label, expectedText]) => {
      const keys = Array.from(document.querySelectorAll('.stream-keyboard-simulated-key'));
      const matches = keys.filter(b => (b.textContent || '').trim() === label);
      if (matches.length !== 1) {
        return {ok:false, reason:`matches=${matches.length}`, label};
      }
      const b = matches[0];
      const r = b.getBoundingClientRect();
      const cs = getComputedStyle(b);
      const visible = r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' &&
        cs.display !== 'none' && cs.opacity !== '0' && cs.pointerEvents !== 'none';
      if (!visible) return {ok:false, reason:'not visible/enabled', label,
        box:{x:r.x,y:r.y,width:r.width,height:r.height}};
      if (expectedText != null && (b.textContent || '').trim() !== expectedText) {
        return {ok:false, reason:'text mismatch', label, text:(b.textContent||'').trim()};
      }
      const cx = r.x + r.width / 2, cy = r.y + r.height / 2;
      const top = document.elementFromPoint(cx, cy);
      if (!top || !(b === top || b.contains(top))) {
        return {ok:false, reason:'overlay covers key', label,
          top: top ? (top.tagName + '.' + String(top.className)) : null};
      }
      return {ok:true, label, text:(b.textContent||'').trim(),
        box:{x:r.x,y:r.y,width:r.width,height:r.height}, center:[cx,cy]};
    }""", [label, expected_text])


def _click_key_real(page: Page, label: str, expected_text: str | None = None) -> dict:
    info = _click_key(page, label, expected_text)
    if not info.get("ok"):
        raise HarnessError(f"on-screen key not clickable: {info}")
    cx, cy = info["center"]
    page.mouse.move(cx, cy)
    page.mouse.down()
    page.wait_for_timeout(30)
    page.mouse.up()
    page.wait_for_timeout(60)
    return info


def send_command(page: Page, cmd: str, wait_ms: int = 4000) -> dict[str, Any]:
    """Open the keyboard, focus the video, type a command, press Enter."""
    _open_keyboard(page)
    try:
        page.locator("video").first.click(position={"x": 320, "y": 180}, timeout=5000)
    except Exception:  # noqa: BLE001
        pass
    page.wait_for_timeout(500)
    for ch in cmd:
        try:
            page.keyboard.type(ch, delay=15)
        except Exception:  # noqa: BLE001
            pass
    try:
        page.keyboard.press("Enter")
    except Exception:  # noqa: BLE001
        pass
    page.wait_for_timeout(wait_ms)
    return {"command": cmd}


def type_commands(page, commands: list[str], case_out: Path) -> list[dict[str, Any]]:
    """Enable the MWS keyboard control, click the video, type commands, diff."""
    results: list[dict[str, Any]] = []
    for cmd in commands:
        shot_before = case_out / "_before.png"
        try:
            page.screenshot(path=str(shot_before))
        except Exception:  # noqa: BLE001
            pass
        send_command(page, cmd)
        shot_after = case_out / "_after.png"
        try:
            page.screenshot(path=str(shot_after))
        except Exception:  # noqa: BLE001
            pass
        results.append({"command": cmd, "diff": pixel_diff(shot_before, shot_after)})
    return results


def mouse_move_test(page: Page, case_out: Path) -> dict[str, Any]:
    """Move the pointer twice and compare screenshots (cursor/pointer feedback)."""
    try:
        page.locator("video").first.click(position={"x": 640, "y": 360}, timeout=5000)
    except Exception:  # noqa: BLE001
        pass
    page.wait_for_timeout(1500)
    a = case_out / "_mouse_a.png"
    b = case_out / "_mouse_b.png"
    try:
        page.mouse.move(900, 520, steps=10)
        page.wait_for_timeout(2000)
        page.screenshot(path=str(a))
        page.mouse.move(300, 240, steps=10)
        page.wait_for_timeout(2000)
        page.screenshot(path=str(b))
        return {"available": True, "diff": pixel_diff(a, b)}
    except Exception as exc:  # noqa: BLE001
        return {"available": False, "error": str(exc)[:300]}


def run_case(ctx, base_url: str, host_id: int, app_id: int, case: dict[str, Any],
             creds: tuple[str, str], out: Path, ca, container: str | None) -> dict[str, Any]:
    name = case.get("name", "case")
    case_out = out / name
    case_out.mkdir(parents=True, exist_ok=True)
    # NOTE: videoSize=custom is required; videoSizeCustom.* alone is ignored by
    # stream.js (it checks settings.videoSize == "custom" for custom sizes).
    if case.get("no_query_params"):
        url = f"{base_url}/stream.html?hostId={host_id}&appId={app_id}"
    else:
        url = (
            f"{base_url}/stream.html?hostId={host_id}&appId={app_id}"
            f"&dataTransport={case.get('transport', 'websocket')}"
            f"&videoSize=custom"
            f"&videoSizeCustom.width={case.get('width', 1280)}"
            f"&videoSizeCustom.height={case.get('height', 720)}"
            f"&fps={case.get('fps', 60)}&bitrate={case.get('bitrate_kbps', 10000)}"
            f"&videoCodec={case.get('codec', 'h264')}"
        )
    result: dict[str, Any] = {"name": name, "url": url, "case": case}
    page = ctx.new_page()
    diag = attach_diagnostics(page)
    try:
        page.add_init_script(__import__('common').COUNTERS_INIT)
        resp = page.goto(url, wait_until="domcontentloaded", timeout=30000)
        result["http_status"] = resp.status if resp else None
        # Wait for the video/stream.
        try:
            page.wait_for_function(
                "() => { const v = document.querySelector('video');"
                " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                timeout=30000,
            )
        except Exception:  # noqa: BLE001
            pass
        page.wait_for_timeout(3000)
        result["ready"] = snapshot(page).get("video") is not None
        if case.get("dynamic_command_during_metrics"):
            result["dynamic_during_metrics"] = send_command(
                page, str(case["dynamic_command_during_metrics"]))
        metrics = collect(page, float(case.get("duration_sec", 15)))
        result["metrics"] = metrics
        # Dynamic content via keyboard, with before/after screenshots and diffs.
        cmds = case.get("dynamic_commands") or []
        if cmds:
            result["input"] = type_commands(page, cmds, case_out)
            result["input_delivered"] = any(
                (d.get("diff") or {}).get("mean", 0) > 0.05 for d in result["input"])
        if case.get("mouse_test"):
            result["mouse"] = mouse_move_test(page, case_out)
            result["mouse_delivered"] = (result["mouse"].get("diff") or {}).get("mean", 0) > 0.05
        # Audio decode status (observation only; no claim without decoded output).
        result["audio"] = snapshot(page).get("audio")
        if case.get("audio_probe"):
            result["audio_probe"] = audio_decode_probe(page)
        # MWS built-in stats overlay (enable if disabled).
        try:
            for sel in ['text=統計', 'text=Stats', 'button:has-text("Stats")']:
                loc = page.locator(sel)
                if loc.count():
                    loc.first.evaluate("el => el.click()")
                    break
            page.wait_for_timeout(1500)
        except Exception:  # noqa: BLE001
            pass
        snap = snapshot(page)
        result["mws_stats"] = snap.get("mws_stats")
        # Screenshot after the run.
        screenshot(page, case_out / "final.png")
        result["host_metrics"] = {
            "container": container_stats(container) if container else None,
            "chromium": chromium_cpu(),
            "sunshine_encoder": sunshine_encoder(container) if container else None,
        }
        result["diagnostics"] = diag
    except Exception as exc:  # noqa: BLE001
        result["error"] = str(exc)[:2000]
        result["diagnostics"] = diag
    finally:
        # Optional disconnect/reconnect within the case.
        if case.get("reconnect"):
            try:
                page.close()
                page = ctx.new_page()
                attach_diagnostics(page)
                page.add_init_script(COUNTERS_INIT)
                resp = page.goto(url, wait_until="domcontentloaded", timeout=30000)
                result["reconnect_http_status"] = resp.status if resp else None
                try:
                    page.wait_for_function(
                        "() => { const v = document.querySelector('video');"
                        " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                        timeout=30000,
                    )
                    result["reconnect_ready"] = True
                except Exception:  # noqa: BLE001
                    result["reconnect_ready"] = False
                page.wait_for_timeout(3000)
                result["reconnect_metrics"] = collect(page, float(case.get("reconnect_sec", 8)))["rvf_fps"]
                screenshot(page, case_out / "reconnect.png")
            except Exception as exc:  # noqa: BLE001
                result["reconnect_error"] = str(exc)[:1000]
        try:
            page.close()
        except Exception:  # noqa: BLE001
            pass
    return result


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default="tests/playwright/config.example.json")
    ap.add_argument("--creds", default=str(DEFAULT_CRED))
    ap.add_argument("--out", default=str(DEFAULT_RESULTS))
    ap.add_argument("--headed", action="store_true")
    args = ap.parse_args()

    cfg = json.loads(Path(args.config).read_text(encoding="utf-8"))
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    user, password = load_credentials(args.creds)
    creds = (user, password)

    browser = launch_browser(DEFAULT_CA, headless=not args.headed)
    ctx = new_context(browser, headless=not args.headed)
    page = ctx.new_page()
    page.goto(cfg["base_url"] + "/", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(2000)
    login_ok = login(page, user, password)
    page.wait_for_timeout(2000)
    summary: dict[str, Any] = {
        "base_url": cfg.get("base_url", "https://127.0.0.1:18080"),
        "host_id": cfg.get("host_id"),
        "app_id": cfg.get("app_id"),
        "login_ok": login_ok,
        "cases": [],
    }
    container = cfg.get("sunshine_container")
    for case in cfg.get("cases", []):
        if not login_ok:
            summary["cases"].append({"name": case.get("name"), "error": "login failed"})
            continue
        try:
            res = run_case(ctx, summary["base_url"], int(cfg["host_id"]), int(cfg["app_id"]),
                           case, creds, out, DEFAULT_CA, container)
        except Exception as exc:  # noqa: BLE001
            res = {"name": case.get("name"), "error": str(exc)[:1000]}
        summary["cases"].append(res)
        save_json(out / f"{case.get('name', 'case')}.json", res)
    summary["passed_cases"] = sum(1 for c in summary["cases"] if c.get("metrics") and c["metrics"].get("final", {}).get("video"))
    summary["total_cases"] = len(cfg.get("cases", []))
    save_json(out / "stream_summary.json", summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2)[:12000])
    browser.close()
    return 0 if summary["passed_cases"] else 2


if __name__ == "__main__":
    raise SystemExit(main())