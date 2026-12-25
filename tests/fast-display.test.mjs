import test from 'node:test';
import assert from 'node:assert/strict';
import { beginFastDisplay, compatible, displayed } from '../web/fast-display.js';
import { createViewGate } from '../web/view-lifecycle.js';
import { inputSender } from '../web/input-sender.js';

function run(vpn = false, onProof) {
  const timers = new Map(), log = [];
  const controller = beginFastDisplay({
    sequence: 3, vpn, onProof,
    schedule(msTask, ms) { timers.set(ms, msTask); return ms; },
    clear(ms) { timers.delete(ms); },
    send(msg) { log.push(msg); return true; },
    notice: value => { if (value) log.push(value); },
    complete: () => log.push('open'), fallback: () => log.push('retry'),
  });
  return { ...controller, timers, log };
}

test('same-sized display, late receipt, reordered HTTP, wrapped RTP and host confirmation', () => {
  const x = run();
  x.message('view-frame:2:91');
  x.frame(91);
  x.message('view-open:3');
  x.frame(0xfffffff0);
  x.message('view-frame:3:4294967293');
  x.commit();
  assert.deepEqual(x.log, []);
  x.frame(30);
  x.message('view-open:1');
  assert.deepEqual(x.log, ['view-ready:3:4294967293']);
  x.message('view-open:3');
  x.retry();
  assert.equal(x.timers.size, 0);
  assert.deepEqual(x.log, ['view-ready:3:4294967293','open']);
  assert.equal(displayed(0, 0), true);
  for (const invalid of [undefined, null, -1, 0x100000000, 999999, 1.5]) assert.equal(displayed(invalid, 3), false);
});

test('a static frame may precede the proof and POST completion', () => {
  let confirmed = 0;
  const x = run(false, () => confirmed++);
  x.frame(47);
  x.message('view-frame:3:47');
  assert.deepEqual(x.log, []);
  assert.equal(confirmed, 0);
  x.commit();
  x.frame(48);
  assert.equal(confirmed, 1);
  assert.deepEqual(x.log, ['view-ready:3:47']);
  x.cancel();
  x.message('view-open:3');
  assert.equal(x.log.length, 1);
});

for (const vpn of [false,true]) test('bounded retry and cancellation, VPN = ' + vpn, () => {
  const x = run(vpn);
  assert.deepEqual([...x.timers.keys()], vpn ? [500,1500,2500,6000] : [300,1000,2500,4000]);
  x.commit();
  x.message('view-frame:3:88');
  x.frame(87);
  for (const callback of [...x.timers.values()]) callback();
  x.frame(90);
  x.retry();
  assert.deepEqual(x.log, ['switching','request-keyframe','slow','retry']);
  const y = run(vpn);
  const queued = [...y.timers.values()];
  y.cancel();
  for (const callback of queued) callback();
  assert.deepEqual(y.log, []);
});

test('only the most recent manual switch may reopen the same session', () => {
  const active = {displayID:'A',viewSequence:1}, gate = createViewGate();
  gate.begin('B',active);
  active.viewSequence++;
  gate.begin('A',active);
  assert.equal(gate.ready(active,active,'A'),false);
  assert.equal(gate.confirmSwitch(active,active,'B',1),false);
  assert.equal(gate.confirmSwitch(active,{},'A',2),false);
  assert.equal(gate.confirmSwitch(active,active,'A',2),true);
  assert.equal(gate.pending,false);
});

test('incompatible offers and missing compositor metadata require full negotiation', () => {
  const active = { hasFrameStamp:true, id:'abc', viewReady:true, pc:{connectionState:'connected'},
    audio:true, offerView:{codec:'auto',hdr:false,lan:false} };
  const host = {platform:'macos',fastDisplay:1}, prefs = {codec:'auto',audio:true};
  active.offerView.fps = 60;
  assert.ok(!compatible(active,host,{},{...prefs,fps:120}));
  assert.ok(compatible(active,host,{},{...prefs,fps:60}));
  assert.ok(compatible(active,host,{},{...prefs,fps:30}));
  for (const change of [{codec:'H264'}, {lan:true}, {hdr:true}, {audio:false}])
    assert.ok(!compatible(active,host,{hdr:true},{...prefs,...change}));
  assert.ok(!compatible(active,host,{},prefs,{maxWidth:2000,maxHeight:1000}));
  assert.ok(!compatible(active,host,{isVirtual:true},prefs));
  assert.ok(!compatible({...active,changingAudio:true},host,{},prefs));
  assert.ok(!compatible({...active,hasFrameStamp:false},host,{},prefs));
  assert.ok(!compatible(active,{}, {},prefs));
});

test('tagged keyboard and pointer input, legacy packets before switching', () => {
  const packets = [];
  const channel = {readyState:'open',bufferedAmount:0,send: b => packets.push([...new Uint8Array(b)])};
  const send = inputSender(channel,channel);
  const key = {type:'key',action:'down',code:'KeyA'};
  send(key);
  send.selectView(0x01020304);
  send(key);
  send({type:'pointer',action:'down',x:.4,y:.5});
  send({type:'pointer',action:'move',x:.5,y:.6});
  send.cancelPending();
  assert.equal(packets[0][0],5);
  assert.deepEqual(packets[1],[10,1,2,3,4,...packets[0]]);
  assert.deepEqual(packets[2].slice(0,6),[10,1,2,3,4,2]);
  assert.deepEqual(packets[3].slice(0,6),[10,1,2,3,4,1]);
});
