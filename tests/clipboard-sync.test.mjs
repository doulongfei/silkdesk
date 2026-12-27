import test from 'node:test';
import assert from 'node:assert/strict';
import { installClipboard } from '../web/transfer-clipboard.js';
import { decodeHostMessage } from '../web/input-sender.js';
import { extractClipboardData, readLocalClipboard } from '../web/clipboard-data.js';

const noop = () => {};
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms));
const text = value => ({ kind: 'text', text: value });
function setup(t, extra = {}) {
  const old = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  const oldFetch = globalThis.fetch;
  t.after(() => {
    globalThis.fetch = oldFetch;
    delete globalThis.window;
    delete globalThis.document;
    delete globalThis.navigator;
    if (old) Object.defineProperty(globalThis, 'navigator', old);
  });
  const requests = [], writes = [], hints = [];
  let current = { id: 'a' }, login = 'alice';
  globalThis.window = new EventTarget();
  globalThis.document = Object.assign(new EventTarget(), { hidden: false, hasFocus: () => true });
  const cb = Object.assign(new EventTarget(), {
    readText: async () => { throw Error('denied'); },
    writeText: async v => writes.push(v),
  });
  Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { clipboard: cb } });
  globalThis.fetch = async (url, opts) => {
    requests.push({ url, ...opts });
    return { ok: true, text: async () => JSON.stringify({ revision: 2, ok: true }) };
  };
  const clip = installClipboard({
    getCurrent: () => current, getLoginID: () => login, getHostName: () => 'Mac',
    getHost: () => ({ platform: 'macos' }), showClipboardSurface: noop,
    showTransferToast: (msg, opts) => hints.push({ msg, opts }), hideTransferToast: noop, ...extra,
  });
  return { clip, cb, requests, writes, hints, next: (id, auth = login) => { current = { id }; login = auth; } };
}

test('unavailable or empty local clipboard never pastes unknown host contents', async t => {
  const { clip, requests } = setup(t);
  assert.equal(await clip.syncClipboardBeforePaste(), false);
  assert.equal(await clip.syncClipboardBeforePaste({ kind: 'empty' }), false);
  assert.equal(requests.length, 0);
});

test('same text is uploaded again after reconnect or login rotation', async t => {
  const { clip, requests, next } = setup(t);
  const payload = text('中文\nconst a = 1;\t✓');
  assert.equal(await clip.syncClipboardBeforePaste(payload), true);
  clip.resetSession();
  next('b');
  assert.equal(await clip.syncClipboardBeforePaste(payload), true);
  next('b', 'bob');
  assert.equal(await clip.syncClipboardBeforePaste(payload), true);
  assert.equal(requests.length, 3);
  for (const req of requests) assert.equal(JSON.parse(req.body).text, payload.text);
  assert.equal(requests.at(-1).headers['X-Login-ID'], 'bob');
});

test('remote copy retains native formats, a new local payload wins even without blur', async t => {
  const { clip, cb, requests } = setup(t);
  cb.readText = async () => 'old';
  clip.configure({mode:'send'});
  clip.noteRemoteClipboardAction();
  await clip.handleRemoteMessage(notice(1));
  await tick();
  assert.equal(await clip.syncClipboardBeforePaste(text('old')), true);
  assert.equal(requests.length, 0);
  assert.equal(await clip.syncClipboardBeforePaste(text('new')), true);
  assert.equal(requests.length, 1);
});

test('clipboard changes carry a version without broadcasting any copied content', () => {
  assert.deepEqual(decodeHostMessage(Uint8Array.of(0x17, 42, 0, 0, 0)), {type:'clipboard-change', revision:42});
  assert.equal(decodeHostMessage(Uint8Array.of(0x17, 1)), null);
});

test('clipboard commit failure and stale async reads never send paste', async t => {
  const { clip, next } = setup(t);
  globalThis.fetch = async () => ({ ok:false, status:409, text: async () => '{}' });
  assert.equal(await clip.syncClipboardBeforePaste(text('demo')), false);
  let finish;
  const pending = clip.syncClipboardBeforePaste(new Promise(r => finish = r));
  next('other');
  finish(text('late'));
  assert.equal(await pending, false);
});


