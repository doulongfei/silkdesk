import { modifierBits, swapCodes, swapModBits } from './input-soft-keyboard.js';

const storageKey = 'tailremote.desktopKeys.v1';
const targets = ['Control', 'Alt', 'Meta'];
export const sources = targets.flatMap(key => [key + 'Left', key + 'Right']);
export const prefixes = ['Ctrl+Alt', 'Ctrl+Shift', 'off'];

export function readKeys() {
  const settings = { prefix: prefixes[0], map: {} };
  try {
    const saved = JSON.parse(localStorage.getItem(storageKey));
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
