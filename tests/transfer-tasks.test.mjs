import { test } from 'node:test';
import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';
import { TransferTasks, supportsTasks, reconcile, hash, verifyReplacement, BLOCK } from '../web/transfer-tasks.js';

async function until(check) {
  const timeout = Date.now() + 10000;
  while (!check()) {
    if (Date.now() > timeout) assert.fail('Timed out waiting for transfer state');
    await sleep(2);
  }
}
const file = (name, size = 11) => ({ relPath: name, size, file: new File([new Uint8Array(size)], name) });
const lost = () => { throw new TypeError('connection dropped'); };

function fixture(t, before = () => {}, after = () => {}) {
  let login = 'login-1', session = 'screen-A', seq = 0;
  const calls = [], slots = [], pages = [], batches = new Map();
  let count = 0, sealed = false, delivered = false, active = 0, maximum = 0;
  async function send(job, op, options = {}) {
    if (!batches.has(job.id)) batches.set(job.id, batches.size === 0 ? slots : []);
    const rows = batches.get(job.id);
    const { query = {}, data, headers = {} } = options;
    const index = query.item;
    const call = { op, index, data, headers, login: job.login, key: job.key, session: query.session };
    calls.push(call);
    await before(call);
    let reply = { count, sealed, delivered, size: BLOCK + 5, tag: '"v1"' };
    if (op === 'create' && job.download) sealed = reply.sealed = true;
    if (op === 'manifest') {
      pages.push(data.length);
      count = reply.count = Math.max(count, query.start + data.length);
    }
    if (op === 'seal') sealed = reply.sealed = true;
    if (op === 'deliver') delivered = reply.delivered = true;
    if (index !== undefined) {
      const slot = rows[index] ??= { offset: 0, chain: '', done: false };
      if (op === 'chunk' || op === 'complete') {
        assert.equal(Number(headers['X-Transfer-Offset']), slot.offset);
        assert.equal(slot.done, false);
        if (op === 'chunk') {
          maximum = Math.max(maximum, ++active);
          slot.offset += data.byteLength;
          assert.equal(await hash(data), headers['X-Transfer-SHA256']);
          active--;
          slot.chain = headers['X-Transfer-Chain'];
        } else slot.done = true;
      }
      reply = { ...reply, ...slot };
    }
    if (op === 'range') reply = new Uint8Array(headers.Range.startsWith('bytes=0-') ? BLOCK : 5);
    await after(call, reply);
    return reply;
  }
  const tasks = new TransferTasks({ current: () => session, interaction: () => seq, login: () => login,
    render() {}, canSend: () => true, send, notify: assert.fail });
  t.after(() => tasks.cancelAll());
  return {
    tasks, calls, slots, pages, max: () => maximum,
    change() { seq++; session = session === 'screen-A' ? 'screen-B' : 'screen-A'; tasks.invalidateGesture(); },
    unlock() { login = 'login-2'; tasks.setLocked(false); },
    add: (items = [file('a')], destination = 'downloads', options = {}) =>
      tasks.add(items, [{ name: 'a' }], destination, { sessionKey: session, ...options }),
  };
}

test('capability is explicit and never inferred from a new viewer alone', () => {
  assert.ok(supportsTasks({ platform: 'macos', transferProtocol: 1 }));
  assert.ok(!supportsTasks({ platform: 'macos' }));
  assert.ok(!supportsTasks({ platform: 'linux', transferProtocol: 1 }));
});

test('20 display switches and ordinary lock keep queued items in the frozen batch, concurrency ≤ 2', async t => {
  let switched = false;
  const f = fixture(t, ({ op }) => {
    if (switched || op !== 'chunk') return;
    switched = true;
    for (let i = 0; i < 20; i++) f.change();
    f.tasks.setLocked(true);
  });
  const items = Array.from({ length: 1000 }, (_, i) => file('目录/' + i, i === 0 ? 0 : 2));
  items.push({ isDir: true, size: 0, relPath: '目录/empty' });
  const job = f.add(items);
  await until(() => job.state === 'done');
  assert.equal(job.completedFiles, 1001);
  assert.equal(f.calls.filter(x => x.op === 'create').length, 1);
  assert.deepEqual(f.pages, [128,128,128,128,128,128,128,105]);
  assert.ok(f.max() <= 2);
  assert.ok(f.slots.every(slot => slot.done));
});

