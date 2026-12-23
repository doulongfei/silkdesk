import test from 'node:test';
import assert from 'node:assert/strict';
import { watchLease } from '../web/direct-lock.js';

function harness() {
  let now = 100000;
  const state = { locks: 0, guard: false, seconds: 0, reads: 0 };
  const watch = watchLease({
    now: () => now,
    read() { state.reads++; return state.read(); },
    warn(seconds) { state.seconds = seconds; },
    cover(on) { state.guard = on; },
    lock() { state.locks++; },
  });
  return Object.assign(state, {
    watch,
    lease(seconds, id = 'a', warn = true) { state.read = () => ({ seconds, id, warn }); },
    fail(status) { state.read = () => { throw {status}; }; },
    advance(seconds) { now += seconds * 1000; return watch.tick(); },
  });
}

test('lock warning follows the host and a late action can renew a login', async () => {
  const h = harness();
  h.lease(35);
  await h.watch.start();
  assert.equal(h.seconds, 0);
  await h.advance(2);
  assert.equal(h.reads, 1);
  h.lease(30);
  await h.advance(3);
  assert.equal(h.seconds, 30);
  h.lease(600);
  const pending = h.advance(30);
  assert.equal(h.guard, true);
  await pending;
  assert.equal(h.guard, false);
  assert.equal(h.seconds, 0);
  assert.equal(h.locks, 0);
});

test('loss of network shields the frame until host confirmation, then locks once', async () => {
  const h = harness();
  h.lease(2, 'a', false);
  await h.watch.start();
  assert.equal(h.seconds, 0);
  h.fail(429);
  await h.advance(1);
  assert.equal(h.locks, 0);
  h.fail(0);
  await h.advance(1);
  assert.equal(h.guard, true);
  assert.equal(h.locks, 0);
  h.fail(401);
  await h.advance(1);
  await h.advance(1);
  assert.equal(h.locks, 1);
});

test('stopping a watch invalidates in-flight responses and detects login replacement', async () => {
  const h = harness();
  let resolve;
  h.read = () => new Promise(done => { resolve = done; });
  const old = h.watch.start();
  h.watch.stop();
  h.lease(60);
  await h.watch.start();
  resolve({seconds:0});
  await old;
  assert.equal(h.locks, 0);
  h.lease(60, 'new');
  await h.advance(5);
  assert.equal(h.locks, 1);
});

test('zero lease or rejected policy immediately locks', async () => {
  const h = harness();
  h.lease(0);
  await h.watch.start();
  h.fail(403);
  await h.watch.start();
  assert.equal(h.locks, 2);
});
