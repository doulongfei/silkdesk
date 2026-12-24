import test from 'node:test';
import assert from 'node:assert/strict';
import { privacyView, createPrivacyMonitor } from '../web/privacy-screen.js';

const full = { state: 'protected', total: 2, covered: 2, allowed: true, sole: true, muteAvailable: true };
test('privacy status requires full, nonzero, confirmed display coverage', () => {
  assert.equal(privacyView(full).complete, true);
  for (const v of [null, {}, { ...full, total: 0, covered: 0 }, { ...full, covered: 1 }, { ...full, total: '2' },
                   { ...full, state: 'covering' }, { ...full, state: 'lockFailed' }]) {
    assert.equal(privacyView(v).complete, false);
    assert.equal(privacyView(v).toggle, null);
  }
});
test('another session and host policy prevent disclosure and output changes', () => {
  assert.equal(privacyView({ ...full, automatic: true }).toggle, null);
  assert.equal(privacyView({ ...full, state: 'off' }).toggle, 'enable');
  assert.equal(privacyView(full).toggle, 'disable');
  assert.equal(privacyView({ ...full, muted: true }).audio, null);
  assert.equal(privacyView({ ...full, managedMute: true }).audio, 'restore');
  for (const v of [{ ...full, sole: false }, { ...full, allowed: false }]) {
    assert.equal(privacyView(v).toggle, null);
    assert.equal(privacyView(v).audio, null);
    assert.equal(privacyView(v).canLock, false);
  }
});
test('ignore late polls across actions and never retarget a click after reconnection', async () => {
  let session = {}, value;
  const requests = [];
  const monitor = createPrivacyMonitor({
    current: () => session,
    read: (target, action) => new Promise(resolve => requests.push({ target, action, resolve })),
    change: v => { value = v; },
  });
  const old = monitor.request();
  const write = monitor.request('enable');
  requests[1].resolve(full);
  await write;
  requests[0].resolve({ ...full, state: 'off' });
  await old;
  assert.equal(value, full);
  session = {};
  await monitor.request('disable');
  assert.equal(requests.length, 2);
  assert.equal(value, null);
  const next = monitor.request();
  session = null;
  requests[2].resolve(full);
  await next;
  assert.equal(value, null);
});
test('unreachable status clears previous success', async () => {
  const session = {};
  let value;
  let online = true;
  const monitor = createPrivacyMonitor({ current: () => session, change: v => { value = v; },
    read: async () => { if (!online) throw Error(); return full; } });
  await monitor.request();
  assert.equal(value, full);
  online = false;
  await monitor.request();
  assert.equal(value, null);
});

test('macOS login window has a separate state without a coverage claim', () => {
  const v = privacyView({ ...full, state: 'systemLocked' });
  assert.equal(v.state, 'systemLocked');
  assert.equal(v.complete, false);
  assert.equal(v.toggle, null);
  assert.equal(v.canLock, false);
});

import { disconnectViewer, disconnectOutcome } from '../web/privacy-screen.js';

test('duplicate windows, partial verification and handover cannot claim full protection', () => {
  const a = { id: 1, verified: true }, b = { id: 2, verified: true };
  for (const desktops of [[a, a], [a], [a, { ...b, verified: false }], null, [null, b]]) {
    assert.equal(privacyView({ ...full, desktops }).complete, false);
  }
  assert.equal(privacyView({ ...full, desktops: [a, b] }).complete, true);
  assert.equal(privacyView({ ...full, recovering: true }).complete, false);
});

test('foreground invalidation clears counts synchronously and ignores stale HTTP success', async () => {
  const session = {}, responses = [];
  let result;
  const monitor = createPrivacyMonitor({ current: () => session,
    read: () => new Promise(resolve => responses.push(resolve)), change: next => { result = next; } });
  const first = monitor.request();
  responses.shift()(full);
  await first;
  assert.equal(result, full);
  const background = monitor.request();
  monitor.invalidate();
  assert.equal(result, null);
  const foreground = monitor.request();
  responses.shift()(full);
  await background;
  assert.equal(result, null);
  responses.shift()({ state: 'covering' });
  await foreground;
  assert.equal(result.state, 'covering');
});

test('clock jump or a stalled status request expires a previous confirmation', async () => {
  let now = 1, value, finish;
  const session = {};
  const monitor = createPrivacyMonitor({ current: () => session, now: () => now,
    read: () => new Promise(resolve => { finish = resolve; }), change: v => { value = v; } });
  let read = monitor.request();
  finish(full);
  await read;
  now += 2500;
  read = monitor.request();
  now += 6000;
  monitor.expire();
  assert.equal(value, null);
  finish(full);
  await read;
  assert.equal(value, null);
});

test('an invalidated write cannot authorize a second mutation or restore old counts', async () => {
  let finish, value, sending;
  const session = {}, operations = [];
  const monitor = createPrivacyMonitor({ current: () => session, change: (v, busy) => { value = v; sending = busy; },
    read: (_, action) => new Promise(resolve => { operations.push(action); finish = resolve; }) });
  monitor.bind();
  const enable = monitor.request('enable');
  monitor.invalidate();
  await monitor.request('disable');
  assert.equal(sending, true);
  finish(full);
  await enable;
  assert.deepEqual(operations, ['enable']);
  assert.equal(sending, false);
  assert.equal(value, null);
});

test('disconnect stops locally before the response, including request and response loss', async () => {
  const session = { id: 'original' };
  for (const outcome of ['locked', 'shared', 'unconfirmed', 'ended', 'localOnly']) {
    const events = [];
    let finish;
    const done = disconnectViewer(session, () => new Promise((resolve, reject) => {
      finish = () => outcome === 'localOnly' ? reject(new Error('offline')) : resolve({ ok: true, outcome, session: session.id });
    }), () => { events.push('stop'); return status => events.push(status); });
    assert.deepEqual(events, ['stop']);
    finish();
    await done;
    assert.deepEqual(events, ['stop', outcome]);
  }
  for (const data of [null, { ok: true }, { ok: true, outcome: 'locked', session: 'other' }]) {
    assert.equal(disconnectOutcome(data, session.id), 'localOnly');
  }
});

test('a missing helper cannot silently erase the protection required by a Tailnet tab', async t => {
  const { requiresCover } = await import('../web/privacy-screen.js');
  const original = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  t.after(() => {
    if (original) Object.defineProperty(globalThis, 'sessionStorage', original);
    else delete globalThis.sessionStorage;
  });
  Object.defineProperty(globalThis, 'sessionStorage', { configurable: true,
    value: { getItem: key => key === 'tailremote.cover' ? '1' : null } });
  assert.equal(requiresCover({ privacyScreen: false }), true);
  assert.equal(requiresCover({ privacyScreen: true }), true);
  assert.equal(requiresCover({ directLoginID: 'another-login' }), false);
});