const json = data => ({ ok: true, text: async () => JSON.stringify(data) });
const notice = revision => ({ type: 'clipboard-change', revision });

test('remote revisions are pulled on demand, clipboard echoes retain native content', async t => {
  const { clip, writes } = setup(t);
  const urls = [];
  globalThis.fetch = async (url, opts) => {
    urls.push(url);
    assert.equal(opts.headers['X-Login-ID'], 'alice');
    return json({ kind: 'text', text: '你好', revision: 7 });
  };
  assert.ok(await clip.handleRemoteMessage(notice(7)));
  assert.deepEqual(writes, ['你好']);
  assert.match(urls[0], /session=a.*revision=7/);
  assert.ok(await clip.syncClipboardBeforePaste(text('你好')));
  await clip.handleRemoteMessage(notice(7));
  assert.equal(urls.length, 1);
});

test('a newer notice and a session reset both invalidate delayed GETs', async t => {
  const { clip, writes } = setup(t);
  const get = [];
  globalThis.fetch = () => new Promise(resolve => get.push(resolve));
  const first = clip.handleRemoteMessage(notice(5));
  const second = clip.handleRemoteMessage(notice(6));
  get[1](json({ ...text('new'), revision: 6 }));
  await second;
  get[0](json({ ...text('old'), revision: 5 }));
  await first;
  const third = clip.handleRemoteMessage(notice(7));
  clip.resetSession();
  get[2](json({ ...text('stale'), revision: 7 }));
  await third;
  assert.deepEqual(writes, ['new']);
});

test('sync direction, formats and focus gate automatic traffic', async t => {
  const { clip, requests } = setup(t);
  clip.configure({ mode: 'send' });
  await clip.handleRemoteMessage(notice(2));
  clip.configure({ mode: 'receive' });
  assert.equal(await clip.send(), false);
  assert.equal(await clip.syncClipboardBeforePaste(text('local')), true); // host-native only
  clip.configure({ mode: 'off' });
  await clip.handleRemoteMessage(notice(3));
  clip.configure({ mode: 'both', text: false, files: false });
  assert.equal(await clip.syncClipboardBeforePaste(text('local')), false);
  assert.equal(await clip.syncClipboardBeforePaste({ kind: 'files', files: [{}] }), false);
  document.hidden = true;
  await clip.handleRemoteMessage(notice(4));
  assert.equal(requests.length, 0);
});

test('explicit clipboard reads and background permission checks are separate', async t => {
  const { cb, clip, requests } = setup(t);
  let reads = 0;
  cb.readText = async () => { reads++; return 'local'; };
  navigator.permissions = { query: async () => ({ state: 'prompt' }) };
  clip.noteRemoteClipboardAction();
  await tick();
  assert.equal(reads, 0);
  assert.ok(await clip.send());
  assert.equal(reads, 1);
  assert.equal(requests.length, 1);
  navigator.permissions.query = async () => ({ state: 'granted' });
  clip.configure({mode:'send'});
  clip.noteRemoteClipboardAction();
  await clip.handleRemoteMessage(notice(1));
  await tick();
  assert.ok(await clip.syncClipboardBeforePaste(text('new local')));
  assert.equal(requests.length, 2);
});

test('native paste events retain folders, named images, screenshots and both text representations', () => {
  const file = name => new File(['a'], name, { type: 'image/png' });
  assert.equal(extractClipboardData({ files: [file('image.png')] }).kind, 'image');
  assert.equal(extractClipboardData({ files: [file('vacation.png')] }).kind, 'files');
  const folder = { isDirectory: true, name: '设计' };
  assert.equal(extractClipboardData({ items: [{ kind:'file', webkitGetAsEntry: () => folder }] }).entries[0], folder);
  assert.deepEqual(extractClipboardData({ getData: type => type === 'text/html' ? '<b>hi</b>' : 'hi' }),
    { kind: 'html', text: 'hi', html: '<b>hi</b>' });
});

