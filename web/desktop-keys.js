import { modifierBits, swapCodes, swapModBits } from './input-soft-keyboard.js';

const storageKey = 'tailremote.desktopKeys.v1';
const targets = ['Control', 'Alt', 'Meta'];
export const sources = targets.flatMap(key => [key + 'Left', key + 'Right']);
export const prefixes = ['Ctrl+Alt', 'Ctrl+Shift', 'off'];

// Preserve both explicit legacy values. Only new Windows -> Mac sessions default to swap.
export function defaultSwap(stored, platform) {
  return stored == null ? /^Win/i.test(platform) : stored === '1';
}

export function readKeys() {
  const settings = { prefix: prefixes[0], map: {} };
  try {
    const saved = JSON.parse(localStorage.getItem(storageKey));
    if (saved?.altTab === false) settings.altTab = false;
    if (saved?.capture === false) settings.capture = false;
    if (prefixes.includes(saved?.prefix)) settings.prefix = saved.prefix;
    for (const source of sources) {
      const target = saved?.map?.[source];
      if (targets.includes(target)) settings.map[source] = target;
    }
  } catch { /* Private windows can block storage. Keep working in memory. */ }
  return settings;
}

export function saveKeys(settings) {
  try { localStorage.setItem(storageKey, JSON.stringify(settings)); } catch {}
}

export function mappedKey(code, map, swap) {
  // An explicit side-specific override takes precedence over the global swap.
  const target = map?.[code];
  if (target && sources.includes(code)) return target + (code.endsWith('Right') ? 'Right' : 'Left');
  return (swap && swapCodes[code]) || code;
}

export function mappedFlags(flags, held, map, swap) {
  if (!map) return swap ? swapModBits(flags) : flags;
  let out = flags & ~14;
  for (const name of targets) {
    const left = name + 'Left', right = name + 'Right';
    if (!(flags & modifierBits[left])) continue;
    // A pointer event can arrive without a preceding physical keydown.
    if (!held.has(right) || held.has(left)) out |= modifierBits[mappedKey(left, map, swap)];
    if (held.has(right)) out |= modifierBits[mappedKey(right, map, swap)];
  }
  return out;
}

export function shortcut(event, prefix, displays, currentId) {
  if (prefix === 'off' || !event.ctrlKey || event.metaKey || event.isComposing ||
      event.keyCode === 229 || event.getModifierState?.('AltGraph')) return null;
  if (event.altKey !== (prefix === 'Ctrl+Alt') || event.shiftKey !== (prefix === 'Ctrl+Shift')) return null;
  if (event.code === 'KeyE') return { remoteKey: 'Escape' };
  if (event.code === 'KeyA') return { previousApp: true };
  if (event.code === 'KeyK') return { capture: true };
  if (event.code === 'KeyZ') return { release: true };
  if (event.code === 'KeyM') return { keyboardPanel: true };
  if (event.code === 'KeyF') return { fullscreen: true };
  if (displays.length < 2) return null;
  const index = displays.findIndex(d => d.id === currentId);
  if (index < 0) return null;
  let target;
  if (/^Digit[1-9]$/.test(event.code)) target = displays[Number(event.code.slice(-1)) - 1];
  if (event.code === 'ArrowLeft') target = displays[(index + displays.length - 1) % displays.length];
  if (event.code === 'ArrowRight') target = displays[(index + 1) % displays.length];
  return target ? { display: target } : null;
}

// F11 belongs to Chrome/Edge on a PC. Use the explicit send-key control for
// the remote Mac's F11, even when the browser owns its fullscreen gesture.
export function browserFullscreenKey(event, apple, desktop) {
  return desktop && !apple && event.code === 'F11' && !event.altKey &&
    !event.ctrlKey && !event.shiftKey && !event.metaKey && !event.isComposing;
}

// Keyboard Lock is optional even in a secure context. Keep a generation for
// permission prompts that finish after an exit or a new fullscreen request.
export function keyboardLockController(onState) {
  let version = 0;
  return async (active, keyboard, secure) => {
    const current = ++version;
    if (!active) {
      try { keyboard?.unlock?.(); } catch {}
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

// Only handle an Alt+Tab chord actually delivered to the viewer. Right Alt
// and IME events remain available for alternate keyboard layouts.
export function macSwitcher(event, held, settings) {
  return settings.altTab !== false && !settings.map?.AltLeft && event.code === 'Tab' && event.altKey &&
    held.has('AltLeft') && !held.has('AltRight') && !event.ctrlKey && !event.metaKey &&
    !event.isComposing && event.keyCode !== 229 && !event.getModifierState?.('AltGraph');
}
