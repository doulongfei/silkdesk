import assert from 'node:assert/strict';
import test from 'node:test';
import { restoreProfile, planStream, fitGeometry, videoCap } from '../web/stream-policy.js';
import { createPerformanceWindow, measure, number } from '../web/performance-stats.js';

const desktop = { pixelWidth: 3840, pixelHeight: 2160, refreshRate: 120 };
const lan = { ...restoreProfile({}, true), lan: true, lanSize: 'native' };
const plan = (overrides, hz = 120, screen = desktop) => planStream({ ...lan, ...overrides }, screen, hz, false, true);

test('restore preserves old auto, saver, HUD and explicit false settings', () => {
  assert.ok(restoreProfile({ fps: 30 }, true).dataSaver);
  assert.ok(restoreProfile({ maxBitrate: '6' }, true).dataSaver);
  assert.equal(restoreProfile({ fps: 30, dataSaver: false }, true).dataSaver, false);
  assert.equal(restoreProfile({ hud: true }, true).hud, true);
  assert.equal(restoreProfile({ lan: true, dataSaver: true }, true).lan, false);
  assert.equal(restoreProfile({ lan: true }, false).lan, false);
  assert.equal(plan({ lan: false }).maxBitrateMbps, 45);
  assert.equal(plan({ lan: false, dataSaver: true }).maxBitrateMbps, 3);
});
test('invalid values cannot enable LAN or inject unbounded dimensions and bitrate', () => {
  const p = restoreProfile({ lan: 'yes', lanFps: 500, lanSize: '36000', lanCap: 90, hud: {} }, true);
  assert.deepEqual(p, restoreProfile({}, true));
});
test('LAN defaults to 60 and honors per-screen and browser refresh ceilings', () => {
  assert.equal(plan({}).fps, 60);
  assert.equal(plan({ lanFps: 120 }, 90).fps, 90);
  assert.equal(plan({ lanFps: 0 }).fps, 120);
  assert.equal(plan({ lanFps: 90 }, 120, { ...desktop, refreshRate: 59.94 }).fps, 60);
  assert.equal(plan({ lanFps: 30 }).fps, 30);
});
test('portrait cap, native size and aspect ratio do not alter the real screen', () => {
  assert.equal(plan({}).size, null);
  assert.deepEqual(plan({ lanSize: '1440' }, 60, { pixelWidth: 2160, pixelHeight: 3840 }).size,
    { maxWidth: 1440, maxHeight: 2560 });
  assert.deepEqual(fitGeometry({ pixelWidth: 3840, pixelHeight: 1600 }, { maxWidth: 1920, maxHeight: 1080 }),
    { pixelWidth: 1920, pixelHeight: 800 });
  assert.deepEqual(plan({ lanSize: '1080' }).geometry, { pixelWidth: 1920, pixelHeight: 1080 });
  assert.equal(desktop.pixelWidth, 3840);
});
test('Mac quality ceilings exceed auto, retain explicit limits and leave other hosts alone', () => {
  for (const [size, auto, high] of [['1080', 25, 35], ['1440', 35, 50], ['2160', 45, 65]]) {
    const g = plan({ lanSize: size }).geometry;
    assert.equal(videoCap(lan, g, true), high);
    assert.equal(videoCap({lan:false}, g, true), auto);
    assert.equal(videoCap({lan:false}, g, false), null);
  }
  assert.equal(plan({ lanFps: 120, lanSize: '1440' }).maxBitrateMbps, 65);
  assert.equal(plan({ lanCap: 10 }).maxBitrateMbps, 10);
  assert.equal(restoreProfile({lan:true, lanCap:65}, true).lanCap, 65);
});

