import test from 'node:test';
import assert from 'node:assert/strict';
import { installLock } from '../web/direct-lock.js';

const settle = () => new Promise(resolve => setImmediate(resolve));
const fail = (status, code) => { throw Object.assign(new Error(), { status, code }); };

async function fixture(t, kind = 'fixed', initialState) {
  const events = {}, nodes = {}, timeouts = new Map();
  const listeners = { addEventListener(name, callback) { events[name] = callback; } };
  globalThis.window = { ...listeners };
  globalThis.document = {
    ...listeners, body: { classList: { add() {}, remove() {} } },
    getElementById(id) {
      return nodes[id] ??= {
        hidden: true, disabled: false, open: false, focus() {},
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
    state: initialState ?? (() => ({ id: 'old', locked: true, kind })),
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
        case '/api/session-lease': return f.lease ? f.lease(loginID) : { id: 'old', seconds: 600, absolute: 86400 };
        case '/api/session-state': return f.state(loginID, signal);
        case '/api/status': assert.equal(loginID, 'new'); return f.status();
        case '/api/session-logout': f.logoutID = loginID; return f.logout ? f.logout() : fail(401, 'direct-ended');
        case '/api/auth':
          assert.equal(loginID, 'old');
          assert.match(body.unlockAttempt, /^[0-9a-f]{32}$/);
          f.posts++;
          return f.auth(body.unlockAttempt);
        default: throw Error(path);
      }
    },
  });
  if (!initialState) lock.sync(true, 'old');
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
  assert.equal(f.nodes.lockHint.textContent, 'lock.http');
  assert.equal(f.nodes.lockLocal.hidden, false);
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

test('manual reconnect supersedes a stalled heartbeat without leaving fullscreen or replaying credentials', async t => {
  const f = await fixture(t);
  const original = f.state;
  f.state = () => { throw new TypeError('offline'); };
  for (const delay of [10, 1, 2, 4, 8, 15]) await f.advance(delay);
  assert.equal(f.nodes.lockHint.textContent, 'lock.offline');
  let reject, oldSignal;
  f.state = (_, signal) => new Promise((_, fail) => { reject = fail; oldSignal = signal; });
  const old = f.events.online();
  assert.equal(f.nodes.lockReconnect.disabled, false);
  f.state = original;
  await f.nodes.lockReconnect.onclick();
  assert.ok(oldSignal.aborted);
  reject({status:401});
  await old;
  assert.equal(f.nodes.lockForm.hidden, false);
  assert.equal(f.nodes.lockedScreen.open, true);
  assert.equal(f.terminated, 0);
  assert.equal(f.posts, 0);
});

test('manual retry uses a bound lock response only to restore the original passcode prompt', async t => {
  const f = await fixture(t, 'temporary');
  f.state = () => fail(502);
  await f.advance(10);
  f.lease = id => { assert.equal(id, 'old'); return fail(401, 'direct-locked'); };
  await f.nodes.lockReconnect.onclick();
  assert.equal(f.nodes.lockHint.textContent, 'lock.temp');
  assert.equal(f.nodes.lockForm.hidden, false);
  assert.equal(f.connected, undefined);
  assert.equal(f.posts, 0);
  await f.advance(10);
  f.lease = () => fail(401, 'direct-ended');
  await f.nodes.lockReconnect.onclick();
  assert.equal(f.nodes.lockHint.textContent, 'lock.ended');
  assert.equal(f.terminated, 1);
});

test('focus retries offline checks and a confirmed sign-out returns to sign-in in place', async t => {
  const f = await fixture(t);
  const original = f.state;
  f.state = () => { throw new DOMException('late', 'TimeoutError'); };
  for (const delay of [10, 1, 2, 4, 8, 15]) await f.advance(delay);
  assert.equal(f.nodes.lockHint.textContent, 'lock.timeout');
  f.state = original;
  f.events.focus();
  await settle();
  assert.equal(f.nodes.lockForm.hidden, false);
  f.logout = () => ({});
  await f.nodes.lockLeave.onclick();
  assert.equal(f.logoutID, 'old');
  assert.equal(f.nodes.lockedScreen.open, false);
  assert.equal(f.terminated, 1);
  assert.equal(f.connected, undefined);
});

test('offline logout stays visible and local exit ignores late state, without claiming revocation', async t => {
  const f = await fixture(t);
  f.logout = () => fail(503);
  await f.nodes.lockLeave.onclick();
  f.state = () => fail(502);
  await f.advance(10);
  assert.equal(f.nodes.lockError.textContent, 'lock.logoutFailed');
  assert.equal(f.nodes.lockLocal.hidden, false);
  window.confirm = () => false;
  f.nodes.lockLocal.onclick();
  assert.equal(f.terminated, 0);
  let resolve;
  f.state = () => new Promise(done => { resolve = done; });
  const slow = f.events.online();
  window.confirm = () => true;
  f.nodes.lockLocal.onclick();
  resolve({id:'old',kind:'fixed',locked:true});
  await slow;
  assert.equal(f.message, 'lock.localNotice');
  assert.equal(f.terminated, 1);
  assert.equal(f.nodes.lockedScreen.open, false);
  assert.equal(f.connected, undefined);
});

test('an uncertain unlock cannot sign out the wrong login or use the lease shortcut', async t => {
  const f = await fixture(t);
  f.auth = () => { f.state = () => fail(502); throw new TypeError('lost'); };
  let reads = 0;
  f.lease = () => { reads++; };
  await f.submit();
  await f.nodes.lockReconnect.onclick();
  await f.nodes.lockLeave.onclick();
  assert.equal(f.nodes.lockLeave.hidden, true);
  assert.equal(f.nodes.lockLocal.hidden, false);
  assert.equal(f.logoutID, undefined);
  assert.equal(reads, 0);
  assert.equal(f.posts, 1);
  assert.equal(f.connected, undefined);
});

test('a fresh locked tab offers local exit even before its first state check resolves', async t => {
  let resolve;
  const f = await fixture(t, 'fixed', id => {
    assert.equal(id, undefined);
    return new Promise(done => { resolve = done; });
  });
  assert.equal(f.nodes.lockLeave.hidden, true);
  assert.equal(f.nodes.lockLocal.hidden, false);
  await f.nodes.lockLeave.onclick();
  assert.equal(f.logoutID, undefined);
  window.confirm = () => true;
  f.nodes.lockLocal.onclick();
  resolve({id:'old', kind:'fixed', locked:true});
  await settle();
  assert.equal(f.message, 'lock.localNotice');
  assert.equal(f.nodes.lockedScreen.open, false);
  assert.equal(f.terminated, 1);
});
