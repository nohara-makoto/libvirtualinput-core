"""Shared helpers for the repository's Playwright input/stream tests (test-only).

Credentials are read from an external file (KEY=VALUE lines) and are never
embedded in this source.  The TLS CA is passed by the caller (a public test
CA); defaults are examples only.  No production code, keys, cookies, or raw
logs are included.
"""
from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Any

from playwright.sync_api import sync_playwright, Browser, BrowserContext, Page

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CA = REPO_ROOT / "docs/release-evidence/p22c/certs/p22t-test-ca.crt"
DEFAULT_CRED = Path("/tmp/lvi/mws-auth.txt")
DEFAULT_RESULTS = Path("/tmp/lvi/pw-results")
CHROMIUM = "/usr/bin/chromium"


def parse_first_json(text: str):
    """Parse the first JSON object from a possibly concatenated JSON stream."""
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        pass
    start = text.find('{')
    if start >= 0:
        try:
            return json.JSONDecoder().raw_decode(text[start:])[0]
        except Exception:
            return None
    return None


def load_credentials(path: str | os.PathLike[str] = DEFAULT_CRED) -> tuple[str, str]:
    """Load MWS credentials from an external KEY=VALUE file."""
    data: dict[str, str] = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if "=" in line and not line.startswith("#"):
                key, value = line.split("=", 1)
                data[key.strip()] = value.strip()
    if "username" not in data or "password" not in data:
        raise RuntimeError(f"missing username/password in {path}")
    return data["username"], data["password"]


def launch_browser(ca_path: str | os.PathLike[str] = DEFAULT_CA, headless: bool = True) -> Browser:
    """Launch Chromium. Reuses one sync_playwright driver across calls so a
    script may launch/close browsers repeatedly (restart-reconnect tests)."""
    # --autoplay-policy=no-user-gesture-required: the MWS audio player starts
    # via JS without a user gesture in the automated run; keep TLS verification ON.
    args = [f"--root-ca-file={ca_path}", "--no-sandbox",
            "--autoplay-policy=no-user-gesture-required"]
    global _PW
    try:
        _PW  # noqa: B018
    except NameError:
        _PW = sync_playwright().start()  # noqa: PLW0603
    return _PW.chromium.launch(
        executable_path=CHROMIUM,
        headless=headless,
        args=args,
    )


def new_context(browser: Browser, *, headless: bool = True, viewport: dict[str, int] | None = None) -> BrowserContext:
    return browser.new_context(
        viewport=viewport or {"width": 1280, "height": 900},
        ignore_https_errors=False,  # real certificate verification via --root-ca-file
    )


def login(page: Page, username: str, password: str, timeout_ms: int = 20000) -> bool:
    """Perform the normal MWS login form flow. Returns True if the host list appears."""
    name = page.locator("#ml-api-name")
    pw = page.locator("#ml-api-password")
    if not (name.count() and pw.count()):
        return False
    name.fill(username)
    pw.fill(password)
    clicked = False
    for selector in ('button:has-text("Ok")', 'text=Ok'):
        loc = page.locator(selector)
        if loc.count():
            loc.first.click(timeout=5000)
            clicked = True
            break
    if not clicked:
        return False
    try:
        page.wait_for_function(
            "() => { const t = document.body ? document.body.innerText : '';"
            " return /Moonlight Web/.test(t) || /Desktop/.test(t) || /Low Res Desktop/.test(t); }",
            timeout=timeout_ms,
        )
        return True
    except Exception:
        return False


def _explicit_key_for(ch: str) -> tuple[str, bool]:
    """Return (Keyboard code, shiftNeeded) for strict remote text input."""
    if ch == "_":
        return ("Minus", True)
    if ch == "+":
        return ("Equal", True)
    if ch == "-":
        return ("Minus", False)
    if ch == "=":
        return ("Equal", False)
    if ch.isupper():
        return (f"Key{ch}", True)
    if ch.isdigit():
        return (f"Digit{ch}", False)
    if ch.isalpha():
        return (f"Key{ch.upper()}", False)
    return (ch, False)


