import { keyboardLockController } from './desktop-keys.js';

// Fullscreen owns the preference override. Focus and transport only suspend it.
export function installCapture({ viewer, settings, onState, releaseKeys, onError, onTransport,
  needsVerification = () => false, requireSession = false, graceMs = 4500 }) {
  let state = 'off';
  let standard = false;
  let shielded = false, unlockFailed = false;
  let override = null;
  let fallback = false;
  let focused = document.hasFocus?.() ?? true;
  let transport = null;
  let resumed = false;
  let leaving = false;
  let gap = false;
  let expiry = null;
  let entering = false;
  let generation = 0;
  function clearExpiry() {
    clearTimeout(expiry);
    expiry = null;
  }
  const active = () => document.fullscreenElement === viewer;
  const enabled = () => override ?? (settings()?.capture !== false);
  const publish = value => {
    if (state === value) return;
    state = value;
    onState(value);
  };
  const lock = keyboardLockController(value => {
    if (value !== 'off') publish(value === 'rejected' && resumed ? 'retry' : value);
  }, () => { unlockFailed = true; });
  const legacy = () => typeof navigator.keyboard?.lock === 'function';
  const engaged = () => ['locked','pending','requested'].includes(state);
  const connected = () => transport ? transport.pc.connectionState === 'connected' : !requireSession;
  const inputOpen = () => transport ? transport.channel.readyState === 'open' : !requireSession;
  const ready = () => connected() && inputOpen();

  function pause(reason) {
    if (state === 'pending' || state === 'locked') {
      unlockFailed = false;
      void lock(false, navigator.keyboard, window.isSecureContext);
    }
    publish(reason);
  }
  function reconcile(retry = false) {
    if (shielded || !active() || leaving) return;
    // Focus, visibility and transport events can precede the first lease tick
    // after sleep. Never request Keyboard Lock using an overdue lease.
    if (needsVerification()) return setShielded(true);
    if (!enabled()) return pause('paused');
    if (!window.isSecureContext) return pause('http');
    if (fallback && !retry) return pause('rejected');
    // A denied request stays denied across subsequent focus and transport
    // events. Only a fresh gesture (or a new fullscreen session) retries it.
    if (!retry && ['rejected','retry','unavailable'].includes(state)) return;
    if (!ready() || document.hidden || !focused) {
      pause('suspended');
      // An option-only lock cannot be released independently. Block input
      // immediately but allow one bounded window for a transient handoff.
      if (standard && !ready()) {
        if (!gap || !graceMs) return leaveStandard();
        if (expiry === null) expiry = setTimeout(() => {
          expiry = null;
          if (active() && standard && enabled() && !ready()) void leaveStandard();
        }, graceMs);
      }
      return;
    }
    if (standard) return publish('requested');
    if (engaged()) return;
    resumed = state === 'suspended' && !retry;
    return lock(true, navigator.keyboard, true);
  }
  // Keep the user's choice for this fullscreen session. Neither a focus event
  // nor a new input channel is sufficient to dismiss a session shield.
  function setShielded(on) {
    if (on === shielded) return;
    shielded = on;
    if (!on) return reconcile();
    ++generation;
    clearExpiry();
    if (engaged()) pause('suspended');
    if (active() && (standard || unlockFailed)) return leaveStandard();
  }
  async function leaveStandard() {
    if (leaving) return;
    leaving = true;
    const token = generation;
    clearExpiry();
    try {
      await document.exitFullscreen();
      if (!active() && token === generation) publish('reenter');
    } catch (err) { onError(err); }
    finally { leaving = false; }
  }
  function sync() {
    releaseKeys('fullscreen');
    focused = document.hasFocus?.() ?? focused;
    if (!active()) {
      clearExpiry();
      override = null;
      standard = fallback = unlockFailed = false;
      return pause(state === 'reenter' ? 'reenter' : 'off');
    }
    return reconcile();
  }

  // A retired channel may emit close after the replacement has connected.
  function bind(pc, channel) {
    transport?.detach(true);
    let lastReady = false;
    const change = () => {
      if (transport?.channel !== channel) return;
      if (lastReady && !ready()) {
        gap = true;
        releaseKeys();
      }
      if (ready()) {
        clearExpiry();
        if (gap) releaseKeys();
        gap = false;
      }
      lastReady = ready();
      onTransport?.();
      reconcile();
    };
    const events = [[pc,'connectionstatechange'],[channel,'open'],[channel,'closing'],[channel,'close']];
    function detach(replacing = false) {
      if (transport?.channel !== channel) return;
      for (const [target, type] of events) target.removeEventListener(type, change);
      releaseKeys();
      gap = replacing && (lastReady || gap);
      transport = null;
      onTransport?.();
      reconcile();
    }
    transport = { pc, channel, detach };
    for (const [target, type] of events) target.addEventListener(type, change);
    change();
    return detach;
  }
  async function enter(manual = false) {
    if (shielded || entering || leaving || active() || needsVerification()) return;
    const token = ++generation;
    entering = true;
    try {
      await request(manual, token);
    } finally {
      entering = false;
      // The OS permission dialog can outlive an idle lock or page exit.
      if (token !== generation && active()) await document.exitFullscreen();
    }
  }
  async function request(manual, token) {
    override = manual ? true : null;
    standard = fallback = unlockFailed = false;
    if (enabled() && window.isSecureContext && !legacy() && ready() && focused && !document.hidden) {
      try {
        await viewer.requestFullscreen({ get keyboardLock() { standard = true; return 'browser'; } });
        return;
      } catch (error) {
        standard = false;
        if (!['TypeError','NotSupportedError','NotAllowedError','SecurityError'].includes(error.name)) throw error;
        fallback = true;
      }
    }
    if (token === generation) await viewer.requestFullscreen();
  }
  async function release(exit = false) {
    ++generation;
    clearExpiry();
    override = false;
    releaseKeys();
    pause(active() ? 'paused' : 'off');
    if (active() && !leaving && (exit || standard)) await document.exitFullscreen();
  }
  async function toggle(force) {
    if (shielded) return;
    try {
      if (force === false || (force == null && engaged())) return await release();
      if (!active()) return await enter(true);
      override = true;
      fallback = false;
      if (window.isSecureContext && !legacy()) {
        releaseKeys();
        return await leaveStandard();
      }
      await reconcile(true);
    } catch (err) { onError(err); }
  }
  window.addEventListener('blur', () => { focused = false; reconcile(); });
  window.addEventListener('focus', () => { focused = true; reconcile(); });
  document.addEventListener?.('visibilitychange', () => {
    focused = document.hasFocus?.() ?? focused;
    reconcile();
  });
  window.addEventListener('pagehide', () => { void release(true).catch(onError); });
  return { bind, enter, sync, release, setShielded, toggle, engaged, connected, inputOpen, ready, inGap: () => gap, status: () => state };
}
