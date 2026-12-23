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
  const current = () => keys.custom || Object.keys(keys.map).length ? 'custom' : swapped() ? 'win' : 'mac';
  function select(value) {
    keys.custom = value === 'custom';
    if (keys.custom) return;
    keys.map = {};
    if (client.mac) {
      if (value === 'win') keys.macSwap = true;
      else delete keys.macSwap;
    } else setSwap(value === 'win');
  }
  return { current, swapped, select };
}

export function keyName(code, mac) {
  if (!mac) return code;
  return code.replace(/^(Control|Meta|Alt|Shift)(Left|Right)$/, (_, key, side) =>
    ({Control:'⌃', Meta:'⌘', Alt:'⌥', Shift:'⇧'})[key] + (side === 'Left' ? 'L' : 'R'));
}
