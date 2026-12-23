import { keyboardLockController } from './desktop-keys.js';

// The persistent preference only selects the initial policy of a new session.
// A manual request/release lasts until the viewer leaves fullscreen.
export function installCapture({ viewer, settings, onState, releaseKeys, onError }) {
  let state = 'off';
  let standard = false;
  let override = null;
  let refocus = false;
  let fallback = false;
  const active = () => document.fullscreenElement === viewer;
  const enabled = () => override ?? (settings()?.capture !== false);
  const publish = value => { state = value; onState(value); };
  const lock = keyboardLockController(publish);
  const unlock = () => lock(false, navigator.keyboard, window.isSecureContext);
  const legacy = () => typeof navigator.keyboard?.lock === 'function';
  const engaged = () => ['locked', 'pending', 'requested'].includes(state);
  function sync() {
    releaseKeys();
    refocus = false;
    if (!active()) {
      override = null;
      standard = fallback = false;
      return unlock();
    }
    if (!enabled()) {
      void unlock();
      return publish('paused');
    }
    if (!window.isSecureContext) return publish('http');
    if (fallback) return publish('rejected');
    // Browsers can read the option and still keep reserved shortcuts.
    if (standard) return publish('requested');
    return lock(true, navigator.keyboard, true);
  }
  async function enter(manual = false) {
    override = manual ? true : null;
    standard = fallback = false;
    if (enabled() && window.isSecureContext && !legacy()) {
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
    refocus = false;
    releaseKeys();
    void unlock();
    if (active()) {
      publish('paused');
      if (exit || standard) await document.exitFullscreen();
    }
  }
  async function toggle(force) {
    try {
      if (force === false || (force == null && engaged())) return await release();
      if (!active()) return await enter(true);
      override = true;
      fallback = false;
      if (window.isSecureContext && !legacy()) {
        // A fullscreen option cannot be added to an existing session by lock().
        // A separate click supplies fresh transient activation after exit.
        releaseKeys();
        await document.exitFullscreen();
        if (!active()) publish('reenter');
        return;
      }
      await sync();
    } catch (err) { onError(err); }
  }
  window.addEventListener('blur', () => {
    if (active() && enabled() && (state === 'locked' || state === 'pending')) refocus = true;
  });
  window.addEventListener('focus', () => {
    if (refocus && active() && enabled() && engaged() && legacy()) {
      refocus = false;
      void lock(true, navigator.keyboard, window.isSecureContext);
    }
  });
  window.addEventListener('pagehide', () => { void release(true).catch(onError); });
  return { enter, sync, release, toggle, engaged, status: () => state };
}
