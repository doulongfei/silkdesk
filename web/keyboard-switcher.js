import { composing, protectedAlt } from './keyboard-shortcuts.js';

export function switchSource(event, held, settings, mac = false) {
  if ((mac ? settings.optionTab : settings.altTab) === false || event.code !== 'Tab' || !event.altKey ||
      event.ctrlKey || event.metaKey || composing(event) || protectedAlt(event, held, settings, mac)) return null;
  const side = held.has('AltLeft') ? 'AltLeft' : held.has('AltRight') ? 'AltRight' : null;
  if (!side || (held.has('AltLeft') && held.has('AltRight'))) return null;
  const explicit = settings.map?.[side];
  return !explicit || explicit === 'Alt' ? side : null;
}

export function macSwitcher(event, held, settings) {
  return Boolean(switchSource(event, held, settings));
}

export function appSwitcher(state, keys, mac = false) {
  let source = null;
  function restore() {
    if (!source) return;
    state.retarget(source, source);
    source = null;
  }
  function update(event, down, code) {
    if (!down) {
      if (source === code) source = null;
      return;
    }
    if (source && (mac || keys.altTab !== 'native') && !['Tab','ShiftLeft','ShiftRight',source].includes(code)) restore();
    if (source || event.repeat) return;
    source = switchSource(event, state.held, keys, mac);
    if (source) state.retarget(source, source.replace('Alt', 'Meta'));
  }
  return { update, restore, reset: () => { source = null; },
    mapping: () => source ? { ...keys.map, [source]: 'Meta' } : keys.map };
}
