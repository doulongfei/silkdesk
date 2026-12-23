import test from 'node:test';
import assert from 'node:assert/strict';
import { browserFullscreenKey, keyboardLockController, mappedFlags, mappedKey, readKeys, saveKeys, shortcut } from '../web/desktop-keys.js';

const displays = [{ id: 'a' }, { id: 'b' }, { id: 'c' }];
function run(code, extra = {}, prefix = 'Ctrl+Alt', list = displays) {
  return shortcut({ code, ctrlKey: true, altKey: true, shiftKey: false, ...extra }, { prefix }, list, 'a');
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

test('Escape fallback respects the selected prefix, IME and AltGr on a single screen', () => {
  assert.deepEqual(run('KeyE', {}, 'Ctrl+Alt', []), { remoteKey: 'Escape' });
  assert.deepEqual(run('KeyE', { altKey: false, shiftKey: true }, 'Ctrl+Shift'), { remoteKey: 'Escape' });
  for (const extra of [{ isComposing: true }, { keyCode: 229 }, { metaKey: true },
      { getModifierState: key => key === 'AltGraph' }]) assert.equal(run('KeyE', extra), null);
  assert.equal(run('KeyE', {}, 'off'), null);
  assert.equal(run('KeyE', {}, 'Ctrl+Shift'), null);
});

test('only plain PC F11 is reserved for browser fullscreen when viewing a Mac', () => {
  const f = { code: 'F11' };
  assert.ok(browserFullscreenKey(f, false, true));
  assert.ok(!browserFullscreenKey(f, true, true));
  assert.ok(!browserFullscreenKey(f, false, false));
  for (const field of ['ctrlKey', 'altKey', 'shiftKey', 'metaKey', 'isComposing'])
    assert.ok(!browserFullscreenKey({ ...f, [field]: true }, false, true));
  assert.ok(!browserFullscreenKey({ code: 'Escape' }, false, true));
});

test('keyboard lock reports refusal, unsupported, secure-only and successful cases', async () => {
  const statuses = [];
  const change = keyboardLockController(s => statuses.push(s));
  let unlocked = 0;
  const keyboard = { lock: async () => {}, unlock: () => ++unlocked };
  await change(true, undefined, true);
  await change(true, keyboard, false);
  await change(true, { lock() { throw Error('denied'); } }, true);
  await change(true, keyboard, true);
  await change(false, keyboard, true);
  assert.equal(unlocked, 1);
  assert.deepEqual(statuses, ['unavailable', 'unavailable', 'pending', 'rejected', 'pending', 'locked', 'off']);
});

test('old fullscreen permission results cannot change the current session', async () => {
  const statuses = [];
  const change = keyboardLockController(s => statuses.push(s));
  let finish;
  const keyboard = { lock: () => new Promise(resolve => { finish = resolve; }) };
  const old = change(true, keyboard, true);
  await change(false, keyboard, true);
  await change(true, { lock: () => Promise.reject(Error('denied')) }, true);
  finish();
  await old;
  assert.deepEqual(statuses, ['pending', 'off', 'pending', 'rejected']);
});
