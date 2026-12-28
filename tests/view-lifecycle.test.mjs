import test from 'node:test';
import assert from 'node:assert/strict';
import { createViewGate, coalesceRefresh, optionalStorage, tabOwnership } from '../web/view-lifecycle.js';
import { installLock } from '../web/direct-lock.js';
import { installTransfer } from '../web/transfer.js';
import { installClipboard } from '../web/transfer-clipboard.js';
import { createTransferQueue } from '../web/transfer-queue.js';

const noop = () => {};
const flush = () => new Promise(resolve => setImmediate(resolve));
const stub = () => ({
  open:false, querySelectorAll:()=>[], addEventListener:noop, focus:noop,
  showModal(){ this.open=true }, close(){ this.open=false },
  classList:{add:noop,remove:noop,toggle:noop}
});
const raw={}, handlers={}, sent=[], requests=[];
const el = name => raw[name] ??= stub();
globalThis.window = {addEventListener:(type,fn)=>handlers[type]=fn};
globalThis.document = {getElementById:el,body:stub(),addEventListener:noop};
globalThis.requestAnimationFrame=noop;
globalThis.XMLHttpRequest = class {
  upload={}; status=200; responseText='{"path":"tx/a","name":"a"}';
  open(method,url){this.url=url}
  setRequestHeader(){}
  send(file){this.name=file?.name; sent.push(this)}
  abort(){this.aborted=true; this.onabort?.()}
};
globalThis.fetch = async (url,opts) => {
  requests.push({url, body:JSON.parse(opts.body), signal:!!opts.signal});
  return {ok:true,text:async()=>'{}'};
};

test('identical geometry, delayed frames and superseded display choices', () => {
  const gate = createViewGate();
  const a = { displayID:'A' }, b = { displayID:'B' }, other = { displayID:'B' };
  gate.begin('B', a);
  assert.equal(gate.ready(a, a, 'B'), false);
  assert.equal(gate.ready(other, b, 'B'), false);
  gate.begin('A', b);
  assert.equal(gate.ready(b, b, 'B'), false);
  assert.ok(gate.pending);
  const fresh = { displayID:'A' };
  assert.ok(gate.ready(fresh, fresh, 'A'));
  assert.ok(!gate.pending);
});

test('a burst during status read applies only the trailing snapshot', async () => {
  const reads = [], applied = [];
  const refresh = coalesceRefresh(() => new Promise(r => reads.push(r)), v => applied.push(v), assert.fail);
  const done = refresh();
  refresh(); refresh();
  assert.equal(reads.length, 1);
  reads[0](1920);
  await flush();
  reads[1](2560);
  await done;
  assert.deepEqual(applied, [2560]);
});

test('denied storage and quota errors do not interrupt a selection', () => {
  for (const name of ['blocked','quota']) {
    Object.defineProperty(globalThis, name, { configurable:true, get() {
      if (name === 'blocked') throw Error('SecurityError');
      return { setItem() { throw Error('QuotaExceededError'); } };
    } });
    const storage = optionalStorage(name);
    assert.equal(storage.getItem('id'), null);
    storage.setItem('id', 'B');
    assert.equal(storage.getItem('id'), 'B');
    storage.removeItem('id');
    assert.equal(storage.getItem('id'), null);
    delete globalThis[name];
  }
});

test('two simultaneous claims have one winner, no claim before ready', () => {
  const sent = [], lost = [];
  function tab(id) {
    const channel = { postMessage: data => sent.push(data) };
    const owner = tabOwnership({channel, id, now: () => 1, lost: () => lost.push(id)});
    owner.select('A', 'login');
    return { channel, owner };
  }
  const a = tab('a'), b = tab('b');
  assert.equal(sent.length, 0);
  a.owner.ready('A','login'); b.owner.ready('A','login');
  a.channel.onmessage({data:sent[1]}); b.channel.onmessage({data:sent[0]});
  b.channel.onmessage({data:{...sent[0], login:'other', time:3}});
  assert.deepEqual(lost,['a']);
});