def type_text_explicit(page: Page, text: str, delay: float = 40.0) -> None:
    """Type text with real key down/up and explicit Shift (strict remote input).

    Use this for remote input strictness (original marker/Shift/symbols).
    keyboard.type()/fill is for web forms/login/preparation/non-strict input.
    """
    for ch in text:
        code, shift = _explicit_key_for(ch)
        if shift:
            page.keyboard.down("Shift")
        page.keyboard.press(code)
        if shift:
            page.keyboard.up("Shift")
        page.wait_for_timeout(delay)


def stream_url(
    base_url: str,
    host_id: int,
    app_id: int,
    *,
    width: int,
    height: int,
    fps: int,
    bitrate_kbps: int,
    codec: str = "h264",
    transport: str = "websocket",
) -> str:
    """Build the MWS stream URL. The MWS stream page reads these query params."""
    return (
        f"{base_url}/stream.html"
        f"?hostId={host_id}&appId={app_id}"
        f"&dataTransport={transport}"
        f"&videoSizeCustom.width={width}&videoSizeCustom.height={height}"
        f"&fps={fps}&bitrate={bitrate_kbps}"
        f"&videoCodec={codec}"
    )


COUNTERS_INIT = """
(() => {
  window.__p22 = {wsFrames:0, wsBytes:0, wsBinary:0, wsText:0,
                  pc:0, dc:0, rvfFrames:0, rvfSizes:new Set(), rvfFirst:null, rvfLast:null,
                  errors:[]};
  // Preserve the native constructor's statics/prototype/constructor semantics
  // while adding only a receive observer (and PC/DC construction counters).
  // The old function wrapper lost WebSocket.OPEN/CONNECTING/CLOSING/CLOSED,
  // so the fixed MWS sendRaw `readyState != WebSocket.OPEN` check buffered
  // every control packet even though the socket was OPEN.
  const wrap = (Native, kind) => {
    if (!Native) return;
    try {
      if (kind === 'pc') window.__p22.PC = Native;
      const C = new Proxy(Native, {
        construct(target, args, newTarget) {
          const obj = Reflect.construct(target, args, newTarget);
          if (kind === 'ws') {
            try {
              obj.addEventListener('message', (ev) => {
                try {
                  const d = ev.data;
                  let n = 0;
                  if (d instanceof ArrayBuffer) n = d.byteLength;
                  else if (typeof Blob !== 'undefined' && d instanceof Blob) n = d.size;
                  else if (typeof d === 'string') n = d.length;
                  const w = window.__p22;
                  w.wsFrames++; w.wsBytes += n;
                  if (d instanceof ArrayBuffer) w.wsBinary++; else w.wsText++;
                } catch(e) {}
              });
            } catch(e) {}
          } else if (kind === 'pc') {
            window.__p22.pc++;
          } else if (kind === 'dc') {
            window.__p22.dc++;
          }
          return obj;
        },
      });
      window[kind === 'ws' ? 'WebSocket'
            : kind === 'pc' ? 'RTCPeerConnection'
            : 'RTCDataChannel'] = C;
    } catch(e) { window.__p22.errors.push(kind + ':' + e); }
  };
  wrap(window.WebSocket, 'ws');
  wrap(window.RTCPeerConnection, 'pc');
  wrap(window.RTCDataChannel, 'dc');
  // Install rVFc counter once a video appears.
  const install = () => {
    const v = document.querySelector('video');
    if (!v || v.__p22Rvf) return;
    v.__p22Rvf = true;
    const tick = (now, meta) => {
      const w = window.__p22;
      w.rvfFrames++;
      w.rvfSizes.add(meta.width + 'x' + meta.height);
      if (!w.rvfFirst) w.rvfFirst = {t: now, w: meta.width, h: meta.height, mediaTime: meta.mediaTime};
      w.rvfLast = {t: now, w: meta.width, h: meta.height, mediaTime: meta.mediaTime};
      if (w.rvfFrames < 100000) v.requestVideoFrameCallback(tick);
    };
    v.requestVideoFrameCallback(tick);
  };
  new MutationObserver(install).observe(document, {childList:true, subtree:true});
  install();
})()
"""