for (const op of ['chunk', 'complete', 'finish']) {
  test('lost ' + op + ' acknowledgement never duplicates or resends a committed file', async t => {
    let drop = true;
    const f = fixture(t, undefined, call => {
      if (drop && call.op === op) { drop = false; lost(); }
    });
    const job = f.add([file('a', BLOCK + 5)]);
    if (op !== 'finish') await until(() => job.state === 'network');
    f.tasks.wake();
    f.tasks.wake();
    await until(() => job.state === 'done');
    assert.deepEqual(f.calls.filter(c => c.op === 'chunk').map(c => c.headers['X-Transfer-Offset']), ['0', String(BLOCK)]);
    assert.equal(f.calls.filter(x => x.op === 'complete').length, 1);
    assert.equal(f.calls.filter(x => x.op === 'create').length, 1);
    assert.equal(job.uploadedBytes, BLOCK + 5);
  });
}

test('interruption while locked waits for rotated login, then retries the uncommitted chunk once', async t => {
  let drop = true;
  const f = fixture(t, call => {
    if (call.op === 'chunk' && drop) { drop = false; f.tasks.setLocked(true); lost(); }
  });
  const job = f.add();
  await until(() => job.state === 'unlock');
  const key = job.key;
  f.tasks.wake();
  assert.equal(job.state, 'unlock');
  f.unlock();
  f.tasks.wake();
  await until(() => job.state === 'done');
  const resumed = f.calls.filter(c => c.op === 'resume');
  assert.equal(resumed.length, 1);
  const latest = f.calls.filter(c => c.op === 'chunk').at(-1);
  assert.equal(latest.login, 'login-2');
  assert.notEqual(latest.key, key);
  assert.equal(latest.key, resumed[0].headers['X-Transfer-Next']);
});

test('manual pause survives wake and unlock, even if a late block is already on disk', async t => {
  let pause = true;
  const f = fixture(t, undefined, c => {
    if (c.op === 'chunk' && pause) { pause = false; f.tasks.pause(job); }
  });
  const job = f.add();
  await until(() => job.state === 'paused');
  f.tasks.setLocked(true);
  f.unlock();
  f.tasks.wake();
  assert.equal(job.state, 'paused');
  await f.tasks.action(job);
  await until(() => job.state === 'done');
  assert.equal(f.calls.filter(c => c.op === 'chunk').length, 1);
});

test('changed app requires a fresh click, delivery acknowledgement loss never repeats paste', async t => {
  const f = fixture(t, c => { if (c.op === 'chunk') f.change(); },
    c => { if (c.op === 'deliver') lost(); });
  const job = f.add(undefined, 'clipboard');
  await until(() => job.state === 'ready');
  assert.equal(f.calls.filter(c => c.op === 'deliver').length, 0);
  await f.tasks.action(job);
  await until(() => job.state === 'network');
  f.tasks.wake();
  await until(() => job.state === 'done');
  assert.deepEqual(f.calls.filter(c => c.op === 'deliver').map(c => c.session), ['screen-B']);
});

test('cancel and authorization errors stop the queue without downgrading the protocol', async t => {
  const f = fixture(t, c => { if (c.op === 'chunk') throw { status: 403 }; });
  const job = f.add();
  await until(() => job.state === 'expired');
  f.tasks.wake();
  assert.equal(job.key, null);
  assert.equal(job.items[0].file, null);
  const next = f.add();
  f.tasks.cancel(next);
  await sleep(10);
  assert.equal(f.tasks.jobs.has(next.id), false);
  assert.equal(f.calls.filter(c => c.op === 'complete').length, 0);
});