test('manual lock shields before host reply, then reconciles a lost response', async t => {
  t.mock.method(globalThis, 'setTimeout', noop);
  let rejectLock, hostLocked = false, closeCount = 0;
  const lock = installLock({ api(url,method,body,options) {
    if (url.endsWith('lease')) return Promise.resolve({id:'id',seconds:600,recovery:120});
    if (url.endsWith('state')) return Promise.resolve({id:'id', locked:hostLocked});
    assert.ok(options.signal);
    return new Promise((_, reject) => { rejectLock = reject; });
  }, t:v=>v, release:()=>assert.equal(lock.shielded,false), shutdown:()=>closeCount++, privacy:noop, verified:noop });
  const old = globalThis.setInterval;
  globalThis.setInterval = noop;
  t.after(() => { globalThis.setInterval = old; });
  lock.sync(true,'id'); await flush();
  const first = el('lockDirect').onclick();
  assert.ok(lock.shielded && el('lockForm').hidden);
  rejectLock(Error('timeout')); await first;
  assert.equal(el('lockRetry').hidden, false);
  const retry = el('lockRetry').onclick();
  hostLocked = true;
  rejectLock(Error('offline')); await retry;
  assert.equal(el('lockForm').hidden, false);
  assert.equal(closeCount, 1);
});

test('late enumeration never enqueues and a stale clipboard commit never posts', async () => {
  let current={id:'A'}, finish;
  const ui=installTransfer({stage:stub(),getDisplay:()=>({id:'A'}),getCurrent:()=>current});
  const file={isFile:true,name:'a',file:callback=>{finish=callback}};
  const drop=handlers.drop({
    preventDefault:noop, dataTransfer:{types:['Files'],items:[{webkitGetAsEntry:()=>file}]},
    target:{closest:()=>({dataset:{dest:'downloads'}})}
  });
  current=null;ui.cancelTransfers();ui.resetSession();
  finish({name:'a',size:11});await drop;
  assert.equal(sent.length,0);
  const clip = installClipboard({getCurrent:()=>current,hideTransferToast:noop});
  current = { id:'B' };
  await assert.rejects(clip.commitDroppedFiles(['file'],{sessionKey:'A'},0), {aborted:true});
  assert.deepEqual(requests, []);
});

test('cancel aborts an in-flight clipboard commit, no success or replay', async () => {
  let signal, finish;
  const queue = createTransferQueue(assert.fail, (_,__,options) => {
    signal = options.signal;
    return new Promise(r => { finish = r; });
  });
  queue([{file:{name:'a'},size:1,status:'pending'}], ['a'], 'clipboard', {sessionKey:'A'});
  sent.at(-1).onload();
  await flush();
  queue.cancelAll();
  assert.ok(signal.aborted);
  finish(true);
  await flush();
});

test('folder commit keeps the requested Linux root and resolved Mac root', async () => {
  for (const platform of ['linux', 'macos']) {
    let paths;
    const queue = createTransferQueue(noop, files => { paths = files; return false; }, () => ({platform}));
    const done = queue([{file:{name:'one.txt'},size:1,status:'pending',topLevel:'dir',isTopDir:true}],
      [{name:'dir',isDir:true}], 'clipboard', {sessionKey:'A', silent:true});
    const upload = sent.at(-1);
    upload.responseText = JSON.stringify({path: platform === 'linux' ? 'id/one.txt' : 'id/dir/one.txt'});
    upload.onload();
    assert.ok(await done);
    assert.equal(paths.length, 1);
    assert.match(paths[0], /^[^/]+\/dir$/);
  }
});

for (const lost of [false, true]) {
  test('unlock preserves the page and only submits the passcode once, lost response = ' + lost, async t => {
    const old = globalThis.setInterval;
    globalThis.setInterval = noop;
    t.after(() => { globalThis.setInterval = old; });
    let submits = 0, reconnects = 0, unlockAttempt;
    const lock = installLock({ async api(path, method, body) {
      if (path.endsWith('lease')) return { id:'old', seconds:60 };
      if (path.endsWith('state')) return submits ? { id:'new', locked:false, unlockAttempt } : { id:'old', locked:true };
      if (path.endsWith('status')) return { directLoginID:'new' };
      if (path.endsWith('auth')) { unlockAttempt = body.unlockAttempt; submits++; if (lost) throw Error('dropped'); return {}; }
    }, t:v=>v, shutdown:noop, privacy:noop, verified:noop, reconnect() { reconnects++; } });
    lock.sync(true, 'old');
    lock.show();
    await flush();
    el('lockCode').value = 'passcode';
    await el('lockForm').onsubmit({ preventDefault:noop });
    assert.equal(submits, 1);
    assert.equal(reconnects, 1);
    assert.equal(el('lockCode').value, '');
    assert.equal(lock.locked, false);
    assert.equal(lock.loginID, undefined);
  });
}
