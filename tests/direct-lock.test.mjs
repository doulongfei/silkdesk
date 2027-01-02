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

test('privacy shield does not wait for idle/expiry, even with no first lease',async()=>{
  for (const first of [false,true]) {
    const h=harness();
    if (first) h.lease(86400); else h.fail(0);
    await h.watch.start();
    h.fail(503);
    await h.advance(11);
    assert.equal(h.guard,false);
    await h.advance(1);
    assert.equal(h.guard,true);
    h.lease(80);
    await h.advance(5);
    assert.equal(h.guard,false);
    assert.equal(h.locks,0);
  }
});
test('recovery uses host budget, shortened by hard and idle deadlines', async()=>{
  const {retryDeadline}=await import('../web/direct-lock.js');
  for (const grace of [60,120,300,600]) {
    assert.equal(retryDeadline({seconds:3600,recovery:grace},500),500+grace*1000);
    assert.equal(retryDeadline({seconds:30,recovery:grace},500),30500);
  }
  assert.equal(retryDeadline({seconds:60},500),0);
});

test('manual lease retry discards a pending check and its late rejection', async () => {
  let reject, stale, calls = 0, locked = false, covered = false;
  const watch = watchLease({
    read(signal) {
      if (++calls === 1) return new Promise((_, fail) => { stale = signal; reject = fail; });
      return {id:'active', seconds:600};
    },
    warn() {}, lock() { locked = true; }, cover(on) { covered = on; },
  });
  const first = watch.start();
  await watch.tick(true, true);
  assert.ok(stale.aborted);
  reject({status:401});
  await first;
  assert.equal(calls, 2);
  assert.equal(covered, false);
  assert.equal(locked, false);
});
