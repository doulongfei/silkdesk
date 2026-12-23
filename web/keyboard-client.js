// Detect the viewer independently from the host. Saved chords retain physical
// Ctrl/Alt/Win tokens even when the editor renders Apple symbols.
export function keyboardClient(nav = globalThis.navigator) {
  const ua = nav?.userAgent || '';
  const platform = nav?.platform || ua;
  const mobile = /iPhone|iPad|iPod|Android/i.test(ua);
  const apple = /Mac|iPhone|iPad|iPod/i.test(platform);
  const mac = apple && !mobile;
  return {
    apple, mac, mobile, windows: /^Win/i.test(platform),
    names: mac
      ? { Control:'⌃ Control', Meta:'⌘ Command', Alt:'⌥ Option' }
      : { Control:'Ctrl', Meta:'Win', Alt:'Alt' },
    nativeMessage: mac ? 'keys.macNative' : 'keys.native',
  };
}

// Mac-to-Mac has a separate, explicit opt-in to the Windows mapping. Never
// inherit the cross-OS switch used by a Mac connecting to Windows/Linux.
export function desktopLayout(client, keys, getSwap, setSwap) {
  const swapped = () => client.mac ? keys.macSwap === true : Boolean(getSwap?.());
  const current = () => keys.developer ? 'developer' :
    keys.custom || Object.keys(keys.map).length ? 'custom' : swapped() ? 'win' : 'mac';
  function select(value) {
    if (value === current()) return;
    // Preserve the entire custom layout, including the base for unspecified sides.
    if (current() === 'custom') keys.savedLayout = { map:{...keys.map}, swap:swapped() };
    keys.custom = value === 'custom';
    keys.developer = value === 'developer';
    const previous = keys.custom && keys.savedLayout;
    const swap = keys.custom ? (previous?.swap ?? swapped()) : value !== 'mac';
    keys.map = keys.custom ? {...(previous?.map ?? keys.map)} :
      keys.developer ? {ControlRight:'Control'} : {};
    if (client.mac) {
      if (swap) keys.macSwap = true;
      else delete keys.macSwap;
    } else setSwap(swap);
  }
  return { current, swapped, select };
}

export function keyName(code, mac) {
  if (!mac) return code;
  return code.replace(/^(Control|Meta|Alt|Shift)(Left|Right)$/, (_, key, side) =>
    ({Control:'⌃', Meta:'⌘', Alt:'⌥', Shift:'⇧'})[key] + (side === 'Left' ? 'L' : 'R'));
}
