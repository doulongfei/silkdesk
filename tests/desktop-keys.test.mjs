import test from 'node:test';
import assert from 'node:assert/strict';
import { mappedFlags, mappedKey, readKeys, saveKeys, shortcut } from '../web/desktop-keys.js';

const displays = [{ id: 'a' }, { id: 'b' }, { id: 'c' }];
function run(code, extra = {}, prefix = 'Ctrl+Alt', list = displays) {
  return shortcut({ code, ctrlKey: true, altKey: true, shiftKey: false, ...extra }, prefix, list, 'a');
}
test('display shortcuts follow the toolbar order and wrap', () => {
  assert.equal(run('Digit1').display, displays[0]);
  assert.equal(run('Digit2').display, displays[1]);
  assert.equal(run('ArrowLeft').display, displays[2]);
  assert.equal(run('ArrowRight').display, displays[1]);
  assert.equal(run('Digit4'), null);
  assert.equal(run('ArrowRight', {}, 'Ctrl+Alt', displays.slice(0, 1)), null);
  assert.equal(run('KeyF').fullscreen, true);
});
test('disabled, mismatched, IME and AltGr chords remain available to the host', () => {
  for (const extra of [{ isComposing: true }, { keyCode: 229 }, { metaKey: true }, { shiftKey: true },
    { ctrlKey: false }, { altKey: false }, { getModifierState: name => name === 'AltGraph' }])
    assert.equal(run('Digit1', extra), null);
  assert.equal(run('Digit1', {}, 'off'), null);
  assert.equal(run('Digit2', { shiftKey: true, altKey: false }, 'Ctrl+Shift').display.id, 'b');
});
test('side overrides beat swap; mouse and key flags preserve Shift and Caps Lock', () => {
  const map = { AltLeft: 'Meta', ControlRight: 'Alt' };
  assert.equal(mappedKey('AltLeft', map, true), 'MetaLeft');
  assert.equal(mappedKey('AltRight', map, true), 'AltRight');
  assert.equal(mappedKey('ControlRight', map, true), 'AltRight');
  assert.equal(mappedKey('ControlLeft', map, true), 'MetaLeft');
  assert.equal(mappedFlags(21, new Set(['AltLeft']), map, false), 25);
  assert.equal(mappedFlags(4, new Set(['AltRight']), map, false), 4);
  assert.equal(mappedFlags(4, new Set(['AltLeft', 'AltRight']), map, false), 12);
  assert.equal(mappedFlags(2, new Set(), null, true), 8);
});
test('settings survive reload; unknown entries and broken JSON are ignored', () => {
  let stored;
  globalThis.localStorage = { getItem: () => stored, setItem: (_, v) => { stored = v; } };
  try {
    saveKeys({ prefix: 'off', map: { AltLeft: 'Meta', KeyA: 'Meta', MetaRight: 'oops' } });
    assert.deepEqual(readKeys(), { prefix: 'off', map: { AltLeft: 'Meta' } });
    stored = 'bad';
    assert.deepEqual(readKeys(), { prefix: 'Ctrl+Alt', map: {} });
  } finally { delete globalThis.localStorage; }
});
