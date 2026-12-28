import test from 'node:test';
import assert from 'node:assert/strict';
import { installLock } from '../web/direct-lock.js';

const settle = () => new Promise(resolve => setImmediate(resolve));
const fail = (status, code) => { throw Object.assign(new Error(), { status, code }); };

async function fixture(t, kind = 'fixed') {
  const events = {}, nodes = {}, timeouts = new Map();
  const listeners = { addEventListener(name, callback) { events[name] = callback; } };
  globalThis.window = { ...listeners };
  globalThis.document = {
    ...listeners, body: { classList: { add() {}, remove() {} } },
    getElementById(id) {
      return nodes[id] ??= {
        hidden: true, open: false, focus() {},
        showModal() { this.open = true; }, close() { this.open = false; },
      };
    },
  };
  t.after(() => { delete globalThis.window; delete globalThis.document; });
  let now = 100;
  t.mock.method(Date, 'now', () => now);
  t.mock.method(globalThis, 'setInterval', () => 0);
  t.mock.method(globalThis, 'setTimeout', (fn, delay) => timeouts.set(fn, delay) && fn);
  t.mock.method(globalThis, 'clearTimeout', fn => timeouts.delete(fn));
  const f = {
    nodes, events, posts: 0, terminated: 0,
    state: () => ({ id: 'old', locked: true, kind }),
    status: () => ({ directLoginID: 'new', directLock: true }),
    async advance(seconds) {
      assert.equal(timeouts.size, 1);
      const [[fn, delay]] = timeouts;
      assert.equal(delay, seconds * 1000);
      now += delay;
      timeouts.clear();
      await fn();
    },
    submit() {
      nodes.lockCode.value = 'fixture';
      return nodes.lockForm.onsubmit({ preventDefault() {} });
    },
    expire() { now += 86400000; },
  };
  const lock = installLock({
    t: key => key, privacy() {}, verified() {}, shutdown() {},
    signIn: msg => { f.message = msg; }, terminate: () => f.terminated++,
    reconnect: value => { f.connected = value; },
    async api(path, method, body, { loginID, signal }) {
      assert.ok(signal);
      switch (path) {
        case '/api/session-lease': return { id: 'old', seconds: 600, absolute: 86400 };
        case '/api/session-state': return f.state(loginID);
        case '/api/status': assert.equal(loginID, 'new'); return f.status();
        case '/api/session-logout': f.logoutID = loginID; return fail(401, 'direct-ended');
        case '/api/auth':
          assert.equal(loginID, 'old');
          assert.match(body.unlockAttempt, /^[0-9a-f]{32}$/);
          f.posts++;
          return f.auth(body.unlockAttempt);
        default: throw Error(path);
      }
    },
  });
  lock.sync(true, 'old');
  await settle();
  lock.show();
  await settle();
  return f;
}

test('lost unlock and status responses use bounded state probes, never replay credentials', async t => {
  const f = await fixture(t);
  f.auth = attempt => {
    f.state = () => fail(503);
    f.rotated = { id: 'new', locked: false, unlockAttempt: attempt };
    throw new TypeError('offline');
  };
  await f.submit();
  assert.equal(f.nodes.lockCode.value, '');
  assert.equal(f.nodes.lockLeave.disabled, true);
  for (const delay of [1, 2, 4, 8, 15, 15]) await f.advance(delay);
  assert.equal(f.nodes.lockHint.textContent, 'lock.offline');
  assert.equal(f.nodes.lockForm.hidden, true);
  f.state = id => { assert.equal(id, undefined); return f.rotated; };
  const status = f.status;
  f.status = () => fail(502);
  await f.events.online();
  assert.equal(f.nodes.lockedScreen.open, true);
  assert.equal(f.nodes.lockLeave.disabled, false);
  f.state = id => { assert.equal(id, 'new'); return f.rotated; };
  f.status = status;
  await f.events.pageshow();
  assert.deepEqual(f.connected, status());
  assert.equal(f.nodes.lockedScreen.open, false);
  assert.equal(f.posts, 1);
  assert.equal(f.terminated, 0);
});

for (const changed of ['state', 'status']) {
  test('a different login during ' + changed + ' cannot inherit a transfer', async t => {
    const f = await fixture(t);
    f.auth = attempt => {
      f.state = () => ({ id: 'new', locked: false, unlockAttempt: changed === 'state' ? 'other' : attempt });
      if (changed === 'status') f.status = () => ({ directLoginID: 'other' });
    };
    await f.submit();
    assert.equal(f.connected, undefined);
    assert.equal(f.terminated, 1);
    await f.nodes.lockLeave.onclick();
    assert.equal(f.message, 'lock.ended');
  });
}

test('stale rejection after manual submit cannot cancel the resumed session', async t => {
  const f = await fixture(t);
  let reject;
  f.state = () => new Promise((_, r) => { reject = r; });
  const prior = f.events.online();
  f.auth = attempt => {
    f.state = () => ({ id: 'new', locked: false, unlockAttempt: attempt });
  };
  await f.submit();
  reject({ status: 401 });
  await prior;
  assert.deepEqual(f.connected, f.status());
  assert.equal(f.terminated, 0);
});

test('temporary code, wrong code, rate limit, uncertain failure and confirmed expiry', async t => {
  const f = await fixture(t, 'temporary');
  assert.equal(f.nodes.lockHint.textContent, 'lock.temp');
  for (const [code, hint] of [[401, 'lock.wrong'], [429, 'lock.rate'], [503, 'lock.again']]) {
    f.auth = () => fail(code, 'direct-wrong');
    await f.submit();
    assert.equal(f.nodes.lockError.textContent, hint);
    assert.equal(f.nodes.lockForm.hidden, false);
  }
  f.expire();
  f.state = () => fail(401);
  f.events.visibilitychange();
  await settle();
  assert.equal(f.nodes.lockHint.textContent, 'lock.expired');
  await f.nodes.lockLeave.onclick();
  assert.equal(f.message, 'lock.expired');
  assert.equal(f.nodes.lockedScreen.open, false);
  assert.equal(f.posts, 3);
});

test('logout after rotation targets the verified login and never reloads a replacement', async t => {
  const f = await fixture(t);
  f.auth = attempt => {
    f.state = () => ({ id: 'new', locked: false, unlockAttempt: attempt });
    f.status = () => fail(503);
  };
  await f.submit();
  await f.nodes.lockLeave.onclick();
  assert.equal(f.logoutID, 'new');
  assert.equal(f.nodes.lockedScreen.open, true);
  assert.equal(f.nodes.lockHint.textContent, 'lock.ended');
  assert.equal(f.terminated, 1);
  assert.equal(f.connected, undefined);
});
