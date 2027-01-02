// Minimal transport observer for the AIO input one-cycle harness.
// Injected before the page's own scripts via Playwright add_init_script.
//
// It retains the native WebSocket/RTCDataChannel constructors and patches only
// their prototype send methods, so constructor statics/behavior are unchanged.
// It records transport, text/binary kind, size, and a sanitized JSON `type` for
// text frames.  It never records key values, key/mouse boundaries, payloads, or
// auth, and it does not treat an unclassified/keepalive frame as keyboard.
(() => {
  if (window.__vinputObserver) return;

  const now = () => Math.round(performance.now());
  const obs = {installed: now(), sends: [], max: 2000};

  const push = (arr, item) => { if (arr.length < obs.max) arr.push(item); };

  // Sanitized transport/packet metadata only.  Never the key code, auth,
  // cookies, or the full payload.
  const safePacket = (data) => {
    try {
      let size = null;
      if (typeof data === 'string') size = data.length;
      else if (data && data.byteLength) size = data.byteLength;
      else if (data && data.size) size = data.size;

      let kind = 'binary';
      let type = null;
      if (typeof data === 'string') {
        kind = 'text';
        try {
          const parsed = JSON.parse(data);
          if (parsed && typeof parsed.type === 'string') type = parsed.type.slice(0, 40);
        } catch (e) {
          type = null;
        }
      } else if (data && (data.byteLength || data.size ||
                         data instanceof ArrayBuffer || ArrayBuffer.isView(data) ||
                         typeof data === 'object')) {
        // Binary WS/DC frame: the MWS v3.1.0 control stream uses binary
        // ClientInputEvent frames.  Do not claim a keyboard type from an
        // unparsed binary frame; record "binary" + size only.
        kind = 'binary';
      }
      return {kind, type, size};
    } catch (e) {
      return {kind: null, type: null, size: null};
    }
  };

  const noteSend = (transport, data) => {
    const p = safePacket(data);
    push(obs.sends, {t: now(), transport, kind: p.kind, type: p.type, size: p.size});
  };

  // Native constructor retained; prototype send observation only.
  try {
    const WS = window.WebSocket;
    if (WS && WS.prototype && WS.prototype.send) {
      const origSend = WS.prototype.send;
      WS.prototype.send = function (data) {
        noteSend('ws', data);
        return origSend.apply(this, arguments);
      };
    }
  } catch (e) { /* observer must not break the page */ }

  // Native constructor retained; prototype send observation only.
  try {
    const DC = window.RTCDataChannel;
    if (DC && DC.prototype && DC.prototype.send) {
      const origSend = DC.prototype.send;
      DC.prototype.send = function (data) {
        noteSend('dc', data);
        return origSend.apply(this, arguments);
      };
    }
  } catch (e) { /* observer must not break the page */ }

  window.__vinputObserver = obs;
  window.__vinputObserverSnapshot = () => JSON.parse(JSON.stringify(obs));
})();