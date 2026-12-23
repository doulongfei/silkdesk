import test from 'node:test';
import assert from 'node:assert/strict';
import { defaultSwap, mappedKey, mappedFlags, macSwitcher, shortcut, readKeys, saveKeys } from '../web/desktop-keys.js';
import { isClipboardShortcut } from '../web/input-soft-keyboard.js';
import { defaultBinding } from '../web/keyboard-shortcuts.js';
import { installCapture } from '../web/keyboard-capture.js';

test('Windows defaults, both sides and explicit preferences', () => {
  assert.equal(defaultSwap(null, 'Win32'), true);
  assert.equal(defaultSwap('0', 'Win32'), false);
  assert.equal(defaultSwap('1', 'Linux'), true);
  assert.equal(defaultSwap(null, 'MacIntel'), false);
  for (const s of ['Left', 'Right']) {
    for (const [from, to, before, after] of [['Meta','Control',8,2], ['Control','Meta',2,8], ['Alt','Alt',4,4]]) {
      assert.equal(mappedKey(from + s, {}, true), to + s);
      assert.equal(mappedFlags(before, new Set([from + s]), {}, true), after);
    }
  }
  assert.equal(mappedFlags(2, new Set(['ControlRight']), {ControlRight:'Alt'}, true), 4);
  const settings = { capture: false, altTab: false, map: {MetaLeft:'Alt'}, prefix: 'off' };
  let json;
  globalThis.localStorage = { getItem: () => json, setItem: (_, v) => { json = v; } };
  try { saveKeys(settings); assert.deepEqual(readKeys(), settings); }
  finally { delete globalThis.localStorage; }
});

test('only unmodified remote Command shortcuts synchronize the Mac clipboard', () => {
  for (const code of ['KeyC','KeyX','KeyV']) {
    for (const flags of [2, 10, 9, 12]) assert.equal(isClipboardShortcut(code, flags, 'macos'), null);
    assert.equal(isClipboardShortcut(code, 24, 'macos'), code === 'KeyV' ? 'paste' : 'copy');
    assert.ok(isClipboardShortcut(code, 2, 'windows'));
  }
});

test('viewer controls and optional app switcher preserve AltGr and composition', () => {
  for (const [code, name] of [['KeyA','previousApp'],['KeyM','keyboardPanel'],['KeyK','capture'],['KeyZ','release']]) {
    const event = { code, ctrlKey:true, altKey:true, shiftKey:false };
    const configured = {bindings:{[name]:defaultBinding(name,'Ctrl+Alt',true)}};
    assert.deepEqual(shortcut(event, configured, [], null), { [name]:true });
    assert.deepEqual(shortcut(event, {}, [], null), code === 'KeyM' ? {keyboardPanel:true} : null);
    assert.equal(shortcut(event, {prefix:'off'}, [], null), null);
  }
  const tab = {code:'Tab', altKey:true};
  const left = new Set(['AltLeft']);
  assert.ok(macSwitcher({...tab, shiftKey:true}, left, {}));
  assert.ok(!macSwitcher(tab, left, {altTab:false}));
  assert.ok(!macSwitcher(tab, left, {map:{AltLeft:'Control'}}));
  assert.ok(!macSwitcher(tab, new Set(['AltRight']), {}));
  for (const fields of [{ctrlKey:true},{isComposing:true},{getModifierState:() => true}])
    assert.ok(!macSwitcher({...tab,...fields}, left, {}));
});

function session(t, {secure = true, keyboard, standard = false, settings = {}} = {}) {
  let released = 0;
  const viewer = {requestFullscreen: async options => {
    if (standard && options) assert.equal(options.keyboardLock, 'browser');
    document.fullscreenElement = viewer;
  }};
  const original = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  Object.defineProperty(globalThis, 'navigator', {configurable:true,value:{keyboard}});
  globalThis.document = {fullscreenElement:null, exitFullscreen:async () => { document.fullscreenElement = null; }};
  globalThis.window = Object.assign(new EventTarget(), {isSecureContext:secure});
  t.after(() => {
    delete globalThis.window;
    delete globalThis.document;
    if (original) Object.defineProperty(globalThis, 'navigator', original);
    else delete globalThis.navigator;
  });
  const capture = installCapture({viewer,settings:() => settings,releaseKeys:() => released++,
    onState:() => {},onError:assert.fail});
  return { ...capture, released:() => released };
}

test('LAN HTTP fullscreen provides fallback without requesting lock', async t => {
  const c = session(t, {secure:false, keyboard:{lock:assert.fail}});
  await c.enter();
  await c.sync();
  assert.equal(c.status(), 'http');
  await c.release(true);
  assert.equal(document.fullscreenElement, null);
});

test('cancelled requests stay cancelled and can be retried in fullscreen', async t => {
  let finish;
  const keyboard = {lock: () => new Promise(resolve => {finish = resolve;})};
  const c = session(t, {keyboard});
  await c.enter();
  const first = c.sync();
  assert.equal(c.status(), 'pending');
  await c.toggle();
  finish();
  await first;
  assert.equal(c.status(), 'paused');
  keyboard.lock = async () => {};
  await c.toggle();
  assert.equal(c.status(), 'locked');
  await c.release(true);
  await c.sync();
  assert.equal(c.status(), 'off');
  assert.ok(c.released() >= 3);
});

test('unknown fullscreen options cannot indicate successful capture', async t => {
  const c = session(t);
  await c.enter();
  await c.sync();
  assert.equal(c.status(), 'unavailable');
});

test('fullscreen option signals only requested and exits to release', async t => {
  const c = session(t, {standard:true});
  await c.enter();
  await c.sync();
  assert.equal(c.status(), 'requested');
  await c.release();
  assert.equal(document.fullscreenElement, null);
});

test('persistently disabled capture keeps fullscreen functional', async t => {
  const c = session(t, {settings:{capture:false},keyboard:{lock:assert.fail}});
  await c.enter();
  await c.sync();
  assert.equal(c.status(), 'paused');
  assert.ok(document.fullscreenElement);
});

test('manual capture/release and refocus never overwrite the automatic preference', async t => {
  const settings = {capture:false};
  let calls = 0;
  const keyboard = {lock:async (...args) => {assert.equal(args.length,0);calls++;}};
  const c = session(t,{settings,keyboard});
  await c.enter(); await c.sync();
  assert.equal(c.status(),'paused');
  await c.toggle(true);
  assert.equal(c.status(),'locked');
  window.dispatchEvent(new Event('blur'));
  window.dispatchEvent(new Event('focus'));
  await Promise.resolve();
  assert.equal(calls,2);
  await c.toggle(false);
  window.dispatchEvent(new Event('blur'));
  window.dispatchEvent(new Event('focus'));
  assert.equal(c.status(),'paused');
  assert.equal(calls,2);
  await c.release(true); await c.sync(); await c.enter(); await c.sync();
  assert.equal(settings.capture,false);
  assert.equal(c.status(),'paused');
});

test('option-only fullscreen gets a new gesture after a manual request', async t => {
  const settings = {capture:false};
  const c = session(t,{settings,standard:true});
  await c.enter(); await c.sync();
  assert.equal(c.status(),'paused');
  await c.toggle(true);
  assert.equal(c.status(),'reenter');
  assert.equal(document.fullscreenElement,null);
  await c.sync(); await c.toggle(true); await c.sync();
  assert.equal(c.status(),'requested');
  assert.equal(settings.capture,false);
});
