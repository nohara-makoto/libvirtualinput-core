// Focused-harness DOM key-contract probe (separate from the transport observer).
// Records, for real mousedown/mouseup/click events whose target is an on-screen
// key: the key label and phase.  It also counts the listeners the MWS source
// attaches to those buttons (simulated_keyboard.ts uses mousedown/mouseup),
// without storing key values/auth/payload.  This distinguishes "the real mouse
// click reached the key" from "the source listener/input/transport did not run".
(() => {
  if (window.__vinputKeyProbe) return;
  const now = () => Math.round(performance.now());
  const obs = {events: [], listenerCounts: {}, max: 500};
  const push = (arr, item) => { if (arr.length < obs.max) arr.push(item); };
  const keyLabel = (el) => {
    const b = el && el.closest ? el.closest('.stream-keyboard-simulated-key') : null;
    return b ? (b.textContent || '').trim().slice(0, 40) : null;
  };
  const onEvent = (e) => {
    const label = keyLabel(e.target);
    if (label == null) return;
    push(obs.events, {t: now(), type: e.type, label});
  };
  document.addEventListener('mousedown', onEvent, true);
  document.addEventListener('mouseup', onEvent, true);
  document.addEventListener('click', onEvent, true);

  // Count source listeners attached to key buttons, without invoking them.
  try {
    const origAdd = EventTarget.prototype.addEventListener;
    EventTarget.prototype.addEventListener = function (type, listener, options) {
      try {
        if (this && this.classList && this.classList.contains('stream-keyboard-simulated-key')) {
          const label = (this.textContent || '').trim().slice(0, 40);
          obs.listenerCounts[label] = obs.listenerCounts[label] || {};
          obs.listenerCounts[label][type] = (obs.listenerCounts[label][type] || 0) + 1;
        }
      } catch (e) { /* probe only */ }
      return origAdd.apply(this, arguments);
    };
  } catch (e) { /* probe only */ }

  window.__vinputKeyProbe = obs;
  window.__vinputKeyProbeSnapshot = () => JSON.parse(JSON.stringify(obs));
})();