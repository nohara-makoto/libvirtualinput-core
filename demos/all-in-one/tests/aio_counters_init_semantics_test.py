#!/usr/bin/env python3
"""Offline/local browser fixture for COUNTERS_INIT WebSocket semantics.

Regression guard for COUNTERS_INIT WebSocket semantics: the old
COUNTERS_INIT replaced window.WebSocket with a function wrapper and did not
preserve native static constants (OPEN/CONNECTING/CLOSING/CLOSED).  The fixed
MWS source compares `ws.readyState != WebSocket.OPEN` before sending control
packets; with OPEN undefined every control packet is buffered and never sent,
while video/audio reception and keydown debug still work.

This fixture runs the current common.COUNTERS_INIT in a local headless Chromium
with fake native WebSocket/RTCPeerConnection/RTCDataChannel constructors that
have the real statics/prototype.  It asserts:

- WebSocket.OPEN/CONNECTING/CLOSING/CLOSED are the native values (1/0/2/3).
- WebSocket.prototype is the native prototype; instances are instanceof both
  the native and wrapper constructors.
- The MWS source-equivalent sendRaw check (readyState !== WebSocket.OPEN)
  sends only on OPEN and buffers on 0/2/3.
- The wrapper still counts received frames/text/binary and constructs PC/DC
  with native prototypes/instanceof.

Run: python3 tests/aio_counters_init_semantics_test.py [repo-root]
Exit 0 = GREEN, 1 = RED/failure.
"""
from __future__ import annotations

import ast
import pathlib
import sys

from playwright.sync_api import sync_playwright

ROOT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1]
COMMON_PY = ROOT / "tests" / "playwright" / "common.py"
CHROMIUM = "/usr/bin/chromium"


def counters_init_js() -> str:
    tree = ast.parse(COMMON_PY.read_text(encoding="utf-8"))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(
            getattr(t, "id", None) == "COUNTERS_INIT" for t in node.targets
        ):
            return ast.literal_eval(node.value)
    raise RuntimeError(f"COUNTERS_INIT not found in {COMMON_PY}")


SETUP_JS = """
(() => {
  window.NativeWS = function (url) {
    this.url = url;
    this.readyState = 0;
    this._listeners = {};
    this.sent = [];
  };
  window.NativeWS.OPEN = 1;
  window.NativeWS.CONNECTING = 0;
  window.NativeWS.CLOSING = 2;
  window.NativeWS.CLOSED = 3;
  window.NativeWS.prototype.send = function (data) { this.sent.push(data); };
  window.NativeWS.prototype.addEventListener = function (type, fn) {
    (this._listeners[type] = this._listeners[type] || []).push(fn);
  };
  window.NativeWS.prototype.close = function () { this.readyState = 3; };

  window.NativePC = function () { this._listeners = {}; };
  window.NativePC.prototype.close = function () {};

  window.NativeDC = function (label) { this.label = label; this._listeners = {}; };
  window.NativeDC.prototype.close = function () {};

  window.WebSocket = window.NativeWS;
  window.RTCPeerConnection = window.NativePC;
  window.RTCDataChannel = window.NativeDC;
})()
"""

ASSERT_JS = """
() => {
  const out = {};
  out.wsOpen = window.WebSocket.OPEN;
  out.wsConstants = [
    window.WebSocket.CONNECTING,
    window.WebSocket.CLOSING,
    window.WebSocket.CLOSED,
  ];
  out.wsProtoSame = window.WebSocket.prototype === window.NativeWS.prototype;
  const ws = new window.WebSocket('ws://fixture');
  out.wsInstanceOfNative = ws instanceof window.NativeWS;
  out.wsInstanceOfWrapper = ws instanceof window.WebSocket;
  out.wsReadyState = ws.readyState;

  // Same judgment as web/stream/transport/web_socket.ts sendRaw:
  // readyState != WebSocket.OPEN -> packetBuffer/return, else serialize+send.
  const sendRaw = (w, packet) => {
    if (w.readyState !== window.WebSocket.OPEN) return 'buffered';
    w.send(packet);
    return 'sent';
  };
  ws.readyState = 1; out.sentWhenOpen = sendRaw(ws, 'x');
  ws.readyState = 0; out.bufferedWhenConnecting = sendRaw(ws, 'x');
  ws.readyState = 2; out.bufferedWhenClosing = sendRaw(ws, 'x');
  ws.readyState = 3; out.bufferedWhenClosed = sendRaw(ws, 'x');

  // Receive counting through the wrapper's listener (string + ArrayBuffer).
  ws.readyState = 1;
  (ws._listeners.message || []).forEach((fn) => fn({data: 'hello'}));
  (ws._listeners.message || []).forEach((fn) => fn({data: new Uint8Array([1, 2, 3]).buffer}));
  out.wsFrames = window.__p22.wsFrames;
  out.wsText = window.__p22.wsText;
  out.wsBinary = window.__p22.wsBinary;
  out.wsBytes = window.__p22.wsBytes;

  const pc = new window.RTCPeerConnection();
  const dc = new window.RTCDataChannel('data');
  out.pcCount = window.__p22.pc;
  out.dcCount = window.__p22.dc;
  out.pcInstanceOf = pc instanceof window.NativePC;
  out.dcInstanceOf = dc instanceof window.NativeDC;
  out.pcProtoSame = window.RTCPeerConnection.prototype === window.NativePC.prototype;
  out.dcProtoSame = window.RTCDataChannel.prototype === window.NativeDC.prototype;
  return out;
}
"""


def main() -> int:
    js = counters_init_js()
    failures: list[str] = []
    with sync_playwright() as p:
        browser = p.chromium.launch(
            executable_path=CHROMIUM,
            headless=True,
            args=["--no-sandbox"],
        )
        page = browser.new_page()
        try:
            page.set_content("<html><body></body></html>")
            page.evaluate(SETUP_JS)
            page.evaluate(js)
            out = page.evaluate(ASSERT_JS)
        finally:
            browser.close()

    expected = {
        "wsOpen": 1,
        "wsConstants": [0, 2, 3],
        "wsProtoSame": True,
        "wsInstanceOfNative": True,
        "wsInstanceOfWrapper": True,
        "wsReadyState": 0,
        "sentWhenOpen": "sent",
        "bufferedWhenConnecting": "buffered",
        "bufferedWhenClosing": "buffered",
        "bufferedWhenClosed": "buffered",
        "wsFrames": 2,
        "wsText": 1,
        "wsBinary": 1,
        "wsBytes": 8,  # 'hello' (5) + Uint8Array([1,2,3]) (3)
        "pcCount": 1,
        "dcCount": 1,
        "pcInstanceOf": True,
        "dcInstanceOf": True,
        "pcProtoSame": True,
        "dcProtoSame": True,
    }
    for key, want in expected.items():
        if out.get(key) != want:
            failures.append(f"{key}: got {out.get(key)!r}, want {want!r}")
    if failures:
        print("RED_FAIL")
        for item in failures:
            print(" -", item)
        print("observed:", out)
        return 1
    print("GREEN_OK")
    print("counters_init_semantics:", out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())