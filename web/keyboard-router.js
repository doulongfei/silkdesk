import { modifierBits } from './input-soft-keyboard.js';
import { browserFullscreenKey } from './desktop-keys.js';
import { keyboardClient } from './keyboard-client.js';
import { remoteCombo, matchAction, shortcut, prefixState, composing, protectedAlt } from './keyboard-shortcuts.js';
import { mappedKey } from './keyboard-mapping.js';
import { keyboardState } from './keyboard-state.js';
import { keyboardNormalizer } from './keyboard-normalizer.js';
import { appSwitcher } from './keyboard-switcher.js';

export function keyboardRouter({ state, keys, client, desktop, host, display, locked,
  runShortcut, panelOpen, releaseAll, releaseModifiers, keyTap, sendText, swap, cancelSwitch, preview = false }) {
  const { apple, windows, mac } = client;
  const local = new Set();
  const switcher = appSwitcher(state, keys, mac);
  const normalizer = keyboardNormalizer(state, keys, windows);
  // A direct action must release the wire chord, without losing which
  // physical sides are still down. Do not replay those during a drag.
  const suspended = new Set();
  let consumed = 0;
  let cancelled = null;
  const physicalMask = event => (event.ctrlKey ? 2 : 0) | (event.altKey ? 4 : 0) |
    (event.shiftKey ? 1 : 0) | (event.metaKey ? 8 : 0);
  function suspend(event, cancel, release = releaseModifiers) {
    const sides = [...suspended, ...state.held].filter(code => modifierBits[code]);
    const source = cancelled || (cancel && switcher.active());
    if (cancel) cancelSwitch(cancel);
    release();
    for (const code of sides) suspended.add(code);
    cancelled = source;
    consumed = physicalMask(event);
  }
  function resume() {
    for (const code of suspended) {
      const target = mappedKey(code, keys.map, swap());
      if (!state.owned(target)) state.defer(target, 0, true);
      state.held.add(code);
      state.physicalToWire.set(code, target);
    }
    suspended.clear();
    consumed = 0;
  }

  function route(event, code, down) {
    const active = desktop();
    const consume = () => { event.preventDefault(); return 'handled'; };
    if (browserFullscreenKey(event, apple, active)) {
      if (document.fullscreenElement) {
        if (!preview && down && !event.repeat) document.exitFullscreen?.()?.catch?.(() => {});
        return consume();
      }
      return 'handled';
    }
    if (local.has(code)) {
      if (!down || !event.repeat) local.delete(code);
      if (!down || event.repeat) return consume();
    }
    if ((panelOpen() || composing(event)) && (active || code === 'Escape')) {
      if (down && (state.held.size || suspended.size || consumed)) releaseAll();
      if (down || !state.held.has(code)) return 'handled';
    }
    if (!active) {
      if (code === 'Escape' && down && event.repeat && !state.held.has(code)) return consume();
      return null;
    }
    const bit = modifierBits[code];
    // Never manufacture a modifier from a browser flag alone. Stale
    // flags cannot resurrect a physical key after focus or transport loss.
    const flags = physicalMask(event);
    for (const side of suspended) {
      if (!(flags & modifierBits[side]) || (side === code && !event.repeat)) suspended.delete(side);
    }
    consumed &= flags;
    if (bit && down && !event.repeat) consumed &= ~bit;
    if (cancelled && (!event.altKey || code === cancelled && !down)) cancelled = null;
    if (windows && code === 'AltRight' && down && suspended.size &&
        (event.key === 'AltGraph' || event.getModifierState?.('AltGraph'))) resume();
    const normalized = normalizer.normalize(event, code, down);
    const protectedKey = normalizer.graph() || protectedAlt(event,
      suspended.size ? new Set([...state.held, ...suspended]) : state.held, keys, mac);
    if (protectedKey) switcher.restore();
    if (normalized) {
      if (normalized === 'text') sendText(event.key);
      return consume();
    }
    if (down && event.repeat && !state.held.has(code)) return consume();
    if (down && runShortcut && !event.repeat && !protectedKey && !state.held.has(code)) {
      const action = shortcut(event, keys, host().displays || [], display?.()?.id, locked(), mac);
      // Cancel while Command is still down, even when Escape came from
      // the fallback chord. Releasing Command first would commit the switch.
      if (switcher.active() && (code === 'Escape' || code === 'Period' || action?.remoteKey === 'Escape')) {
        suspend(event, action?.remoteKey || code);
        local.add(code);
        return consume();
      }
      if (action) {
        if (action.remoteKey || remoteCombo(action)) suspend(event);
        else if (action.display || action.fullscreen) suspend(event, null, releaseAll);
        else releaseAll();
        local.add(code);
        if (action.remoteKey) keyTap(action.remoteKey);
        else runShortcut(action);
        return consume();
      }
    }
    if (down && !event.repeat && !bit && (suspended.size || consumed)) resume();
    if (switcher.active() && bit && !protectedKey && !event.repeat && (bit === 2 || bit === 8)) {
      if (down && prefixState(event, keys, locked(), host().displays?.length ?? 0, mac)) return 'complete';
      if (!down && state.discardPending(code)) return consume();
    }
    if ((!apple || mac) && !protectedKey && !cancelled) switcher.update(event, down, code);
    if (!down || event.repeat || protectedKey || !modifierBits[code]) return null;
    const prefix = prefixState(event, keys, locked(), host().displays?.length ?? 0, mac);
    if (prefix) return prefix;
    if (windows && code === 'ControlLeft') return 'altgr';
    return (!apple || mac) && code.startsWith('Alt') && (mac ? keys.optionTab : keys.altTab) !== false ? 'partial' : null;
  }
  return {
    sendEscape(event) {
      if (switcher.active()) suspend(event, 'Escape');
      else { suspend(event); keyTap('Escape'); }
    },
    // During a view transition handle only local display chords. Never
    // start remote chord timers, restore a wire modifier or transmit text.
    switchOnly(event, code, down) {
      const flags = physicalMask(event);
      for (const side of suspended) {
        if (!(flags & modifierBits[side]) || (!down && side === code)) suspended.delete(side);
      }
      consumed &= flags;
      if (!down) local.delete(code);
      if (panelOpen() || composing(event)) return;
      event.preventDefault();
      if (!down || event.repeat || protectedAlt(event, suspended, keys, mac)) return;
      const action = shortcut(event, keys, host().displays || [], display?.()?.id, locked(), mac);
      if (!action?.display) return;
      local.add(code);
      runShortcut(action);
    },
    route, mapping: () => desktop() ? switcher.mapping() : null,
    flags: mask => normalizer.flags(mask) & ~consumed,
    resumePointer(event) {
      if (!desktop() || (!suspended.size && !consumed)) return;
      const flags = physicalMask(event);
      for (const side of suspended) if (!(flags & modifierBits[side])) suspended.delete(side);
      resume();
    },
    reset(preserveChord = false) {
      // A DOM fullscreen transition or in-place display switch may run a
      // second wire cleanup. Keep the physical prefix only across that cleanup.
      if (!preserveChord) {
        suspended.clear();
        local.clear();
        cancelled = null;
        consumed = 0;
      }
      normalizer.reset();
      switcher.reset();
    },
  };
}

