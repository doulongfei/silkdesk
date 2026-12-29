import test from 'node:test';
import assert from 'node:assert/strict';
import { autoStream } from '../web/auto-stream.js';

const host = { platform: 'macos', directLock: true, adaptiveStream: 1 };
const plan = { fps: 60, geometry: { pixelWidth: 3840, pixelHeight: 2160 } };
const healthy = { capture: 60, receive: 60, display: 59, jitterMs: 3, bufferMs: 18,
  received: 500, target: 40, loss: 0, dropped: 0 };
const vpn = { jitterMs: 51, bufferMs: 97, target: 5.2, display: 13 };
const noop = async () => {};
function setup(vpnPath = false, profile = plan) {
  const policy = autoStream({ ...host, vpnPath }, {}, profile);
  let time = 0;
  const pair = { currentRoundTripTime: 0.145, id: 'a' };
  return { policy, pair, async run(n, overrides = {}, apply = noop) {
    for (let i = 0; i < n; i++) await policy.sample({ ...healthy, ...overrides }, pair, time += 1000, apply);
  } };
}

test('adaptive profiles require a capable direct Mac and leave preferences untouched', () => {
  for (const other of [{ directLock:false }, { platform:'linux' }, { adaptiveStream:undefined }])
    assert.equal(autoStream({ ...host, ...other }, {}, plan), null);
  for (const prefs of [{ lan:true }, { dataSaver:true }]) assert.equal(autoStream(host, prefs, plan), null);
  assert.deepEqual(setup().policy.current, { autoHeight:1440, fps:60, maxBitrateMbps:30 });
  assert.deepEqual(setup(true).policy.current, { autoHeight:1080, fps:60, maxBitrateMbps:15 });
});

test('motion under pressure drops one step, respects cooldown, recovers and backs off a bad trial', async () => {
  const { policy, run } = setup();
  await run(7, vpn);
  assert.equal(policy.current.autoHeight, 1440);
  await run(1, vpn);
  assert.equal(policy.current.autoHeight, 1080);
  await run(4, vpn);
  assert.equal(policy.current.fps, 60);
  await run(1, vpn);
  assert.equal(policy.current.fps, 30);
  await run(19);
  assert.equal(policy.current.fps, 30);
  await run(1);
  assert.equal(policy.current.fps, 60);
  await run(2, { ...vpn, loss: 8 });
  assert.equal(policy.reason, 'rollback');
  assert.equal(policy.current.fps, 30);
  await run(29);
  assert.equal(policy.current.fps, 30);
  await run(1);
  assert.equal(policy.current.fps, 60);
});

test('idle desktops, sparse packets, missing data and stable RTT never force a downgrade', async () => {
  const { policy, pair, run } = setup(true);
  pair.currentRoundTripTime = 0.25;
  for (const extra of [{idle:true}, {capture:2}, {received:4}, {bufferMs:null}])
    await run(30, { ...vpn, ...extra });
  await run(30, { target:2, mbps:0.1 });
  assert.equal(policy.reason, '');
  await run(2, { ...vpn, dropped:10 });
  assert.equal(policy.current.fps, 30);
  await run(2, { ...vpn, dropped:10 });
  assert.equal(policy.current.autoHeight, 720);
});

test('upgrades require headroom, bound geometry and reset warmup on path changes', async () => {
  const { policy, run, pair } = setup(true, {fps:120,geometry:{pixelWidth:1440,pixelHeight:2560}});
  await run(30, {target:6});
  assert.equal(policy.current.autoHeight, 1080);
  await run(19);
  pair.id = 'b';
  await run(24);
  assert.equal(policy.current.autoHeight, 1080);
  await run(1);
  assert.equal(policy.current.autoHeight, 1440);
  await run(40, { autoFpsLimit: 65 });
  assert.equal(policy.current.fps, 60);
  await run(20, { autoFpsLimit: 120 });
  assert.equal(policy.current.fps, 120);
  assert.equal(policy.current.autoHeight, 1440);
});

test('only one update can run, no unconfirmed state change or automatic reconnect on failure', async () => {
  const { policy, run } = setup();
  let count = 0, reject;
  const post = () => { count++; return new Promise((_, fail) => { reject = fail; }); };
  await run(7, vpn);
  const pending = run(1, vpn, post);
  await run(10, vpn, post);
  assert.equal(count, 1);
  reject(new Error('timeout'));
  await pending;
  await run(30, vpn, post);
  assert.equal(count, 1);
  assert.equal(policy.reason, 'paused');
  assert.equal(policy.current.autoHeight, 1440);
});

test('sparse reception under load can downshift even without emitted frames', async () => {
  const { policy, run } = setup(true);
  const sparse = {capture:59, received:18, receive:2, display:2, loss:12, bufferMs:null};
  await run(12, sparse);
  assert.equal(policy.current.fps, 60);
  await run(2, {...sparse, target:1.2});
  assert.equal(policy.current.fps, 30);
  await run(2, {...sparse, bufferMs:240, target:1.2});
  assert.equal(policy.current.autoHeight, 720);
});

test('stable long-distance VPN upgrades only with extra headroom', async () => {
  const { policy, run, pair } = setup(true);
  pair.currentRoundTripTime = 0.22;
  await run(27, {target:12});
  assert.equal(policy.current.autoHeight, 1080);
  await run(20, {target:14});
  assert.equal(policy.current.autoHeight, 1440);
});

test('a 720p viewport skips the redundant 1080p30 step and cannot climb to 1440p', async () => {
  const { policy, run } = setup(true, {fps:60,geometry:{pixelWidth:1280,pixelHeight:720}});
  await run(8, vpn);
  assert.deepEqual(policy.current, {autoHeight:720, fps:30, maxBitrateMbps:4});
  await run(60);
  assert.deepEqual(policy.current, {autoHeight:1080, fps:60, maxBitrateMbps:15});
});
