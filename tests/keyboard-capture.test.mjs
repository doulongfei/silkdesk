import test from 'node:test';
import assert from 'node:assert/strict';
import { defaultSwap, mappedKey, mappedFlags, macSwitcher, shortcut, readKeys, saveKeys } from '../web/desktop-keys.js';
import { isClipboardShortcut } from '../web/input-soft-keyboard.js';
import { defaultBinding } from '../web/keyboard-shortcuts.js';
import { installCapture } from '../web/keyboard-capture.js';
import { watchLease } from '../web/direct-lock.js';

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

function session(t, {secure = true, keyboard, standard = false, settings = {}, requireSession = false, graceMs, needsVerification} = {}) {
  let released = 0;
  const viewer = {requestFullscreen: async options => {
    if (standard && options) assert.equal(options.keyboardLock, 'browser');
    document.fullscreenElement = viewer;
  }};
  const original = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  Object.defineProperty(globalThis, 'navigator', {configurable:true,value:{keyboard}});
  globalThis.document = Object.assign(new EventTarget(), {fullscreenElement:null, exitFullscreen:async () => { document.fullscreenElement = null; }});
  globalThis.window = Object.assign(new EventTarget(), {isSecureContext:secure});
  t.after(() => {
    delete globalThis.window;
    delete globalThis.document;
    if (original) Object.defineProperty(globalThis, 'navigator', original);
    else delete globalThis.navigator;
  });
  const capture = installCapture({viewer,requireSession,graceMs,needsVerification,settings:() => settings,releaseKeys:() => released++,
    onState:() => {},onError:assert.fail});
  return { ...capture, released:() => released };
}

