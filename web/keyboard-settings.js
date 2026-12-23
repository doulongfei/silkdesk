import { sources } from './keyboard-mapping.js';
import { actions, defaultBinding, validBinding, binding, conflict } from './keyboard-shortcuts.js';

const storageKey = 'tailremote.desktopKeys.v2';
const oldKey = 'tailremote.desktopKeys.v1';
export function defaultSwap(stored, platform) {
  return stored == null ? /^Win/i.test(platform) : stored === '1';
}

function cleanMap(map) {
  const result = {};
  for (const code of sources) {
    if (['Meta','Control','Alt'].includes(map?.[code])) result[code] = map[code];
  }
  return result;
}

function sanitize(saved, legacy, mac = false) {
  const out = { prefix: 'Ctrl+Alt', map: {} };
  if (!saved || typeof saved !== 'object' || Array.isArray(saved)) return out;
  if (['Ctrl+Alt','Ctrl+Shift','off'].includes(saved.prefix)) out.prefix = saved.prefix;
  if (saved.optionTab === false) out.optionTab = false;
  if (saved.macSwap === true) out.macSwap = true;
  if (saved.capture === false) out.capture = false;
  if (saved.altTab === false || saved.altTab === 'native') out.altTab = saved.altTab;
  if (['both','protect','text'].includes(saved.altGr)) out.altGr = saved.altGr;
  if (saved.custom === true) out.custom = true;
  out.map = cleanMap(saved.map);
  if (!out.custom && saved.developer === true) {
    out.developer = true;
    out.map = {ControlRight:'Control'};
  }
  if (typeof saved.savedLayout?.swap === 'boolean') {
    out.savedLayout = { swap:saved.savedLayout.swap, map:cleanMap(saved.savedLayout.map) };
  }
  if (legacy || saved.bindings) {
    out.bindings = {};
    const used = new Set();
    // User recordings win against newly introduced defaults, even for
    // displays that are currently disconnected.
    const recorded = id => !legacy && validBinding(saved.bindings?.[id]?.chord);
    for (const id of [...actions.filter(recorded), ...actions.filter(id => !recorded(id))]) {
      const item = saved.bindings?.[id];
      const b = recorded(id) ?
        { chord: item.chord, enabled: item.enabled === true, auto: id === 'escape' && item.auto === true } :
        defaultBinding(id, out.prefix, legacy, mac && !legacy);
      if (used.has(b.chord)) b.enabled = false;
      if (b.enabled) used.add(b.chord);
      out.bindings[id] = b;
    }
  }
  return out;
}

export function readKeys(mac = false) {
  return loadKeys(mac);
}

function loadKeys(mac) {
  try {
    const current = localStorage.getItem(storageKey);
    if (current != null) return sanitize(JSON.parse(current), false, mac);
    const old = JSON.parse(localStorage.getItem(oldKey) || 'null');
    const migrated = sanitize(old, true);
    if (old) saveKeys(migrated);
    return migrated;
  } catch { return sanitize(null); }
}

export function saveKeys(settings) {
  try { localStorage.setItem(storageKey, JSON.stringify(settings)); return true; }
  catch { return false; }
}

// Stage changes before committing. A failed recording must not change the old chord.
export function editBinding(keys, id, change) {
  if (!actions.includes(id)) return 'invalid';
  const next = { ...binding(keys, id), ...change };
  if (!validBinding(next.chord)) return 'invalid';
  const duplicate = next.enabled && conflict(keys, id, next.chord);
  if (duplicate) return duplicate;
  (keys.bindings ??= {})[id] = next;
  return null;
}
