// Shared exports for the desktop viewer and its contract tests.
export { mappedFlags, mappedKey, sources } from './keyboard-mapping.js';
export { defaultSwap, readKeys, saveKeys } from './keyboard-settings.js';
export { shortcut } from './keyboard-shortcuts.js';
export { macSwitcher } from './keyboard-switcher.js';

// F11 belongs to Chrome/Edge on a PC. Use the explicit send-key control for
// the remote Mac's F11, even when the browser owns its fullscreen gesture.
export function browserFullscreenKey(event, apple, desktop) {
  return desktop && !apple && event.code === 'F11' && !event.altKey &&
    !event.ctrlKey && !event.shiftKey && !event.metaKey && !event.isComposing;
}

// Keyboard Lock is optional even in a secure context. Keep a generation for
// permission prompts that finish after an exit or a new fullscreen request.
export function keyboardLockController(onState, onUnlockFailure) {
  let version = 0;
  return async (active, keyboard, secure) => {
    const current = ++version;
    if (!active) {
      try { keyboard.unlock(); } catch { onUnlockFailure?.(); }
      onState('off');
      return;
    }
    if (!secure || typeof keyboard?.lock !== 'function') {
      onState('unavailable');
      return;
    }
    onState('pending');
    try {
      await keyboard.lock();
      if (current === version) onState('locked');
    } catch {
      if (current === version) onState('rejected');
    }
  };
}
