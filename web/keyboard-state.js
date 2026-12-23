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
  function defer(code, mods, complete, delay = 130) {
    clearTimeout(timer);
    waiting.set(code, mods);
    if (!complete) timer = setTimeout(flush, delay);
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
  function discardPending(source) {
    const wire = physicalToWire.get(source);
    if (!wire || !waiting.has(wire)) return false;
    held.delete(source);
    physicalToWire.delete(source);
    if (!owned(wire)) waiting.delete(wire);
    return true;
  }
  function hoverFlags(mask) {
    for (const wire of waiting.keys()) mask &= ~modifierBits[wire];
    for (const wire of wireHeld) mask |= modifierBits[wire] || 0;
    return mask;
  }
  function beginControl(code) {
    if (controlOwner && controlOwner !== code && !modifierBits[code]) endControl(controlOwner);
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
  function clearModifiers() {
    flush(true);
    for (const code of held) if (modifierBits[code]) held.delete(code);
    physicalToWire.clear();
    controlOwner = null;
    oneShot = false;
  }
  function clear() {
    clearModifiers();
    held.clear();
    wireHeld.clear();
  }
  return { held, wireHeld, physicalToWire, clear, flush, defer, retarget, owned,
    clearModifiers, discardPending, hoverFlags,
    armControl: () => { oneShot = true; }, beginControl, endControl,
    controlActive: () => controlOwner !== null };
}