test('download retries from the last resolved write and closes only once', async t => {
  const writes = [];
  let closed = 0, drop = true;
  const f = fixture(t, c => {
    if (c.op === 'range' && !c.headers.Range.startsWith('bytes=0-') && drop) { drop = false; lost(); }
  });
  const job = f.add([{ size: 0 }], 'download', { token:'token', handle: { async createWritable() {
    return { write: async p => writes.push(p.position), close: async () => closed++, abort: async () => {} };
  } } });
  await until(() => job.state === 'network');
  assert.equal(job.uploadedBytes, BLOCK);
  assert.equal(closed, 0);
  f.tasks.wake();
  await until(() => job.state === 'done');
  assert.deepEqual(writes, [0, BLOCK]);
  assert.equal(closed, 1);
  assert.equal(f.calls.filter(c => c.op === 'create').length, 1);
  assert.ok(f.calls.filter(c => c.op === 'range').every(c => c.headers['If-Range'] === '"v1"'));
});

test('a different prefix or unknown receipt cannot be spliced into a task', async () => {
  const bytes = new Uint8Array([1,2,3]);
  const original = new File([bytes], 'a', { lastModified: 5 });
  const chain = await hash(new TextEncoder().encode(await hash(bytes)));
  const item = { file: original, size: 3, offset: 3, chain };
  assert.ok(await verifyReplacement(item, original));
  assert.equal(await verifyReplacement(item, new File(['zzz'], 'a', { lastModified: 5 })), false);
  assert.throws(() => reconcile(item, { offset: 3, chain: 'wrong', done: true }));
  assert.throws(() => reconcile(item, { offset: 4, chain, done: true }));
});

test('download creation response lost during lock uses resume and the same snapshot, never a second token', async t => {
  const f = fixture(t, undefined, call => {
    if (call.op === 'create') { f.tasks.setLocked(true); lost(); }
  });
  const job = f.add([{ size: 0 }], 'download', { token:'once', handle: { async createWritable() {
    return { write: async () => {}, close: async () => {}, abort: async () => {} };
  } } });
  await until(() => job.state === 'unlock');
  f.unlock();
  await until(() => job.state === 'done');
  assert.equal(f.calls.filter(c => c.op === 'create').length, 1);
  assert.equal(f.calls.filter(c => c.op === 'resume').length, 1);
  assert.equal(job.uploadedBytes, BLOCK + 5);
});

test('confirmation is consumed by pause or blur, not replayed by continue', async t => {
  let waiting = true;
  const f = fixture(t, call => {
    if (call.op === 'status' && waiting) { waiting = false; f.tasks.pause(job); }
  });
  const job = f.add(undefined, 'clipboard', { interaction:-1 });
  await until(() => job.state === 'ready');
  await f.tasks.action(job);
  await until(() => job.state === 'paused');
  await f.tasks.action(job);
  await until(() => job.state === 'ready');
  assert.equal(f.calls.filter(c => c.op === 'deliver').length, 0);
});

test('explicit lock-and-pause blocks new chunks locally and revocation only cancels clipboard tasks', async t => {
  let started = false;
  const f = fixture(t, call => {
    if (call.op === 'chunk' && !started) {
      started = true;
      f.tasks.setLocked(true, true);
    }
  });
  const queued = f.add([file('a', BLOCK + 1)]);
  const clip = f.add([file('b')], 'folder', { clipboardOrigin:true });
  await until(() => queued.state === 'unlock');
  f.tasks.policy(false, true);
  assert.equal(f.tasks.jobs.has(clip.id), false);
  assert.equal(f.tasks.jobs.has(queued.id), true);
  f.unlock();
  await until(() => queued.state === 'done');
  assert.equal(queued.uploadedBytes, BLOCK + 1);
});
