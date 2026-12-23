import { modifierBits } from './input-soft-keyboard.js';

// A standalone modifier should reach the Mac when held. Once a complete
// multi-key prefix is present, wait for intent rather than a second timer.
export function keyboardState(key) {
  const held = new Set();
  const physicalToWire = new Map();
  const wireHeld = new Set();
  const waiting = new Map();
  let timer;
  let oneShot = false;
  let controlOwner = null;

  function flush(discard = false) {
    clearTimeout(timer);
    const pending = [...waiting];
    waiting.clear();
    if (!discard) for (const [code, flags] of pending) key('down', code, flags);
  }
  function defer(code, mods, complete) {
    clearTimeout(timer);
    waiting.set(code, mods);
    if (!complete) timer = setTimeout(flush, 130);
  }
  const owned = code => [...physicalToWire.values()].includes(code);
  function retarget(source, target) {
    const old = physicalToWire.get(source);
    if (!old || old === target) return;
    physicalToWire.delete(source);
    if (!owned(old) && !waiting.delete(old)) key('up', old);
    flush();
    if (!owned(target)) key('down', target);
    physicalToWire.set(source, target);
  }
  function beginControl(code) {
    if (oneShot && !modifierBits[code]) {
      oneShot = false;
      controlOwner = code;
      if (!owned('ControlLeft')) key('down', 'ControlLeft');
      physicalToWire.set('once', 'ControlLeft');
    }
    return controlOwner != null;
  }
  function endControl(code) {
    if (code !== controlOwner) return;
    controlOwner = null;
    physicalToWire.delete('once');
    if (!owned('ControlLeft')) key('up', 'ControlLeft');
  }
  function clear() {
    flush(true);
    controlOwner = null;
    oneShot = false;
    held.clear();
    physicalToWire.clear();
    wireHeld.clear();
  }
  return { held, wireHeld, physicalToWire, clear, flush, defer, retarget, owned,
    armControl: () => { oneShot = true; }, beginControl, endControl,
    controlActive: () => controlOwner !== null };
}