test('PNG goes over authenticated binary HTTP in both directions', async t => {
  const { cb, clip } = setup(t);
  const png = new Blob([new Uint8Array([1, 2, 3])], { type: 'image/png' });
  globalThis.ClipboardItem = class { constructor(items) { this.items = items; } };
  t.after(() => { delete globalThis.ClipboardItem; });
  let received;
  cb.write = async ([item]) => { received = item.items['image/png']; };
  const calls = [];
  globalThis.fetch = async (path, opts) => {
    calls.push([path, opts]);
    if (opts.method === 'POST') return { ok:true, json:async () => ({ ok:true, revision:1 }) };
    if (path.includes('/png?')) return { ok:true, blob:async () => png };
    return json({ kind: 'image', revision: 3 });
  };
  assert.equal(await clip.syncClipboardBeforePaste({ kind: 'image', blob: png }), true);
  assert.equal(calls[0][1].body, png);
  assert.equal(calls[0][1].headers['X-Login-ID'], 'alice');
  assert.ok(await clip.handleRemoteMessage(notice(3)));
  assert.equal(received, png);
  assert.match(calls[2][0], /png\?session=a&revision=3/);
});

test('remote file offer requires a click and is revoked on identity change', async t => {
  const { clip, hints, next } = setup(t);
  let got = 0, clicked = 0;
  globalThis.fetch = async () => {
    got++;
    return json({ kind:'files', revision:10, files:[{name:'empty.zip',token:'abc',folder:true}] });
  };
  document.body = { append: noop };
  document.createElement = () => ({ click() { clicked++; }, remove:noop });
  await clip.handleRemoteMessage(notice(10));
  assert.equal(got, 1);
  assert.equal(clicked, 0);
  next('b');
  hints.at(-1).opts.onAction();
  assert.equal(clicked, 0);
});

test('oversized text, image and missing acknowledgment cannot trigger paste', async t => {
  const { clip, requests } = setup(t);
  assert.equal(await clip.syncClipboardBeforePaste(text('中'.repeat(710000))), false);
  assert.equal(await clip.syncClipboardBeforePaste({kind:'image', blob:{type:'image/png',size:20971521}}), false);
  assert.equal(requests.length, 0);
  globalThis.fetch = async () => json({});
  assert.equal(await clip.syncClipboardBeforePaste(text('abc')), false);
});

test('file queue cancellation and signal propagation prevent a delayed paste', async t => {
  let finish, signal;
  const { clip } = setup(t, { uploadFiles: (_, ctx) => {
    signal = ctx.signal;
    return new Promise(resolve => { finish = resolve; });
  } });
  const pending = clip.syncClipboardBeforePaste({ kind:'files', files:[{name:'a'}] });
  await tick();
  clip.cancelPending();
  assert.ok(signal.aborted);
  finish(true);
  assert.equal(await pending, false);
});

test('a copy shortcut without host confirmation cannot authorize stale paste', async t => {
  const { clip, requests } = setup(t);
  clip.noteRemoteClipboardAction();
  assert.equal(await clip.syncClipboardBeforePaste(), false);
  assert.equal(requests.length, 0);
  assert.equal(await clip.syncClipboardBeforePaste(text('fresh')), true);
  assert.equal(requests.length, 1);
});

test('confirmed Finder clipboard remains native on fast paste and explicit display switch', async t => {
  const { clip, next } = setup(t);
  const calls = [];
  globalThis.fetch = async (url, opts) => {
    calls.push([url, opts.method]);
    return json({ kind: 'files', revision: 22, files:[{name:'dir.zip',folder:true,token:'ticket'}] });
  };
  clip.noteRemoteClipboardAction();
  const pending = clip.syncClipboardBeforePaste({kind:'empty'});
  await tick(5);
  await clip.handleRemoteMessage(notice(22));
  assert.equal(await pending, true);
  clip.resetSession({displaySwitch:true});
  next('B');
  assert.equal(await clip.syncClipboardBeforePaste(text('old')), true);
  assert.deepEqual(calls.map(c => c[1]), ['GET','GET']);
  assert.match(calls[1][0], /session=B.*revision=22/);
  clip.resetSession({displaySwitch:true});
  next('C','bob');
  assert.equal(await clip.syncClipboardBeforePaste(text('old')), false); // malformed POST acknowledgment
  assert.equal(calls[2][1], 'POST');
});

