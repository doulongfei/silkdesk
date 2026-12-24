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
