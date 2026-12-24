import test from 'node:test';
import assert from 'node:assert/strict';
import { collectDroppedItems, installTransfer } from '../web/transfer.js';

const flush = () => new Promise(r => setImmediate(r));
const file = name => new File(['hello'], name);
const dir = (name, ...batches) => ({ name, isDirectory:true,
  createReader: () => ({readEntries: cb => cb(batches.shift() || [])}) });
const entry = name => ({ name, isFile:true, file: cb => cb(file(name)) });

test('folder enumeration exhausts all batches, including empty subfolders, and propagates errors', async () => {
  const signal = new AbortController().signal;
  const folder = dir('目录', [entry('a')], [dir('nested', [entry('二.png')]), dir('empty')]);
  const { items,topLevelNames } = await collectDroppedItems([folder,entry('readme')],[],signal);
  assert.deepEqual(items.map(i => i.relPath), ['目录/a','目录/nested/二.png','目录/empty','readme']);
  assert.equal(items[2].isDir,true);
  assert.deepEqual(topLevelNames, [{name:'目录',isDir:true},{name:'readme',isDir:false}]);
  const broken = {isFile:true,name:'missing',file:(_,reject)=>reject(Error('missing'))};
  await assert.rejects(collectDroppedItems([entry('a'),broken],[],signal),/missing/);
  const picked = Object.assign(file('e'),{webkitRelativePath:'a/b/c/d/e'});
  assert.equal((await collectDroppedItems([], [picked],signal)).items[0].relPath,'a/b/c/d/e');
  let deep=entry('end');
  for(let i=0;i<32;i++) deep=dir('a',[deep]);
  await assert.rejects(collectDroppedItems([deep],[],signal));
});

function harness(t, kind='folder') {
  const calls=[], uploads=[], nodes={}, elements=[];
  const stub = () => Object.assign(new EventTarget(),{
    children:[],style:{},querySelectorAll:()=>[],append(){},remove(){},setAttribute(){},getAttribute(){},
    insertBefore(node){this.children.push(node)},classList:{add(){},remove(){},toggle(){}},
  });
  let ui;
  t.after(()=>{ document.getElementById('transferToast').hidden=true; ui?.hideToast(); ui?.resetSession(); });
  const save = key => Object.getOwnPropertyDescriptor(globalThis,key);
  const put = (key,value) => {
    const old=save(key);
    Object.defineProperty(globalThis,key,{configurable:true,value,writable:true});
    t.after(()=>{ if(old) Object.defineProperty(globalThis,key,old); else delete globalThis[key]; });
  };
  put('window',new EventTarget());
  put('document',Object.assign(new EventTarget(),{
    getElementById:id=>nodes[id]??=stub(),
    createElement(){const node=stub(); elements.push(node);return node;},
  }));
  put('requestAnimationFrame',f=>f());
  put('XMLHttpRequest',class {
    upload={}; headers={}; status=200;
    open(method,url){this.url=url;}
    setRequestHeader(k,v){ this.headers[k]=v; }
    send(file){this.file=file;uploads.push(this);}
    abort(){this.aborted=true;this.onabort();}
    respond(status=200, size=this.file.size){
      this.status=status;
      this.responseText=JSON.stringify({size,destination:this.headers['X-Destination'],path:'batch/'+this.file.name});
      this.onload();
    }
  });
  put('fetch',async (url,opts)=>{
    calls.push({url,opts});
    const result=url.includes('/target?') ? {kind,ticket:'opaque',label:'Documents'} : {ok:true,revision:11};
    return {ok:true,text:async()=>JSON.stringify(result)};
  });
  ui=installTransfer({stage:stub(),getCurrent:()=>({id:'s1'}),getLoginID:()=> 'user',
    getHost:()=>({platform:'macos'})});
  return {ui,uploads,calls, retry:()=>elements.find(e=>e.className==='tqRetry'),
    paste:(names,opts)=>ui.syncClipboardBeforePaste({kind:'files',files:names.map(file)},opts)};
}

test('Finder uploads use a scoped ticket, no client destination path and no clipboard commit',async t=>{
  const {paste,uploads,calls}=harness(t);
  const done=paste(['一.txt','empty.txt']);
  await flush();
  assert.equal(calls.length,1);
  assert.equal(calls[0].url,'/api/clipboard/target?session=s1');
  assert.equal(uploads.length,2);
  for(const xhr of uploads) {
    assert.equal(xhr.url,'/api/clipboard/upload?session=s1&ticket=opaque');
    assert.equal(xhr.headers['X-Login-ID'],'user');
    assert.equal(xhr.headers['X-Destination'],'folder');
    assert.equal(xhr.headers['X-Destination-Path'],undefined);
    assert.equal(await xhr.file.text(),'hello');
    xhr.respond();
  }
  assert.deepEqual(await done,{handled:true});
  assert.equal(calls.length,1);
});

test('native app and send-only paths commit once with session, never probe for send-only',async t=>{
  const {paste,uploads,calls}=harness(t,'clipboard');
  for (const sendOnly of [false,true]) {
    const done=paste(['one.txt'],{sendOnly});
    await flush();
    assert.equal(uploads.at(-1).url,'/api/clipboard/upload?session=s1');
    uploads.at(-1).respond();
    assert.equal(await done,true);
    assert.deepEqual(JSON.parse(calls.at(-1).opts.body),{files:['batch/one.txt'],scopedPaste:true});
  }
  assert.equal(calls.length,3);
});

test('retry reuses the same transfer ID and only resends confirmed failed items', async t=>{
  const {paste,uploads,calls,retry}=harness(t);
  const done=paste(['one','two']);
  await flush();
  uploads[0].respond();
  uploads[1].respond(503);
  assert.equal(await done,false);
  assert.equal(retry().hidden,false);
  retry().onclick();
  assert.equal(uploads.length,3);
  assert.equal(uploads[2].file.name,'two');
  assert.equal(uploads[2].headers['X-Transfer-Id'],uploads[1].headers['X-Transfer-Id']);
  uploads[2].respond();
  await flush();
  assert.equal(calls.length,1);
});

test('size mismatch is unconfirmed, cannot be replayed, and session teardown aborts streams', async t=>{
  const {paste,uploads,calls,retry,ui}=harness(t,'clipboard');
  const done=paste(['one']);
  await flush();
  uploads[0].respond(200,0);
  assert.equal(await done,false);
  assert.equal(retry().hidden,true);
  retry().onclick();
  assert.equal(uploads.length,1);
  const another=paste(['two']);
  await flush();
  ui.resetSession();
  assert.equal(await another,false);
  assert.ok(uploads[1].aborted);
  assert.equal(calls.length,2);
});