test('another tab disabling clipboard sync cancels pending local sends', async t => {
  const { clip, requests } = setup(t);
  let done;
  const pending = clip.syncClipboardBeforePaste(new Promise(resolve => { done = resolve; }));
  window.dispatchEvent(Object.assign(new Event('storage'), { key: 'silkdesk.clipboard.v1', newValue: '{"mode":"off"}' }));
  done(text('cancel'));
  assert.equal(await pending, false);
  assert.equal(clip.preferences().mode, 'off');
  assert.equal(requests.length, 0);
});

test('an older POST acknowledgment cannot paste over a newer copy, including after counter wrap', async t => {
  const { clip, writes } = setup(t);
  for (const [old, latest] of [[7, 8], [0xffffffff, 0]]) {
    clip.resetSession();
    let complete;
    globalThis.fetch = async (_, options) => options.method === 'POST'
      ? new Promise(resolve => { complete = resolve; })
      : json({ ...text('newer'), revision: latest });
    const pending = clip.syncClipboardBeforePaste(text('sent'));
    await tick();
    await clip.handleRemoteMessage(notice(latest));
    complete(json({ ok:true, revision:old }));
    assert.equal(await pending, false);
    await clip.handleRemoteMessage(notice(old));
  }
  assert.deepEqual(writes, ['newer', 'newer']);
});

test('file markers without handles never degrade into a filename or path', async t => {
  const { clip, requests } = setup(t);
  for (const dt of [
    {types:['Files','text/plain'], files:[]},
    {items:[{kind:'file',getAsFile:()=>null}]},
    {items:[{kind:'file',webkitGetAsEntry(){throw Error('unsupported')}}]},
    {types:['text/uri-list'],getData: type => type === 'text/uri-list' ? 'file:///Users/demo/report.pdf' : 'report.pdf'},
  ]) {
    const payload = extractClipboardData({getData:()=> 'report.pdf',...dt});
    assert.equal(payload.kind,'unavailable-files');
    assert.equal(await clip.syncClipboardBeforePaste(payload),false);
  }
  assert.deepEqual(requests, []);
  assert.equal(await clip.syncClipboardBeforePaste(text('report.pdf'), {plain:true}),true);
  assert.equal(JSON.parse(requests[0].body).text,'report.pdf');
});

test('an entry-only file is retained and a broken directory batch never becomes a partial paste', () => {
  const entry={isFile:true,name:'file.txt'};
  const fileItem={kind:'file',webkitGetAsEntry:()=>entry,getAsFile:()=>null};
  assert.equal(extractClipboardData({items:[fileItem],getData:()=>entry.name}).entries[0],entry);
  const dir={kind:'file',webkitGetAsEntry:()=>({isDirectory:true,name:'photos'})};
  assert.equal(extractClipboardData({items:[dir,{kind:'file',getAsFile:()=>null}]}).kind,'unavailable-files');
});

test('the toolbar stops ambiguous async filename pastes, explicit plain text remains available', async t => {
  const {clip,cb,requests} = setup(t);
  cb.readText = async () => '项目计划.xlsx';
  assert.equal(await clip.send(),false);
  assert.equal(requests.length,0);
  assert.ok(await clip.send(true));
  assert.equal(JSON.parse(requests[0].body).text, '项目计划.xlsx');
  assert.ok(await clip.syncClipboardBeforePaste(text('计划见 项目计划.xlsx，附件已发。')));
});

test('a stale file picker cannot cross sessions or send after file sharing is disabled', t => {
  let picker, clicks = 0;
  const calls = [];
  const {clip, next} = setup(t, {onLocalPaste: data => calls.push(data)});
  document.createElement = () => picker = {click(){ clicks++; }};
  clip.chooseFiles(true);
  assert.ok(picker.webkitdirectory);
  const files = [new File(['x'], 'x.txt')];
  picker.files = files;
  next('b');
  picker.onchange();
  assert.equal(calls.length, 0);
  clip.chooseFiles();
  picker.files = files;
  picker.onchange();
  assert.deepEqual(calls, [{kind:'files',files}]);
  clip.configure({files:false});
  picker.onchange();
  clip.chooseFiles();
  assert.equal(clicks,2);
  assert.equal(calls.length,1);
});