function sample(t) {
  return {
    video: { timestamp: t * 1000, framesReceived: 60*t, framesDecoded: 59*t, framesDropped: t,
      totalDecodeTime: 0.236*t, jitterBufferDelay: 0.12*t, jitterBufferEmittedCount: 60*t,
      packetsLost: t, packetsReceived: t*99, bytesReceived: 125000*t },
    host: { sampleTimeMs: 5000 + t*1000, framesCaptured: 58*t, idleSamples: 0,
      framesEncoded: 60*t, framesSent: 60*t, totalEncodeTime: 0.3*t, targetBitrate: 18000000, bitrateCap: 35000000 },
    presented: 57*t,
  };
}
test('one-second metrics separate capture, encode, present, buffering and loss', () => {
  const s = measure(sample(1), sample(0));
  assert.deepEqual([s.capture, s.encode, s.sent, s.receive, s.decode, s.display], [58,60,60,60,59,57]);
  assert.deepEqual([s.mbps, s.limit, s.target, s.loss], [1,35,18,1]);
  assert.deepEqual([number(s.encMs, 1), number(s.decMs, 1), number(s.bufferMs, 1)], ['5.0','4.0','2.0']);
});
test('host clock is independent, missing counters stay unavailable and idle requires evidence', () => {
  const a = sample(0), b = sample(1);
  b.host.sampleTimeMs += 1000;
  assert.equal(measure(b,a).encode, 30);
  b.host.framesCaptured = 0;
  assert.equal(measure(b,a).idle, false);
  b.host.idleSamples = 8;
  assert.equal(measure(b,a).idle, true);
  const sparse = measure({ video: { timestamp: 1000 } },a);
  assert.equal(sparse.idle,false);
  assert.equal(number(sparse.display),'—');
  assert.equal(sparse.bufferMs,null);
});
test('10/60 second windows reset across sessions, tracks, suspension and counter resets', () => {
  const tick = createPerformanceWindow();
  const update = (t,id=1) => { const s=sample(t); return tick(id,s.video,s.host,s.presented); };
  assert.equal(update(0).decode,null);
  for (let i=1;i<65;i++) update(i);
  const s = update(65);
  assert.deepEqual([s.ten.dropped,s.minute.dropped,s.ten.decode],[10,60,59]);
  assert.equal(update(66,2).ten,null);
  assert.equal(update(71,2).decode,null);
  assert.equal(update(1,2).decode,null);
  assert.equal(tick(2,{ ...sample(2).video,id:'other' },null,null).decode,null);
});

import { bufferGoal, createJitterBufferController } from '../web/codec.js';
import { selectedVideoPair } from '../web/performance-stats.js';

test('jitter follows selected transport, rises promptly and recovers through 15–20 ms RTT', () => {
  const a = {type:'candidate-pair', id:'a', nominated:true, state:'succeeded', currentRoundTripTime:0.1};
  const b = {...a, id:'b', currentRoundTripTime:0.002};
  const report = new Map([['a', a],['b', b],['t',{selectedCandidatePairId:'b'}]]);
  assert.equal(selectedVideoPair(report,{transportId:'t'}),b);
  const jb = createJitterBufferController(), rx = {jitterBufferTarget:null};
  jb.setReceiver(rx);
  const stable = {received:200, jitterMs:1, loss:0, dropped:0};
  jb.sample(b,stable);
  assert.equal(rx.jitterBufferTarget,0);
  jb.sample(a,stable);
  assert.equal(rx.jitterBufferTarget,15);
  jb.sample(a,{...stable, loss:5});
  assert.equal(rx.jitterBufferTarget,45);
  a.currentRoundTripTime = 0.017;
  for (let i=0;i<2;i++) jb.sample(a,stable);
  assert.equal(rx.jitterBufferTarget,45);
  jb.sample(a,stable);
  assert.equal(rx.jitterBufferTarget,5);
  jb.sample(a,{...stable,jitterMs:100});
  assert.equal(rx.jitterBufferTarget,80);
  jb.reset();
  assert.equal(rx.jitterBufferTarget,null);
  const hint = {playoutDelayHint:null};
  jb.setReceiver(hint);
  jb.sample(a,stable);
  assert.equal(hint.playoutDelayHint,0.005);
  jb.sample(b,stable);
  assert.equal(hint.playoutDelayHint,0);
  assert.equal(bufferGoal(null, 2, 0, 0),null);
});

test('capture, UDP completion, receiver buffer counters and view boundaries', () => {
  const a=sample(0), b=sample(1);
  for(const [i,s] of [a,b].entries()){
    Object.assign(s.host,{timedCaptures:i*20,captureWaitMs:i*60,sendDelayMs:i*240,sendDrops:i,coalescedFrames:3*i});
    Object.assign(s.video,{jitter:0.004,jitterBufferMinimumDelay:i*0.06,jitterBufferTargetDelay:i*0.18,nackCount:2*i});
  }
  const m = measure(b,a);
  assert.deepEqual([m.waitMs,m.sendMs,m.sendDrops,m.coalesced,m.jitterMs,m.minBufferMs,m.targetBufferMs,m.nack],[3,4,1,3,4,1,3,2]);
  const tick = createPerformanceWindow(), session = {viewSequence:1};
  tick(session, a.video, a.host, 0);
  session.viewSequence++;
  assert.equal(tick(session,b.video,b.host,60).sendMs,null);
});