// Private scratch state for the focused probe. Use the same routing and
// dynamic Alt+Tab decisions, without invoking viewer actions or any transport.
export function keyboardProbe(keys, swap, host, locked, display = () => host().displays?.[0]) {
  const state = keyboardState(() => {});
  const client = keyboardClient();
  let action;
  const reset = () => { state.clear(); router.reset(); };
  const record = () => { action = true; };
  const router = keyboardRouter({
    state, keys, desktop: () => true, client, host, display, locked, panelOpen: () => false,
    preview: true, releaseAll: reset, releaseModifiers: reset, runShortcut: record,
    keyTap: record, swap, cancelSwitch: () => {}, sendText: () => {},
  });
  function process(event, down) {
    const code = event.code;
    action = false;
    const prefix = router.route(event, code, down);
    if (prefix === 'handled') return { action: action && matchAction(event, keys, locked(), client.mac) };
    if (!prefix) state.flush();
    const target = mappedKey(code, router.mapping(), swap());
    if (!down) {
      state.held.delete(code);
      state.physicalToWire.delete(code);
      return {};
    }
    if (modifierBits[code]) {
      state.held.add(code);
      state.physicalToWire.set(code, target);
      if (prefix) state.defer(target, 0, prefix === 'complete');
      return {wire:target};
    }
    if (code === 'Tab' || code === 'Escape') return {wire:[...new Set(state.physicalToWire.values()),code].join(' + ')};
    return {};
  }
  return { process, reset };
}
