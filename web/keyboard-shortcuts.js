// Store physical codes. Keypad digits are aliases only when Num Lock emits digits.
const systemCodes = {
  appWindows: 'ArrowDown', desktopLeft: 'KeyJ', desktopRight: 'KeyL',
  inputSource: 'KeyI', appFullscreen: 'KeyG', captureMenu: 'KeyS',
  nextWindow: 'Backquote', reload: 'KeyR', hideApp: 'KeyH', minimize: 'KeyN',
};
export const systemActions = Object.keys(systemCodes);
export const baseCodes = Object.freeze({
  fullscreen: 'KeyF', keyboardPanel: 'KeyM', previous: 'ArrowLeft', next: 'ArrowRight',
  ...Object.fromEntries(Array.from({length: 9}, (_, i) => ['screen' + (i + 1), 'Digit' + (i + 1)])),
  escape: 'KeyE', previousApp: 'KeyA', capture: 'KeyK', release: 'KeyZ',
  spotlight: 'KeyP', missionControl: 'ArrowUp', ...systemCodes,
});
export const actions = Object.keys(baseCodes);
const optional = new Set(['previousApp', 'capture', 'release', 'spotlight', 'missionControl', ...systemActions]);
// These direct combinations bypass physical remapping, just like the panel.
export const remoteCombos = {
  previousApp: ['MetaLeft','Tab'],
  spotlight: ['MetaLeft','Space'],
  missionControl: ['ControlLeft','ArrowUp'],
  appWindows: ['ControlLeft','ArrowDown'],
  desktopLeft: ['ControlLeft','ArrowLeft'],
  desktopRight: ['ControlLeft','ArrowRight'],
  inputSource: ['ControlLeft','Space'],
  appFullscreen: [['ControlLeft','MetaLeft'],'KeyF'],
  captureMenu: [['ShiftLeft','MetaLeft'],'Digit5'],
  nextWindow: ['MetaLeft','Backquote'],
  reload: ['MetaLeft','KeyR'],
  hideApp: ['MetaLeft','KeyH'],
  minimize: ['MetaLeft','KeyM'],
};
export function availableAction(id, count, mac) {
  if (id === 'previous' || id === 'next') return count > 1;
  if (id.startsWith('screen')) return count > 1 && Number(id.slice(6)) <= count;
  return actions.includes(id);
}

export function remoteCombo(action) {
  const id = Object.keys(remoteCombos).find(name => action[name] === true);
  return remoteCombos[id];
}
const modifiers = [['ctrlKey','Ctrl'], ['altKey','Alt'], ['shiftKey','Shift'], ['metaKey','Win']];
const keyPattern = /^(Key[A-Z]|Digit[0-9]|F(?:[1-9]|1[0-9]|2[0-4])|Arrow(?:Left|Right|Up|Down)|Space|Tab|Enter|Home|End|PageUp|PageDown|Backspace|Delete|Backquote|Minus|Equal|BracketLeft|BracketRight|Backslash|Semicolon|Quote|Comma|Period|Slash)$/;

export function validBinding(value) {
  if (typeof value !== 'string' || value.length > 48) return false;
  const parts = value.split('+');
  const code = parts.pop();
  return keyPattern.test(code) && parts.some(m => m !== 'Shift') &&
    parts.join('+') === modifiers.map(m => m[1]).filter(m => parts.includes(m)).join('+') &&
    !['Ctrl+Alt+Delete','Win+KeyL'].includes(value);
}

export function chord(event) {
  let code = event.code;
  if (/^Numpad[0-9]$/.test(code) && (event.key == null || event.key === code.slice(-1)))
    code = 'Digit' + code.slice(-1);
  return [...modifiers.filter(([flag]) => event[flag]).map(m => m[1]), code].join('+');
}

export function label(value, mac = false) {
  const physical = value.replace('+Backquote', '+`').replace(/\+(Key|Digit)([A-Z0-9])$/, '+$2').replace('+ArrowLeft','+←').replace('+ArrowRight','+→')
    .replace('+ArrowUp','+↑').replace('+ArrowDown','+↓');
  if (!mac) return physical;
  return physical.split('+').map(token => ({Ctrl:'⌃', Alt:'⌥', Shift:'⇧', Win:'⌘'})[token] || token).join(' ');
}

