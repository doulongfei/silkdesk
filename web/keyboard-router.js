import { modifierBits } from './input-soft-keyboard.js';
import { browserFullscreenKey } from './desktop-keys.js';
import { shortcut, prefixState, composing, protectedAlt } from './keyboard-shortcuts.js';
import { appSwitcher } from './keyboard-switcher.js';

export function keyboardRouter({ state, keys, apple, desktop, host, display, locked,
  runShortcut, panelOpen, releaseAll, keyTap }) {
  const local = new Set();
  const switcher = appSwitcher(state, keys);
  let altGraph = false;

  function route(event, code, down) {
    const active = desktop();
    const consume = () => { event.preventDefault(); return 'handled'; };
    if (browserFullscreenKey(event, apple, active)) {
      if (document.fullscreenElement) {
        if (down && !event.repeat) document.exitFullscreen?.()?.catch?.(() => {});
        return consume();
      }
      return 'handled';
    }
    if (local.has(code)) {
      if (!down || !event.repeat) local.delete(code);
      if (!down || event.repeat) return consume();
    }
    if ((panelOpen() || composing(event)) && (active || code === 'Escape')) {
      if (down && state.held.size) releaseAll();
      if (down || !state.held.has(code)) return 'handled';
    }
    if (down && event.repeat && !state.held.has(code) && (active || code === 'Escape')) return consume();
    if (!active) return null;
    if (code === 'AltRight') altGraph = down && protectedAlt(event, state.held, keys);
    const protectedKey = altGraph || protectedAlt(event, state.held, keys);
    if (down && runShortcut && !event.repeat && !protectedKey && !state.held.has(code)) {
      const action = shortcut(event, keys, host().displays || [], display?.()?.id, locked());
      if (action) {
        local.add(code);
        releaseAll();
        if (action.remoteKey) keyTap(action.remoteKey);
        else runShortcut(action);
        return consume();
      }
    }
    if (!apple && !protectedKey) switcher.update(event, down, code);
    if (!down || event.repeat || apple || protectedKey || !modifierBits[code]) return null;
    const prefix = prefixState(event, keys, locked());
    if (prefix) return prefix;
    return code.startsWith('Alt') && keys.altTab !== false ? 'partial' : null;
  }
  return {
    route, mapping: () => desktop() ? switcher.mapping() : null,
    reset() { altGraph = false; switcher.reset(); },
  };
}