test('local file handles take precedence over a previous Finder download after returning', async t => {
  const uploads = [];
  const {clip, next} = setup(t, {uploadFiles:async (data, opts) => {
    uploads.push([data, opts.sendOnly, opts.sessionKey]);
    return {handled:true};
  }});
  next('test');
  globalThis.fetch = async () => json({kind:'files',revision:9,files:[{name:'old',token:'old'}]});
  await clip.handleRemoteMessage(notice(9));
  window.dispatchEvent(new Event('blur'));
  const data = {kind:'files', files:[new File(['new'], 'new.txt')]};
  assert.deepEqual(await clip.syncClipboardBeforePaste(data),{handled:true});
  assert.deepEqual(uploads,[[data,false,'test']]);
});

test('send-only picker fallback never probes Finder or injects paste',async t=>{
  let picker;
  const uploads=[];
  const {clip,cb,hints,requests}=setup(t,{
    uploadFiles:async(data,opts)=>{uploads.push([data.files[0].name,opts.sendOnly]);return true;},
    onLocalPaste:assert.fail,
  });
  document.createElement=()=>picker={click(){}};
  cb.readText=async()=> 'report.pdf';
  assert.equal(await clip.send(),false);
  hints.at(-1).opts.onAction();
  picker.files=[new File(['hello'],'report.pdf')];
  picker.onchange();
  await tick();
  assert.deepEqual(uploads,[['report.pdf',true]]);
  assert.equal(requests.length,0);
});

test('immediate remote Finder paste keeps the remote selection despite stale local file handles',async t=>{
  const {clip}=setup(t,{uploadFiles:assert.fail});
  globalThis.fetch=async()=>json({kind:'files',revision:21,files:[{name:'new',token:'t'}]});
  clip.noteRemoteClipboardAction();
  await clip.handleRemoteMessage(notice(21));
  assert.equal(await clip.syncClipboardBeforePaste({kind:'files',files:[new File(['old'],'old')]}),true);
  assert.equal(await clip.syncClipboardBeforePaste({kind:'unavailable-files'}),true);
});

test('a rich representation of bare filenames must not silently turn into text',async t=>{
  const {clip,requests}=setup(t);
  for(const filename of ['main.swift','code.js','report.py']) {
    assert.equal(await clip.syncClipboardBeforePaste({kind:'html',text:filename,html:'<b>'+filename+'</b>'}),false);
  }
  assert.equal(requests.length,0);
});

test('clipboard.read handles split text without readText, preserving complete rich items and file guards', async t => {
  const { cb } = setup(t);
  const item = data => ({
    types: Object.keys(data),
    getType: async type => new Blob([data[type]], { type }),
  });
  const plain = item({ 'text/plain': '你好' });
  const html = item({ 'text/html': '<b>你好</b>' });
  delete cb.readText;
  cb.read = async () => [html, plain];
  assert.deepEqual(await readLocalClipboard(), { kind: 'text', text: '你好', html: '' });
  cb.read = async () => [item({ 'text/plain': '你好', 'text/html': '<b>你好</b>' })];
  assert.deepEqual(await readLocalClipboard(), { kind: 'html', text: '你好', html: '<b>你好</b>' });
  const badPlain = { types: ['text/plain'], getType: async () => { throw Error('NotFoundError'); } };
  cb.read = async () => [html, badPlain];
  assert.deepEqual(await readLocalClipboard(), { kind: 'html', text: '', html: '<b>你好</b>' });
  cb.read = async () => [badPlain, plain];
  assert.equal((await readLocalClipboard()).text, '你好');
  cb.read = async () => [plain, item({ 'text/uri-list': 'file:///Users/demo/a.pdf' })];
  assert.equal((await readLocalClipboard()).kind, 'unavailable-files');
  cb.read = async () => [item({ 'image/png': 'png' }), plain];
  assert.equal((await readLocalClipboard()).kind, 'image');
});