test('LAN HTTP fullscreen provides fallback without requesting lock', async t => {
  const c = session(t, {secure:false, keyboard:{lock:assert.fail}});
  await c.enter();
  await c.sync();
  assert.equal(c.status(), 'http');
  c.setShielded(true); await c.setShielded(false);
  assert.ok(document.fullscreenElement);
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

function transport(c, connected = true, open = true) {
  const pc = Object.assign(new EventTarget(), {connectionState:connected ? 'connected':'connecting'});
  const channel = Object.assign(new EventTarget(), {readyState:open ? 'open':'connecting'});
  const detach = c.bind(pc,channel);
  return { detach,
    connection(state) { pc.connectionState = state; pc.dispatchEvent(new Event('connectionstatechange')); },
    input(state) { channel.readyState = state; channel.dispatchEvent(new Event(state === 'closed' ? 'close':state)); },
  };
}

test('capture waits for both channels, retires old listeners and respects a manual pause', async t => {
  let calls=0, unlocks=0;
  const c=session(t,{requireSession:true,keyboard:{lock:async()=>calls++,unlock:()=>unlocks++}});
  await c.enter(); await c.sync();
  assert.equal(c.status(),'suspended');
  const first=transport(c,false,false);
  first.input('open');
  assert.equal(calls,0);
  first.connection('connected');
  first.connection('connected'); await c.sync(); await Promise.resolve();
  assert.equal(c.status(),'locked');
  assert.equal(calls,1);
  first.connection('disconnected');
  assert.equal(c.status(),'suspended');
  assert.equal(unlocks,1);
  first.connection('connected'); await Promise.resolve();
  assert.equal(c.status(),'locked');
  first.input('closed');
  assert.equal(c.status(),'suspended');
  const second=transport(c); await Promise.resolve();
  first.connection('failed'); first.detach();
  assert.equal(c.status(),'locked');
  assert.equal(calls,3);
  await c.toggle(false);
  second.detach(); transport(c); await Promise.resolve();
  assert.equal(c.status(),'paused');
  assert.equal(calls,3);
  assert.ok(document.fullscreenElement);
});
test('hidden and blur coalesce, denied restore only retries after a user gesture', async t => {
  let requests=0;
  const c=session(t,{keyboard:{lock:async()=>{
    if (++requests===2) throw new DOMException('activation','NotAllowedError');
  }}});
  await c.enter(); await c.sync();
  window.dispatchEvent(new Event('blur'));
  document.hidden=true; document.dispatchEvent(new Event('visibilitychange'));
  window.dispatchEvent(new Event('focus'));
  assert.equal(c.status(),'suspended');
  assert.equal(requests,1);
  document.hidden=false; document.dispatchEvent(new Event('visibilitychange'));
  await Promise.resolve();
  assert.equal(c.status(),'retry');
  window.dispatchEvent(new Event('blur'));
  window.dispatchEvent(new Event('focus'));
  assert.equal(requests,2);
  await c.toggle(true);
  assert.equal(c.status(),'locked');
});
test('a pending request cannot revive a disconnected capture', async t => {
  let resolve;
  const c=session(t,{requireSession:true,keyboard:{lock:()=>new Promise(done=>resolve=done)}});
  const peer=transport(c);
  await c.enter(); const pending=c.sync();
  peer.input('closing'); resolve(); await pending;
  assert.equal(c.status(),'suspended');
  assert.equal(c.engaged(),false);
});
test('option-only capture holds fullscreen across focus and exits on transport loss', async t => {
  const c=session(t,{requireSession:true,standard:true});
  const peer=transport(c);
  await c.enter(); await c.sync();
  window.dispatchEvent(new Event('blur'));
  assert.ok(document.fullscreenElement);
  window.dispatchEvent(new Event('focus'));
  assert.equal(c.status(),'requested');
  peer.detach(); await Promise.resolve();
  assert.equal(document.fullscreenElement,null);
  assert.equal(c.status(),'reenter');
});

test('option-only capture survives a brief network gap plus channel replacement', async t => {
  const c=session(t,{requireSession:true,standard:true,graceMs:30});
  const first=transport(c);
  await c.enter(); await c.sync();
  first.connection('disconnected');
  assert.equal(c.inGap(),true);
  assert.equal(c.status(),'suspended');
  assert.ok(document.fullscreenElement);
  first.detach(true);
  const second=transport(c,false,true);
  assert.equal(c.ready(),false);
  second.connection('connected');
  first.input('closed');
  assert.equal(c.inGap(),false);
  assert.equal(c.status(),'requested');
  await new Promise(resolve=>setTimeout(resolve,45));
  assert.ok(document.fullscreenElement);
  second.detach();
  await Promise.resolve();
  assert.equal(document.fullscreenElement,null);
});

test('a planned handoff has a deadline, requires a gesture after expiry and never reopens on its own', async t=>{
  const c=session(t,{requireSession:true,standard:true,graceMs:20});
  const first=transport(c);
  await c.enter(); await c.sync();
  first.detach(true);
  const transient=transport(c,false,false);
  transient.detach(true); // transient offer failure keeps original grace
  const next=transport(c,false,true);
  assert.equal(c.status(),'suspended');
  assert.ok(document.fullscreenElement);
  await new Promise(resolve=>setTimeout(resolve,40));
  assert.equal(document.fullscreenElement,null);
  assert.equal(c.status(),'reenter');
  next.connection('connected');
  assert.equal(document.fullscreenElement,null);
  assert.equal(c.status(),'reenter');
  await c.enter(true); await c.sync();
  assert.equal(c.status(),'requested');
  next.connection('disconnected');
  await c.release(true);
  assert.equal(document.fullscreenElement,null);
  await c.sync();
  next.connection('connected');
  assert.equal(c.status(),'off');
});

test('lock while the fullscreen prompt is pending cancels late entry and rejects stale permission results', async t=>{
  session(t);
  let resolve;
  const viewer={requestFullscreen:() => new Promise(done=>{
    resolve=()=>{document.fullscreenElement=viewer;done();};
  })};
  const capture=installCapture({viewer,settings:()=>({}),releaseKeys:()=>{},onError:assert.fail,onState:()=>{}});
  const entering=capture.enter();
  await capture.setShielded(true);
  resolve(); await entering;
  assert.equal(document.fullscreenElement,null);
  assert.equal(capture.engaged(),false);
});

test('a shield keeps fullscreen and the manual override until verified, focused and connected', async t => {
  let locks = 0, unlocks = 0;
  const c = session(t, {requireSession:true, settings:{capture:false},
    keyboard:{lock:async () => locks++, unlock:() => unlocks++}});
  const old = transport(c);
  await c.enter(true); await c.sync();
  const viewer = document.fullscreenElement;
  c.setShielded(true);
  c.setShielded(true);
  old.detach();
  const next = transport(c);
  window.dispatchEvent(new Event('blur'));
  window.dispatchEvent(new Event('focus'));
  await c.sync(); await c.toggle(true);
  assert.equal(c.status(), 'suspended');
  assert.deepEqual([locks, unlocks], [1,1]);
  assert.equal(document.fullscreenElement, viewer);
  next.input('closing');
  document.hidden = true;
  await c.setShielded(false);
  next.input('open');
  assert.equal(locks, 1);
  document.hidden = false;
  document.dispatchEvent(new Event('visibilitychange'));
  await c.sync();
  assert.equal(c.status(), 'locked');
  assert.equal(locks, 2);
  await c.toggle(false);
  c.setShielded(true); await c.setShielded(false);
  assert.equal(c.status(), 'paused');
  assert.equal(locks, 2);
});

test('lock cancels a pending permission and an explicit exit survives verification', async t => {
  let finish, requests = 0;
  const c = session(t, {keyboard:{unlock() {}, lock() {
    requests++;
    return new Promise(done => { finish = done; });
  }}});
  await c.enter();
  const pending = c.sync();
  c.setShielded(true);
  finish(); await pending;
  assert.equal(c.status(), 'suspended');
  assert.ok(document.fullscreenElement);
  await document.exitFullscreen(); await c.sync();
  await c.enter(true); await c.toggle();
  await c.setShielded(false); await c.sync();
  assert.equal(document.fullscreenElement, null);
  assert.equal(requests, 1);
  assert.equal(c.status(), 'off');
});

test('a denied permission is not retried on session verification', async t => {
  let requests = 0;
  const c = session(t, {keyboard:{lock:async () => { requests++; throw Error('denied'); }}});
  await c.enter(); await c.sync();
  c.setShielded(true); await c.setShielded(false);
  assert.equal(c.status(), 'rejected');
  assert.equal(requests, 1);
  assert.ok(document.fullscreenElement);
});

for (const [name, options] of [
  ['fullscreen-only', {standard:true}],
  ['failed unlock', {keyboard:{lock:async () => {}, unlock() { throw Error('failed'); }}}],
]) test(name + ' capture exits on lock and needs a new gesture', async t => {
  const c = session(t, options);
  await c.enter(); await c.sync();
  await c.setShielded(true);
  await c.sync(); await c.setShielded(false);
  assert.equal(document.fullscreenElement, null);
  assert.equal(c.status(), 'reenter');
  await c.enter(true); await c.sync();
  assert.ok(document.fullscreenElement);
});

test('a failed unlock on fullscreen exit does not taint the next fullscreen session', async t => {
  let fail = true;
  const c = session(t, {keyboard:{lock:async () => {}, unlock() { if (fail) throw Error('failed'); }}});
  await c.enter(); await c.sync();
  await document.exitFullscreen(); await c.sync();
  fail = false;
  await c.enter(); await c.sync();
  await c.setShielded(true);
  assert.ok(document.fullscreenElement);
  assert.equal(c.status(), 'suspended');
});

test('focus before the first lease tick after sleep cannot request keyboard capture', async t => {
  let now = 100, locks = 0;
  const lease = watchLease({now:() => now, read:() => ({id:'one', seconds:600}),
    warn() {}, lock:assert.fail});
  const c = session(t, {needsVerification:() => lease.overdue,
    keyboard:{lock:async () => locks++, unlock() {}}});
  await lease.start();
  await c.enter(); await c.sync();
  window.dispatchEvent(new Event('blur'));
  now += 20000;
  window.dispatchEvent(new Event('focus'));
  await c.toggle(true);
  assert.equal(locks, 1);
  assert.equal(c.status(), 'suspended');
  assert.ok(document.fullscreenElement);
  await lease.tick();
  await c.setShielded(false);
  assert.equal(locks, 2);
  assert.equal(c.status(), 'locked');
});