export function defaultBinding(id, prefix = 'Ctrl+Alt', legacy = false, mac = false) {
  return {
    chord: id === 'nextWindow' ? 'Alt+Backquote' :
      (prefix === 'off' ? 'Ctrl+Alt' : prefix) + '+' + (id === 'spotlight' && legacy ? 'Space' : baseCodes[id]),
    enabled: prefix !== 'off' && (!optional.has(id) || (legacy && ['previousApp','capture','release'].includes(id))),
    auto: false,
  };
}

export function binding(keys, id) {
  return keys.bindings?.[id] ?? defaultBinding(id, keys.prefix);
}

export function conflict(keys, id, value) {
  return actions.find(other => other !== id && binding(keys, other).enabled && binding(keys, other).chord === value);
}

// These are advisories. A browser cannot probe OS reservations. Actual
// duplicates (including dormant display slots) are rejected by editBinding.
export function bindingRisk(value, mac, keys) {
  if (mac ? /^(Win\+(Tab|Space|KeyQ)|Shift\+Win\+(Tab|Digit[345])|Ctrl\+(Space|Arrow(Up|Down|Left|Right)|Win\+Key[QF]))$/.test(value)
          : /^(.*Win\+|Alt\+(F4|Tab|Shift\+Tab)$|Ctrl\+(Alt\+Delete|Shift\+Escape|Escape)$)/.test(value))
    return 'systemRisk';
  if ((mac ? /^(Shift\+)?Win\+(Key[FLNQRTW]|Digit[1-9]|Bracket(Left|Right))$/ :
      /^Ctrl\+(Shift\+)?(Key[FLNRTW]|Digit[1-9]|Tab|PageUp|PageDown)$/).test(value) ||
      /^Alt\+Arrow(Left|Right)$/.test(value)) return 'browserRisk';
  if (/^Alt\+(Shift\+)?Tab$/.test(value) && (mac ? keys.optionTab : keys.altTab) !== false)
    return 'cycleRisk';
  return null;
}

export function composing(e) {
  return e.isComposing || e.keyCode === 229;
}

export function protectedAlt(e, held, keys, mac = false) {
  // Some Mac engines report Option as AltGraph. Preserve physical Option
  // shortcuts, including right Option, without applying Windows AltGr rules.
  if (mac) return e.key === 'AltGraph';
  if (e.getModifierState?.('AltGraph') || e.key === 'AltGraph') return true;
  if (!held.has('AltRight') && e.code !== 'AltRight') return false;
  return keys.altGr === 'protect' || (keys.altGr !== 'both' && typeof e.getModifierState !== 'function');
}

export function matchAction(event, keys, locked = false, mac = false, count = 9) {
  if (composing(event) || event.key === 'AltGraph' || (!mac && event.getModifierState?.('AltGraph'))) return null;
  const physical = chord(event);
  return actions.find(id => {
    if (!availableAction(id, count, mac)) return false;
    const b = binding(keys, id);
    return b.enabled && !(locked && b.auto) && b.chord === physical;
  }) || null;
}

export function shortcut(event, keys, displays, currentId, locked = false, mac = false) {
  const id = matchAction(event, keys, locked, mac, displays.length);
  if (!id) return null;
  if (id === 'escape') return { remoteKey: 'Escape' };
  if (id.startsWith('screen')) {
    const display = displays[Number(id.slice(6)) - 1];
    return display && displays.length > 1 ? { display } : null;
  }
  if (id === 'previous' || id === 'next') {
    const i = displays.findIndex(d => d.id === currentId);
    if (i < 0 || displays.length < 2) return null;
    return { display: displays[(i + (id === 'next' ? 1 : -1) + displays.length) % displays.length] };
  }
  return { [id]: true };
}

export function prefixState(event, keys, locked, count = 9, mac = false) {
  const pressed = modifiers.filter(([flag]) => event[flag]).map(m => m[1]);
  if (!pressed.length) return null;
  let partial = false;
  for (const id of actions) {
    if (!availableAction(id, count, mac)) continue;
    const b = binding(keys, id);
    if (!b.enabled || (locked && b.auto)) continue;
    const parts = b.chord.split('+').slice(0, -1);
    if (pressed.every(p => parts.includes(p))) {
      if (pressed.length === parts.length) return 'complete';
      partial = true;
    }
  }
  return partial ? 'partial' : null;
}
