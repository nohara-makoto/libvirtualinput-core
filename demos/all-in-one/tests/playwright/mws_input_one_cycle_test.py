#!/usr/bin/env python3
"""One-cycle CPU viewer input observer for the AIO input harness.

Sends one normal KeyA key press (not text/typing) after a distinct physical
keyboard mode setup.  A separate DOM probe records the KeyA keydown target/
focus (no key value); the transport observer records only WS/DC send metadata
(text/binary, size, sanitized JSON type).  The observer never decodes MWS binary
ClientInputEvent frames, so a binary send after KeyA is reported as
UNCLASSIFIED_SEND, not PASS.  PASS requires a source-verified keyboard-
classified send.  This harness is informational; the focused token/screen-diff
e2e is the authoritative keyboard/mouse evidence.  Test-only; no product changes.
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402
import stream  # noqa: E402

OBSERVER_JS = Path(__file__).resolve().with_name("mws_input_observer_init.js")

DOM_PROBE_JS = """
// Separate DOM key-event probe (not the transport observer).
// Records keydown/keyup target/focus and whether the event is KeyA; no key
// value/code is stored beyond the expectedKeyA boolean used by this test.
(() => {
  if (window.__vinputDomProbe) return;
  const now = () => Math.round(performance.now());
  const obs = {events: [], max: 200};
  const push = (arr, item) => { if (arr.length < obs.max) arr.push(item); };
  const onKey = (e) => {
    if (e.type !== 'keydown' && e.type !== 'keyup') return;
    const el = e.target;
    const input = document.getElementById('input');
    push(obs.events, {
      t: now(), type: e.type,
      target: el === input ? 'input' : (el === document ? 'document' : 'other'),
      expectedKeyA: e.code === 'KeyA',
      inputFocused: document.activeElement === input,
      active: document.activeElement ? {tag: document.activeElement.tagName,
                                       id: document.activeElement.id || null} : null,
    });
  };
  document.addEventListener('keydown', onKey, true);
  document.addEventListener('keyup', onKey, true);
  window.__vinputDomProbe = obs;
  window.__vinputDomProbeSnapshot = () => JSON.parse(JSON.stringify(obs));
})();
"""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--mws", default="http://127.0.0.1:18080")
    ap.add_argument("--host-id", required=True)
    ap.add_argument("--app-id", required=True)
    ap.add_argument("--main", required=True, help="demo main container name")
    ap.add_argument("--ca", required=True)
    ap.add_argument("--out", default="/tmp/lvi/mws-input-one-cycle")
    ap.add_argument("--transport", default="websocket")
    ap.add_argument("--wait-ms", type=int, default=5000)
    args = ap.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    result: dict = {
        "suite": "input-observer",
        "mws": args.mws,
        "host_id": args.host_id,
        "app_id": args.app_id,
        "main": args.main,
        "transport": args.transport,
        "observer_js": str(OBSERVER_JS),
    }

    browser = common.launch_browser(args.ca)
    context = common.new_context(browser)
    page = context.new_page()
    # Install the observer before the browser's first (login) navigation so
    # the hook is present from startup; add_init_script also applies to the
    # stream navigation.
    page.add_init_script(OBSERVER_JS.read_text(encoding="utf-8"))
    page.add_init_script(DOM_PROBE_JS)
    try:
        page.goto(args.mws.rstrip("/") + "/", wait_until="domcontentloaded", timeout=30000)
        if not common.login(page, "demo", "demo", timeout_ms=30000):
            result["error"] = "MWS login failed"
            (out / "mws_input_one_cycle.json").write_text(
                json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
            print(json.dumps(result, ensure_ascii=False))
            return 2

        url = (
            f"{args.mws.rstrip('/')}/stream.html"
            f"?hostId={args.host_id}&appId={args.app_id}"
            f"&dataTransport={args.transport}"
            "&videoSize=custom&videoSizeCustom.width=1280"
            "&videoSizeCustom.height=720&fps=60&bitrate=10000&videoCodec=h264"
        )
        page.goto(url, wait_until="domcontentloaded", timeout=30000)
        try:
            page.wait_for_function(
                "() => { const v = document.querySelector('video');"
                " return v && v.readyState >= 2 && v.videoWidth > 0; }",
                timeout=30000,
            )
        except Exception:
            pass
        page.wait_for_timeout(3000)

        # Distinct operation: physical keyboard mode (Keyboard toggle +
        # source-verified CLOSE hide/#input focus).  The strict helper raises
        # or returns evidence; record NOT_REACHED instead of guessing.
        physical_ok = False
        physical_ev = None
        try:
            physical_ev = stream._enable_physical_keyboard(page)
            physical_ok = bool(physical_ev)
        except Exception as exc:  # noqa: BLE001
            result["error"] = (f"physical keyboard mode not reachable: "
                              f"{type(exc).__name__}: {exc}")[:500]
        try:
            page.locator("video").first.click(position={"x": 320, "y": 180}, timeout=5000)
        except Exception:  # noqa: BLE001
            pass
        page.wait_for_timeout(1000)
        dom_before = page.evaluate("() => window.__vinputDomProbeSnapshot"
                                  " ? window.__vinputDomProbeSnapshot() : null")
        result["dom_before"] = dom_before
        before = page.evaluate("() => window.__vinputObserverSnapshot"
                               " ? window.__vinputObserverSnapshot() : null")
        result["before"] = before

        # One normal KeyA key press (not keyboard.type text input) only when
        # the physical mode was reachable.
        if physical_ok:
            page.keyboard.press("a")
        page.wait_for_timeout(args.wait_ms)
        dom_after = page.evaluate("() => window.__vinputDomProbeSnapshot"
                                 " ? window.__vinputDomProbeSnapshot() : null")
        result["dom_after"] = dom_after
        after = page.evaluate("() => window.__vinputObserverSnapshot"
                              " ? window.__vinputObserverSnapshot() : null")
        result["after"] = after

        # KeyA evidence comes from the separate DOM probe, not from a send
        # timing heuristic.  Transport classification comes from the observer.
        key_events = [e for e in ((dom_after or {}).get("events") or [])
                      if e.get("type") == "keydown" and e.get("expectedKeyA")]
        key_t = key_events[-1]["t"] if key_events else None
        sends = (after or {}).get("sends") or []
        sends_after = [s for s in sends
                       if key_t is not None and s.get("t") is not None
                       and s["t"] >= key_t - 50]
        keyboard_sends = [s for s in sends_after
                          if (s.get("type") or "").lower() == "keyboard"]
        if not physical_ok:
            verdict = "BLOCKED_NOT_REACHED"
            reason = "physical keyboard mode not reachable before KeyA (see error)"
        elif not key_events:
            verdict = "BLOCKED_NO_KEYEVENT"
            reason = "KeyA keydown not observed by the separate DOM probe"
        elif keyboard_sends:
            verdict = "PASS"
            reason = "keyboard-classified WebSocket send after KeyA observed"
        elif sends_after:
            verdict = "UNCLASSIFIED_SEND"
            reason = ("a transport send occurred after KeyA, but it is binary/"
                      "unclassified; the observer does not decode MWS binary "
                      "ClientInputEvent, so this is not a keyboard PASS.  The "
                      "focused token/screen-diff e2e is authoritative.")
        else:
            verdict = "BLOCKED_NO_SEND"
            reason = "KeyA keydown observed but no transport send after it"
        result["verdict"] = verdict
        result["reason"] = reason
        result["physical_keyboard"] = physical_ev
        result["keydown_expected"] = key_events
        result["send_after_key"] = sends_after
        result["keyboard_send_after_key"] = keyboard_sends
        result["last_boundary"] = sends_after[-1] if sends_after else None
        result["stream"] = (after or {}).get("stream") or {}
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

    (out / "mws_input_one_cycle.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result.get("verdict") == "PASS" else 2


if __name__ == "__main__":
    raise SystemExit(main())
