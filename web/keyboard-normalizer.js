// Windows can precede an explicit AltGraph with a synthetic left Ctrl.
// Never swallow ordinary Ctrl+right Alt or a Ctrl already sent to the host.
export function keyboardNormalizer(state, keys, windows) {
  let candidate = null;
  let synthetic = false;
  let graph = false;
  let textMode = false;
  const textKeys = new Set();
  function reset() {
    candidate = null;
    synthetic = graph = textMode = false;
    textKeys.clear();
  }
  function normalize(event, code, down) {
    if (!windows) return null;
    const previous = candidate;
    candidate = null;
    if (code === 'ControlLeft') {
      if (synthetic && (!down || event.repeat)) {
        if (!down) synthetic = false;
        return 'handled';
      }
      if (down && !event.repeat && !state.held.has(code)) {
        candidate = event.timeStamp;
        synthetic = false;
      }
    }
    if (code === 'AltRight' && !event.repeat) {
      const wasText = textMode;
      graph = down && Boolean(event.key === 'AltGraph' || event.getModifierState?.('AltGraph'));
      const dt = event.timeStamp - previous;
      if (graph && previous != null && dt >= 0 && dt <= 30) {
        synthetic = state.discardPending('ControlLeft');
      }
      textMode = graph && keys.altGr === 'text' && !state.held.has('ControlLeft') &&
        !state.held.has('ControlRight') && !event.metaKey && !state.held.has('AltLeft');
      if (textMode || (!down && wasText)) return 'handled';
    }
    if (!down && textKeys.delete(code)) return 'handled';
    if (down && textMode && !event.metaKey && !state.held.has('ControlLeft') &&
        !state.held.has('ControlRight') && event.key && [...event.key].length === 1) {
      textKeys.add(code);
      return 'text';
    }
    return null;
  }
  function flags(mask) {
    if ((synthetic || graph) && !state.held.has('ControlLeft') && !state.held.has('ControlRight')) mask &= ~2;
    if (textMode && !state.held.has('AltLeft')) mask &= ~4;
    return mask;
  }
  return { normalize, flags, reset, graph: () => graph };
}