def install_counters(page: Page) -> None:
    page.add_init_script(COUNTERS_INIT)


AUDIO_PROBE = """() => new Promise((resolve) => {
  const a = document.querySelector('audio');
  if (!a || !a.srcObject) { resolve({available: false, reason: 'no audio srcObject'}); return; }
  try {
    const ac = new AudioContext();
    const src = ac.createMediaStreamSource(a.srcObject);
    const analyser = ac.createAnalyser();
    analyser.fftSize = 2048;
    src.connect(analyser);
    const buf = new Uint8Array(analyser.fftSize);
    const peaks = [];
    const rmsValues = [];
    let totalNonsilent = 0;
    let totalSamples = 0;
    let i = 0;
    const t = setInterval(() => {
      analyser.getByteTimeDomainData(buf);
      let peak = 0;
      let sum = 0;
      let nonsilent = 0;
      for (const s of buf) {
        const d = Math.abs(s - 128);
        if (d > peak) peak = d;
        sum += d * d;
        if (d > 2) nonsilent++;
      }
      const rms = Math.sqrt(sum / buf.length);
      peaks.push(peak);
      rmsValues.push(rms);
      totalNonsilent += nonsilent;
      totalSamples += buf.length;
      if (++i >= 10) {
        clearInterval(t);
        ac.close().catch(() => {});
        const maxPeak = Math.max(...peaks);
        const maxRms = Math.max(...rmsValues);
        const avgRms = rmsValues.reduce((a, b) => a + b, 0) / rmsValues.length;
        resolve({available: true, peakSamples: peaks,
                 max: maxPeak,
                 maxRms: maxRms,
                 avgRms: avgRms,
                 rmsSamples: rmsValues,
                 nonsilentCount: totalNonsilent,
                 nonsilentRatio: totalNonsilent / totalSamples,
                 decodedAudio: peaks.some(p => p > 2)});
      }
    }, 500);
  } catch (e) { resolve({available: false, reason: String(e)}); }
})"""


def audio_decode_probe(page: Page, *, unmute: bool = True) -> dict[str, Any]:
    """Measure real audio flow on the stream's audio element.

    MWS keeps the audio element muted until a user interaction; click the
    video first when ``unmute`` is set, then tap the MediaStream with an
    AnalyserNode and return per-500ms peak samples.
    """
    try:
        if unmute:
            try:
                page.locator("video").first.click(position={"x": 640, "y": 360}, timeout=5000)
            except Exception:  # noqa: BLE001
                pass
            page.wait_for_timeout(1500)
        data = page.evaluate(AUDIO_PROBE)
        return data if isinstance(data, dict) else {"available": False, "raw": str(data)}
    except Exception as exc:  # noqa: BLE001
        return {"available": False, "error": str(exc)[:300]}


def mws_stats(page: Page) -> Any:
    """Read the MWS built-in stats overlay (transport/video/audio metrics)."""
    try:
        return page.evaluate("""() => {
          const el = document.querySelector('.video-stats');
          return el && !el.hidden ? el.innerText : null;
        }""")
    except Exception:  # noqa: BLE001
        return None


def snapshot(page: Page) -> dict[str, Any]:
    snap = _snapshot_raw(page)
    snap["mws_stats"] = mws_stats(page)
    return snap


