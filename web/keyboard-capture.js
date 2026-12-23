import { keyboardLockController } from './desktop-keys.js';

// F11 is browser UI, not a Fullscreen API session. Never claim that an
// unknown requestFullscreen option was honored just because the call resolved.
export function installCapture({ viewer, settings, onState, releaseKeys, onError }) {
  let state = 'off';
  let standard = false;
  let suspended = false;
  const publish = value => {
    state = value;
    onState(value);
  };
  const lock = keyboardLockController(publish);
  const enabled = () => settings()?.capture !== false && !suspended;
  function sync() {
    releaseKeys();
    if (document.fullscreenElement !== viewer) {
      suspended = false;
      standard = false;
      return lock(false, navigator.keyboard, window.isSecureContext);
    }
    if (!enabled()) {
      void lock(false, navigator.keyboard, window.isSecureContext);
      return publish('paused');
    }
    if (standard) return publish('requested');
    if (!window.isSecureContext) return publish('http');
    return lock(true, navigator.keyboard, true);
  }
  async function enter() {
    standard = false;
    suspended = false;
    if (enabled() && window.isSecureContext && !navigator.keyboard?.lock) {
      // Unsupported dictionary members are ignored by older browsers.
      try {
        await viewer.requestFullscreen({ get keyboardLock() { standard = true; return 'browser'; } });
      } catch (error) {
        standard = false;
        if (!['TypeError', 'NotSupportedError'].includes(error.name)) throw error;
        await viewer.requestFullscreen();
      }
    } else await viewer.requestFullscreen();
  }
  async function release(exit = false) {
    suspended = true;
    releaseKeys();
    void lock(false, navigator.keyboard, window.isSecureContext);
    if (document.fullscreenElement === viewer) {
      publish('paused');
      if (exit || standard) await document.exitFullscreen();
    }
  }
  async function toggle(force) {
    try {
      if (force === false || (force == null && ['locked', 'requested', 'pending'].includes(state))) {
        await release();
      } else {
        suspended = false;
        if (document.fullscreenElement !== viewer) await enter();
        else await sync();
      }
    } catch (err) { onError(err); }
  }
  window.addEventListener('pagehide', () => { void release(true).catch(onError); });
  return { enter, sync, release, toggle, status: () => state };
}
