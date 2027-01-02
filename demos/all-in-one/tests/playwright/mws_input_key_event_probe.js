// Focused-harness DOM dispatch probe (separate from the transport observer).
// The MWS SimulatedKeyboard constructs KeyboardEvent objects and passes them
// directly to its listeners (it does not DOM-dispatch them), so a document
// key listener cannot observe that dispatch.  This wrapping constructor delegates
// to the native constructor, preserves the prototype/statics, and counts
// keydown/keyup constructions only (no key values/auth/payload).
(() => {
  if (window.__vinputKeyEventProbe) return;
  const obs = {keydown: 0, keyup: 0, byType: {}, max: 500};
  const Orig = window.KeyboardEvent;
  function ProbableKeyboardEvent(type, init) {
    if (type === 'keydown') obs.keydown++;
    else if (type === 'keyup') obs.keyup++;
    obs.byType[type] = (obs.byType[type] || 0) + 1;
    return new Orig(type, init);
  }
  ProbableKeyboardEvent.prototype = Orig.prototype;
  Object.getOwnPropertyNames(Orig).forEach((name) => {
    if (name !== 'prototype') {
      try { ProbableKeyboardEvent[name] = Orig[name]; } catch (e) { /* ignore */ }
    }
  });
  window.KeyboardEvent = ProbableKeyboardEvent;
  window.__vinputKeyEventProbe = obs;
  window.__vinputKeyEventProbeSnapshot = () => JSON.parse(JSON.stringify(obs));
})();