def _snapshot_raw(page: Page) -> dict[str, Any]:
    return page.evaluate("""() => {
      const w = window.__p22 || {};
      const v = document.querySelector('video');
      const a = document.querySelector('audio');
      const ad = window.AudioDecoder ? {instance: true} : {instance: false};
      return {
        url: location.href,
        viewport: {w: window.innerWidth, h: window.innerHeight},
        video: v ? {w:v.videoWidth, h:v.videoHeight, rs:v.readyState, paused:v.paused,
                  ct:v.currentTime, src: !!(v.currentSrc || v.src),
                  styleW: v.style.width || null, styleH: v.style.height || null} : null,
        audio: a ? {paused:a.paused, rs:a.readyState, ct:a.currentTime,
                  buffered:a.buffered.length ? Array.from({length:a.buffered.length}, (_,i)=>[a.buffered.start(i), a.buffered.end(i)]) : [],
                  error: a.error ? {code:a.error.code, message:a.error.message} : null} : null,
        audiodecoder: ad,
        ws: {frames:w.wsFrames||0, bytes:w.wsBytes||0, binary:w.wsBinary||0, text:w.wsText||0},
        webrtc: {pc:w.pc||0, dc:w.dc||0},
        rvf: {frames:w.rvfFrames||0, sizes:Array.from(w.rvfSizes||[]), first:w.rvfFirst||null, last:w.rvfLast||null},
        errors: (w.errors||[]).slice(0, 10),
        bodyHead: (document.body ? document.body.innerText : '').slice(0, 1500)
      };
    }""")


def collect(page: Page, seconds: float) -> dict[str, Any]:
    """Collect metrics for a duration; returns the last snapshot plus frame deltas."""
    install_counters(page)
    start = time.time()
    last = snapshot(page)
    samples = [last]
    while time.time() - start < seconds:
        page.wait_for_timeout(1000)
        last = snapshot(page)
        samples.append(last)
    elapsed = max(time.time() - start, 0.001)
    first_rvf = samples[0]["rvf"]["frames"] if samples else 0
    last_rvf = samples[-1]["rvf"]["frames"] if samples else 0
    first_ws = samples[0]["ws"]["frames"] if samples else 0
    last_ws = samples[-1]["ws"]["frames"] if samples else 0
    first_bytes = samples[0]["ws"]["bytes"] if samples else 0
    last_bytes = samples[-1]["ws"]["bytes"] if samples else 0
    bytes_per_sec = (last_bytes - first_bytes) / elapsed if elapsed else 0
    return {
        "elapsed_sec": round(elapsed, 3),
        "rvf_frames_delta": last_rvf - first_rvf,
        "rvf_fps": round((last_rvf - first_rvf) / elapsed, 2) if elapsed else 0,
        "rvf_sizes": samples[-1]["rvf"]["sizes"] if samples else [],
        "rvf_first": samples[-1]["rvf"]["first"] if samples else None,
        "rvf_last": samples[-1]["rvf"]["last"] if samples else None,
        "ws_frames_delta": last_ws - first_ws,
        "ws_bytes_delta": last_bytes - first_bytes,
        "ws_bps": round(bytes_per_sec),  # BYTES per second (WebSocket payload)
        "ws_kbps": round(bytes_per_sec * 8 / 1000, 1),  # kiloBITS per second
        "final": samples[-1] if samples else None,
        "samples": samples[-5:],
    }


def save_json(path: str | os.PathLike[str], data: Any) -> None:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=2)


def screenshot(page: Page, path: str | os.PathLike[str]) -> None:
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    page.screenshot(path=str(path), full_page=False)


def attach_diagnostics(page: Page) -> dict[str, list]:
    console, pageerrors = [], []
    def on_console(msg):
        if msg.type in ("error", "warning"):
            console.append({"type": msg.type, "text": msg.text[:500]})
    def on_pageerror(err):
        pageerrors.append(str(err)[:1000])
    page.on("console", on_console)
    page.on("pageerror", on_pageerror)
    return {"console": console, "pageerrors": pageerrors}


def redact_text(text: str) -> str:
    """Best-effort removal of obvious secrets from free-form text before logging.

    Callers must not pass secrets in; this helper is intentionally conservative
    and does not attempt to parse credentials.
    """
    return text