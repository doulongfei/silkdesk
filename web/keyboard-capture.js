import { keyboardLockController } from './desktop-keys.js';

// Fullscreen owns the preference override. Focus and transport only suspend it.
export function installCapture({ viewer, settings, onState, releaseKeys, onError, onTransport, requireSession = false }) {
  let state = 'off';
  let standard = false;
  let override = null;
  let fallback = false;
  let focused = document.hasFocus?.() ?? true;
  let transport = null;
  let resumed = false;
  let leaving = false;
  const active = () => document.fullscreenElement === viewer;
  const enabled = () => override ?? (settings()?.capture !== false);
  const publish = value => {
    if (state === value) return;
    state = value;
    onState(value);
  };
  const lock = keyboardLockController(value => {
    if (value !== 'off') publish(value === 'rejected' && resumed ? 'retry' : value);
  });
  const legacy = () => typeof navigator.keyboard?.lock === 'function';
  const engaged = () => ['locked','pending','requested'].includes(state);
  const connected = () => transport ? transport.pc.connectionState === 'connected' : !requireSession;
  const inputOpen = () => transport ? transport.channel.readyState === 'open' : !requireSession;
  const ready = () => connected() && inputOpen();

  function pause(reason) {
    if (state === 'pending' || state === 'locked') void lock(false, navigator.keyboard, window.isSecureContext);
    publish(reason);
  }
  function reconcile(retry = false) {
    if (!active() || leaving) return;
    if (!enabled()) return pause('paused');
    if (!window.isSecureContext) return pause('http');
    if (fallback && !retry) return pause('rejected');
    // A denied request stays denied across subsequent focus and transport
    // events. Only a fresh gesture (or a new fullscreen session) retries it.
    if (!retry && ['rejected','retry','unavailable'].includes(state)) return;
    if (!ready() || document.hidden || !focused) {
      // Option-only locks live until fullscreen exits. A disconnected viewer
      // must not retain that lock. Preserve fullscreen during a mere blur.
      if (standard && !ready()) {
        pause('suspended');
        return leaveStandard();
      }
      return pause('suspended');
    }
    if (standard) return publish('requested');
    if (engaged()) return;
    resumed = state === 'suspended' && !retry;
    return lock(true, navigator.keyboard, true);
  }
  async function leaveStandard() {
    if (leaving) return;
    leaving = true;
    try {
      await document.exitFullscreen();
      if (!active()) publish('reenter');
    } catch (err) { onError(err); }
    finally { leaving = false; }
  }
  function sync() {
    releaseKeys();
    focused = document.hasFocus?.() ?? focused;
    if (!active()) {
      override = null;
      standard = fallback = false;
      return pause(state === 'reenter' ? 'reenter' : 'off');
    }
    return reconcile();
  }

  // A retired channel may emit close after the replacement has connected.
  function bind(pc, channel) {
    transport?.detach();
    let lastReady = ready();
    const change = () => {
      if (transport?.channel !== channel) return;
      if (lastReady && !ready()) releaseKeys();
      lastReady = ready();
      onTransport?.();
      reconcile();
    };
    const events = [[pc,'connectionstatechange'],[channel,'open'],[channel,'closing'],[channel,'close']];
    function detach() {
      if (transport?.channel !== channel) return;
      for (const [target, type] of events) target.removeEventListener(type, change);
      transport = null;
      onTransport?.();
      releaseKeys();
      reconcile();
    }
    transport = { pc, channel, detach };
    for (const [target, type] of events) target.addEventListener(type, change);
    change();
    return detach;
  }
  async function enter(manual = false) {
    override = manual ? true : null;
    standard = fallback = false;
    if (enabled() && window.isSecureContext && !legacy() && ready()) {
      try {
        await viewer.requestFullscreen({ get keyboardLock() { standard = true; return 'browser'; } });
        return;
      } catch (error) {
        standard = false;
        if (!['TypeError','NotSupportedError','NotAllowedError','SecurityError'].includes(error.name)) throw error;
        fallback = true;
      }
    }
    await viewer.requestFullscreen();
  }
  async function release(exit = false) {
    override = false;
    releaseKeys();
    pause(active() ? 'paused' : 'off');
    if (active() && (exit || standard)) await document.exitFullscreen();
  }
  async function toggle(force) {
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
  return { bind, enter, sync, release, toggle, engaged, connected, inputOpen, ready, status: () => state };
}
