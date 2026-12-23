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
    if (source && (mac || keys.altTab !== 'native') && !['Tab','ArrowLeft','ArrowRight','ShiftLeft','ShiftRight',source].includes(code)) restore();
    if (source || event.repeat) return;
    source = switchSource(event, state.held, keys, mac);
    if (source) state.retarget(source, source.replace('Alt', 'Meta'));
  }
  return { update, restore, active: () => source, reset: () => { source = null; },
    mapping: () => source ? { ...keys.map, [source]: 'Meta' } : keys.map };
}

// Only the latest gesture owns the toolbar indicator. A late receipt must
// match both the WebRTC session and that exact non-repeat Command-Tab.
export function switchDelivery(report, timeoutMs = 3000) {
  let sequence = 0;
  let pending = null;
  function reset() {
    clearTimeout(pending?.timer);
    pending = null;
  }
  function send(session, event, numbered) {
    reset();
    const id = sequence = (sequence + 1) >>> 0 || 1;
    const sent = session?.sendInput(numbered ? {...event, switchId:id} : event) ?? false;
    if (!sent || !numbered) {
      report(sent ? 'appLegacy' : 'notSent');
      return sent;
    }
    report('appPending');
    pending = {id, session, timer:setTimeout(() => {
      if (pending?.id !== id) return;
      pending = null;
      report('appUnknown');
    }, timeoutMs)};
    return true;
  }
  function received(session, id) {
    if (!pending || session !== pending.session || id !== pending.id) return;
    reset();
    report('appReceived');
  }
  return {send, received, reset};
}
