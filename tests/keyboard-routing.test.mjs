import test from 'node:test';
import assert from 'node:assert/strict';
import { installInput } from '../web/input.js';
import { readKeys, editBinding, saveKeys } from '../web/keyboard-settings.js';
import { bindingRisk, binding, matchAction, shortcut, validBinding, label, remoteCombo } from '../web/keyboard-shortcuts.js';
import { canSwapCtrlCmd } from '../web/input-soft-keyboard.js';

const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const displays = [{id:'a'}, {id:'b'}];
function setup(t, extra = {}, platform = 'Win32') {
  const saved = Object.getOwnPropertyDescriptor(globalThis,'navigator');
  Object.defineProperty(globalThis, 'navigator', {configurable:true, value:{platform,userAgent:'Chrome'}});
  const data = new Map();
  globalThis.localStorage = {getItem: k => data.get(k) ?? null, setItem:(k,v) => data.set(k,v)};
  globalThis.window = new EventTarget();
  const panel = {open:false};
  globalThis.document = Object.assign(new EventTarget(),{getElementById:id => id === 'panel' ? panel : null});
  const sent = [], actions = [];
  const stage = Object.assign(new EventTarget(), {focus(){}, contains:() => true});
  const frame = {left:0,top:0,width:100,height:100};
  const input = installInput({
    stage, softKeyboard:new EventTarget(), zoom:{frame,viewport:frame}, touchViewer:false,
    getHost:() => ({platform:'macos',displays}), getDisplay:() => displays[0], getSwapCtrlCmd:() => true, setSwapCtrlCmd:()=>{},
    send:event => {sent.push(event); return true;}, runShortcut:action => actions.push(action), ...extra,
  });
  function dispatch(target, type, code, mods=0, opts={}) {
    const e = Object.assign(new Event(type, {cancelable:true}), {
      code, key:code, ctrlKey:!!(mods&2), altKey:!!(mods&4), shiftKey:!!(mods&1), metaKey:!!(mods&8),
      getModifierState:() => false, ...opts,
    });
    target.dispatchEvent(e);
    return e.defaultPrevented;
  }
  const down = (...args) => dispatch(stage,'keydown',...args);
  const up = (...args) => dispatch(stage,'keyup',...args);
  const take = () => sent.splice(0).map(e => [e.action, e.code, e.modifiers]);
  t.after(() => {
    input.releaseAll(false);
    for (const k of ['window','document','localStorage','navigator']) delete globalThis[k];
    if (saved) Object.defineProperty(globalThis,'navigator',saved);
  });
  return {input, data, panel, stage, sent, actions, take, down, up, dispatch, keys: input.desktopKeys};
}

test('migrate v1 in place, retain overrides/disabled flags and validate stored chords', t => {
  const {data} = setup(t);
  const old = {map:{AltRight:'Meta', KeyA:'Meta'},capture:false,altTab:false,prefix:'Ctrl+Shift'};
  data.set('silkdesk.desktopKeys.v1', JSON.stringify(old));
  const settings = readKeys();
  assert.deepEqual(settings.map,{AltRight:'Meta'});
  assert.equal(settings.capture,false);
  assert.equal(settings.altTab,false);
  assert.deepEqual(binding(settings,'release'),{chord:'Ctrl+Shift+KeyZ',enabled:true,auto:false});
  assert.deepEqual(settings,readKeys());
  assert.equal(JSON.parse(data.get('silkdesk.desktopKeys.v1')).prefix,old.prefix);
  assert.equal(editBinding(settings,'fullscreen',{chord:'Ctrl+Shift+KeyZ'}),'release');
  assert.equal(editBinding(settings,'release',{enabled:false}),null);
  assert.equal(editBinding(settings,'fullscreen',{chord:'Ctrl+Alt+Enter'}),null);
  saveKeys(settings);
  assert.equal(binding(readKeys(),'fullscreen').chord,'Ctrl+Alt+Enter');
  assert.equal(binding(readKeys(),'release').enabled,false);
  for (const bad of ['KeyX','Shift+KeyX','Ctrl+Ctrl+KeyC','Ctrl+Alt+Delete','Win+KeyL','Ctrl+<i>'])
    assert.equal(validBinding(bad),false);
});
test('auto Esc fallback only in limited mode, optional controls stay remote', () => {
  const chord = code => ({ctrlKey:true,altKey:true,code});
  assert.equal(matchAction(chord('KeyE'),{},true),'escape');
  const keys = {};
  editBinding(keys,'escape',{auto:true});
  assert.equal(matchAction(chord('KeyE'),keys,true),null);
  assert.equal(matchAction(chord('KeyE'),keys,false),'escape');
  editBinding(keys,'escape',{enabled:false});
  assert.equal(matchAction(chord('KeyE'),keys,false),null);
  assert.equal(matchAction(chord('KeyE'),{},false),'escape');
  for (const code of ['KeyZ','KeyA','KeyK']) assert.equal(matchAction(chord(code),{}),null);
  assert.equal(shortcut({...chord('Numpad2'),key:'End'}, {}, displays, 'a'),null);
  assert.equal(shortcut({...chord('Numpad2'),key:'2'}, {}, displays, 'a').display.id,'b');
});
test('completed prefixes are kept local for quick and slow shortcuts, repeat and keyup', async t => {
  const {down, up, actions, sent} = setup(t);
  for (const ms of [0,80,180,500]) {
    down('ControlRight',2); down('AltRight',6);
    await wait(ms);
    down('Digit2',6); down('Digit2',6,{repeat:true});
    up('ControlRight',4); up('AltRight'); up('Digit2');
    assert.equal(actions.shift()?.display?.id, 'b');
    assert.deepEqual(actions,[]);
    assert.deepEqual(sent,[]);
  }
});
test('right Alt, AltGraph and IME do not fire local actions while protected', t => {
  const {down, up, actions, keys, input, panel} = setup(t);
  for (const mode of ['auto','protect','both']) {
    keys.altGr = mode;
    down('ControlLeft',2);
    down('AltRight',6,mode === 'protect' ? {} : {key:'AltGraph'});
    down('KeyF',6); up('KeyF',6); up('AltRight',2); up('ControlLeft');
    input.releaseAll();
  }
  down('KeyF',6,{isComposing:true}); up('KeyF',6);
  down('KeyF',6,{keyCode:229}); up('KeyF',6);
  panel.open = true;
  down('KeyF',6); up('KeyF',6);
  assert.deepEqual(actions,[]);
});
test('switch app repeatedly, reverse, then restore Option before Q', t => {
  const {down,up,take} = setup(t);
  down('AltLeft',4); down('Tab',4); up('Tab',4);
  down('ShiftLeft',5); down('Tab',5); up('Tab',5); up('ShiftLeft',4);
  down('KeyQ',4); up('KeyQ',4); up('AltLeft');
  assert.deepEqual(take(), [
    ['down','MetaLeft',8],['down','Tab',8],['up','Tab',8],
    ['down','ShiftLeft',9],['down','Tab',9],['up','Tab',9],['up','ShiftLeft',8],
    ['up','MetaLeft',0],['down','AltLeft',4],['down','KeyQ',4],['up','KeyQ',4],['up','AltLeft',0],
  ]);
});
test('switch modes, explicit overrides and window blur', t => {
  const {down,up,take,keys} = setup(t);
  for (const [mode,override,mask] of [['native',null,8],[false,null,4],['safe','Control',2]]) {
    keys.altTab = mode;
    keys.map.AltRight = override;
    down('AltRight',4); down('Tab',4); up('Tab',4); down('KeyQ',4);
    window.dispatchEvent(new Event('blur'));
    up('AltRight'); up('KeyQ');
    const events = take();
    assert.equal(events.find(e => e[1] === 'KeyQ')[2], mask);
    assert.equal(events.at(-1)[2],0);
  }
});
test('simultaneous Ctrl sides and two physical keys sharing one wire code', t => {
  const {down,up,take,keys} = setup(t);
  down('ControlLeft',2); down('ControlRight',2); up('ControlLeft',2);
  down('KeyS',2); up('KeyS',2); up('ControlRight');
  assert.equal(take()[2][2],8);
  keys.map.MetaLeft = 'Meta';
  down('ControlLeft',2); down('MetaLeft',10); up('ControlLeft',8); up('MetaLeft');
  assert.deepEqual(take(),[['down','MetaLeft',8],['up','MetaLeft',0]]);
});
test('one-shot Control and direct terminal chords do not copy the clipboard', t => {
  let copies = 0;
  const {down,up,input,take} = setup(t,{onRemoteClipboardAction:() => { copies++; }});
  input.armControl();
  down('KeyC'); up('KeyC'); down('KeyD'); up('KeyD');
  assert.deepEqual(take(),[['down','ControlLeft',2],['down','KeyC',2],['up','KeyC',2],['up','ControlLeft',0],['down','KeyD',0],['up','KeyD',0]]);
  input.keyCombo('ControlLeft','KeyC');
  assert.equal(copies,0);
  down('ControlLeft',2); down('KeyC',2); up('KeyC',2); up('ControlLeft');
  assert.equal(copies,1);
  input.keyCombo(['MetaLeft','AltLeft'],'Escape');
  assert.deepEqual(take().slice(-4),[['down','Escape',12],['up','Escape',12],['up','AltLeft',8],['up','MetaLeft',0]]);
});
test('click, drag and wheel receive mapped modifiers before button release', t => {
  const {down,up,stage,sent,dispatch} = setup(t);
  const point = {clientX:20,clientY:30,button:0,buttons:1};
  down('ControlRight',2); down('AltLeft',6);
  dispatch(stage,'mousedown','',6,point);
  dispatch(window,'mousemove','',6,{...point,clientX:30});
  dispatch(stage,'wheel','',6,{...point,deltaMode:1,deltaY:1,deltaX:0});
  dispatch(window,'mouseup','',6,{...point,buttons:0});
  up('AltLeft',2); up('ControlRight');
  assert.deepEqual(sent.map(e => [e.type,e.modifiers]),[['key',8],['key',12],['pointer',12],['pointer',12],['wheel',12],['pointer',12],['key',8],['key',0]]);
});
test('disconnect drops pending modifiers and new session starts clean', async t => {
  const {input,down,up,take} = setup(t);
  down('ControlLeft',2); input.releaseAll(false); await wait(170);
  up('ControlLeft'); down('KeyS'); up('KeyS');
  assert.deepEqual(take(),[['down','KeyS',0],['up','KeyS',0]]);
});
test('Windows and Linux targets and touch clients keep existing behavior', t => {
  const {down,up,take,actions,panel} = setup(t,{getHost:() => ({platform:'windows'})});
  panel.open = true;
  assert.equal(canSwapCtrlCmd('macos',true),false);
  assert.equal(canSwapCtrlCmd('linux',false),false);
  down('ControlLeft',2); down('AltLeft',6); down('KeyF',6); up('KeyF',6); up('AltLeft',2); up('ControlLeft');
  assert.equal(take()[2][2],6);
  assert.deepEqual(actions,[]);
});

test('hover never commits a local chord, including repeated screen switches', t => {
  const {down, up, actions, sent, dispatch, input} = setup(t);
  for (let i=0;i<100;i++) {
    const side = i%2 ? 'Left' : 'Right';
    down('Control'+side,2); down('Alt'+side,6);
    dispatch(window,'mousemove','',6,{clientX:20,clientY:30,buttons:0});
    const key = i%3 ? 'Digit2' : 'KeyF';
    down(key,6); down(key,6,{repeat:true}); up(key,6);
    input.releaseAll(); // fullscreenchange or display selection
    dispatch(window,'mousemove','',6,{clientX:28,clientY:30,buttons:0});
    up('Alt'+side,2); up('Control'+side);
    assert.deepEqual(actions.shift(), i%3 ? {display:displays[1]} : {fullscreen:true});
  }
  assert.equal(actions.length,0);
  assert.equal(sent.length,200);
  assert.ok(sent.every(e => e.type === 'pointer' && e.modifiers === 0));
});
test('fallback escape preserves drag and sends no synthetic mouseup', t => {
  const {down,up,stage,sent,dispatch} = setup(t);
  const point = {clientX:42,clientY:22,button:0,buttons:1};
  dispatch(stage,'mousedown','',0,point);
  down('ControlLeft',2); down('AltLeft',6); down('KeyE',6); up('KeyE',6);
  dispatch(window,'mousemove','',6,point);
  up('AltLeft',2); up('ControlLeft');
  dispatch(window,'mouseup','',0,{...point,buttons:0});
  assert.deepEqual(sent.map(e=>[e.action,e.code||e.type,e.modifiers]),[
    ['down','pointer',0],['down','Escape',0],['up','Escape',0],['move','pointer',0],['up','pointer',0]]);
});
test('temporary Control ends before overlapping D without releasing physical Control', t => {
  const {input,down,up,take} = setup(t);
  for (const physical of [false,true]) {
    input.armControl();
    if (physical) down('MetaLeft',8);
    down('KeyC'); down('KeyD'); up('KeyD'); up('KeyC');
    if (physical) up('MetaLeft');
    const frames = take();
    assert.equal(frames.find(e=>e[1]==='KeyD')[2],physical?2:0);
    assert.equal(frames.filter(e=>e[1]==='ControlLeft').length,2);
    assert.equal(frames.at(-1)[2],0);
  }
});
test('explicit AltGraph cancels adjacent synthetic Ctrl and never fires fullscreen', t => {
  const {down,up,take,actions} = setup(t);
  down('ControlLeft',2);
  down('AltRight',6,{key:'AltGraph'});
  down('KeyF',6); up('KeyF',6); up('AltRight',2); up('ControlLeft');
  assert.deepEqual(actions,[]);
  assert.deepEqual(take(),[['down','AltRight',4],['down','KeyF',4],['up','KeyF',4],['up','AltRight',0]]);
});
test('AltGr character mode supports repeat and leaves a real held Ctrl intact', t => {
  const {down,up,sent,keys,take} = setup(t);
  keys.altGr='text';
  down('ControlLeft',2);
  down('AltRight',6,{key:'AltGraph'});
  down('KeyQ',6,{key:'@'}); down('KeyQ',6,{key:'@',repeat:true});
  up('AltRight',2); up('ControlLeft'); up('KeyQ');
  assert.deepEqual(sent.splice(0),Array(2).fill({type:'text',text:'@'}));
  down('ControlLeft',2); down('KeyS',2); up('KeyS',2);
  down('AltRight',6,{key:'AltGraph'}); down('KeyQ',6,{key:'@'});
  up('KeyQ',6); up('AltRight',2); up('ControlLeft');
  assert.equal(take().find(e=>e[1]==='KeyQ')[2],12);
});
test('protected right Alt restores Option after app switching', t => {
  const {down,up,take,keys} = setup(t);
  keys.altGr = 'protect';
  down('AltLeft',4); down('Tab',4); up('Tab',4); down('AltRight',4);
  down('KeyQ',4); up('KeyQ',4); up('AltRight',4); up('AltLeft');
  const frames = take();
  assert.equal(frames.find(e=>e[1]==='KeyQ')[2],4);
  assert.equal(frames.at(-1)[2],0);
});
test('diagnostics share dynamic routing and never exit fullscreen or send keys', async t => {
  const {keys,sent} = setup(t);
  const {keyboardProbe} = await import('../web/keyboard-router.js');
  const probe = keyboardProbe(keys,()=>true,()=>({displays}),()=>false);
  const fire = (code,mods={}) => probe.process({code,preventDefault(){},...mods},true);
  assert.equal(fire('AltLeft',{altKey:true}).wire,'AltLeft');
  assert.equal(fire('Tab',{altKey:true}).wire,'MetaLeft + Tab');
  probe.reset();
  document.fullscreenElement = {};
  document.exitFullscreen = assert.fail;
  fire('F11');
  assert.equal(fire('KeyF',{ctrlKey:true,altKey:true}).action,'fullscreen');
  assert.deepEqual(sent,[]);
  probe.reset();
});
test('hover preserves committed Control and CapsLock while Alt is tentative', t => {
  const {down,up,dispatch,sent} = setup(t);
  down('ControlLeft',2); down('KeyS',2); up('KeyS',2);
  down('AltLeft',6);
  dispatch(window,'mousemove','',6,{clientX:20,clientY:30,buttons:0,getModifierState:k=>k==='CapsLock'});
  assert.equal(sent.at(-1).modifiers,24);
  down('Digit2',6); up('Digit2',6); up('AltLeft',2); up('ControlLeft');
  assert.equal(sent.at(-1).modifiers,0);
});
test('fallback Escape stays ordered after a pending paste without aborting it', async t => {
  let finish, signal;
  const {input,down,up,take}=setup(t,{onBeforePaste:(_,options)=>{
    signal=options.signal;
    return new Promise(resolve=>{finish=resolve;});
  }});
  input.keyCombo('MetaLeft','KeyV');
  down('ControlLeft',2); down('AltLeft',6); down('KeyE',6); up('KeyE',6);
  up('AltLeft',2); up('ControlLeft');
  assert.equal(signal.aborted,false);
  finish(true);
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(take(),[
    ['down','MetaLeft',8],['down','KeyV',8],['up','KeyV',8],['up','MetaLeft',0],
    ['down','Escape',0],['up','Escape',0]]);
});

const macSetup = (t, extra = {}) => setup(t, extra, 'MacIntel');

test('Mac native profile ignores cross-OS swap and preserves both physical sides', t => {
  const {down,up,take,input} = macSetup(t);
  assert.equal(input.layout.current(),'mac');
  for (const side of ['Left','Right']) {
    for (const [name,mask] of [['Meta',8],['Control',2],['Alt',4],['Shift',1]]) {
      const code=name+side;
      down(code,mask); down('KeyS',mask); up('KeyS',mask); up(code);
      assert.deepEqual(take(),[['down',code,mask],['down','KeyS',mask],['up','KeyS',mask],['up',code,0]]);
    }
  }
});
test('Mac profile changes are independent and per-side overrides survive reload', t => {
  const {input,keys,down,up,take,data} = macSetup(t,{setSwapCtrlCmd:assert.fail});
  input.layout.select('win');
  assert.equal(input.layout.swapped(),true);
  input.layout.select('custom');
  keys.map.ControlRight='Alt';
  input.saveDesktopKeys();
  assert.equal(readKeys().macSwap,true);
  assert.deepEqual(readKeys().map,{ControlRight:'Alt'});
  assert.ok(!data.has('silkdesk.swapCtrlCmd'));
  down('ControlLeft',2); up('ControlLeft'); down('ControlRight',2); up('ControlRight');
  assert.deepEqual(take().map(e=>e[1]),['MetaLeft','MetaLeft','AltRight','AltRight']);
  input.layout.select('mac'); input.saveDesktopKeys();
  assert.equal(input.layout.swapped(),false);
  assert.equal(readKeys().macSwap,undefined);
});
test('Mac Ctrl Option prefixes stay local in either order, with Option reported as AltGraph', async t => {
  const {down,up,actions,sent,dispatch,keys} = macSetup(t);
  keys.altGr='protect';
  const opt = {getModifierState:k=>k==='AltGraph'};
  for (const [code,action] of [['KeyF',{fullscreen:true}],['KeyM',{keyboardPanel:true}],
                              ['Digit2',{display:displays[1]}],['ArrowLeft',{display:displays[1]}]]) {
    for (const reverse of [false,true]) {
      if (reverse) { down('AltRight',4,opt); down('ControlLeft',6,opt); }
      else { down('ControlLeft',2); down('AltRight',6,opt); }
      if (reverse && code==='KeyF') await wait(165);
      dispatch(window,'mousemove','',6,{clientX:30,clientY:20,buttons:0});
      down(code,6,opt); down(code,6,{...opt,repeat:true}); up(code,6,opt);
      up('AltRight',2); up('ControlLeft');
      assert.deepEqual(actions.splice(0),[action]);
      assert.deepEqual(sent.splice(0).map(e=>[e.type,e.modifiers]),[['pointer',0]]);
    }
  }
});
test('Mac pass-through remains available with Option Tab disabled', t => {
  const {down,up,take,actions,keys}=macSetup(t);
  // Explicit opt-out retains the original physical Option behavior.
  keys.optionTab = false;
  for (const code of ['Tab','Space','KeyA','ArrowUp']) {
    down('AltLeft',4);
    if (code!=='Tab') down('ControlRight',6);
    const mask = code==='Tab'?4:6;
    down(code,mask); up(code,mask);
    if (code!=='Tab') up('ControlRight',4);
    up('AltLeft');
    const events=take();
    assert.equal(events.find(e=>e[1]===code)[2],mask);
    assert.equal(events.at(-1)[2],0);
  }
  assert.deepEqual(actions,[]);
});
test('Mac clipboard, terminal and missing keyup during Command chords', t => {
  let copies=0;
  const {down,up,take}=macSetup(t,{onRemoteClipboardAction:()=>copies++});
  down('ControlRight',2); down('KeyC',2); up('KeyC',2); up('ControlRight');
  assert.equal(copies,0); take();
  down('MetaLeft',8); down('KeyC',8); down('Tab',8); up('MetaLeft');
  assert.equal(copies,1);
  assert.deepEqual(take(),[['down','MetaLeft',8],['down','KeyC',8],['up','KeyC',8],
    ['down','Tab',8],['up','Tab',8],['up','MetaLeft',0]]);
});
test('Mac direct actions, Escape fallback and blur leave no modifier frames', t => {
  let locked=false;
  const {input,keys,down,up,take}=macSetup(t,{
    isKeyboardLocked:()=>locked,runShortcut:action=>input.keyCombo(...remoteCombo(action)),
  });
  const chord = code => {
    down('ControlLeft',2); down('AltLeft',6); down(code,6);
    down(code,6,{repeat:true}); up(code,6); up('AltLeft',2); up('ControlLeft');
  };
  for (const [id,code,mod,target,mask] of [
    ['previousApp','KeyA','MetaLeft','Tab',8],['spotlight','KeyP','MetaLeft','Space',8],
    ['missionControl','ArrowUp','ControlLeft','ArrowUp',2],
  ]) {
    assert.equal(binding(keys,id).enabled,false);
    assert.equal(editBinding(keys,id,{enabled:true}),null);
    chord(code);
    assert.deepEqual(take(),[['down',mod,mask],['down',target,mask],['up',target,mask],['up',mod,0]]);
  }
  chord('KeyE');
  assert.deepEqual(take(),[['down','Escape',0],['up','Escape',0]]);
  locked=true; chord('KeyE');
  assert.deepEqual(take(),[['down','Escape',0],['up','Escape',0]]);
  editBinding(keys,'escape',{auto:true});
  chord('KeyE');
  assert.equal(take().find(e=>e[1]==='KeyE')[2],6);
  down('ControlRight',2); down('AltRight',6); window.dispatchEvent(new Event('blur'));
  up('AltRight',2); up('ControlRight'); down('Escape'); up('Escape');
  assert.deepEqual(take(),[['down','Escape',0],['up','Escape',0]]);
});
test('Mac labels preserve physical storage, avoid legacy opt-in and support rebinding', t => {
  const {data,actions,keys,down,up,take}=macSetup(t);
  data.set('silkdesk.desktopKeys.v1',JSON.stringify({prefix:'Ctrl+Shift'}));
  for (const id of ['spotlight','missionControl']) assert.equal(binding(readKeys(),id).enabled,false);
  assert.equal(label('Ctrl+Alt+KeyF',true),'⌃ ⌥ F');
  assert.equal(label('Ctrl+Alt+KeyF'),'Ctrl+Alt+F');
  assert.equal(label('Shift+Win+KeyF',true),'⇧ ⌘ F');
  assert.equal(editBinding(keys,'spotlight',{enabled:true,chord:'Ctrl+Alt+KeyF'}),'fullscreen');
  assert.equal(editBinding(keys,'fullscreen',{chord:'Shift+Win+KeyF'}),null);
  down('MetaLeft',8); down('ShiftLeft',9); down('KeyF',9); up('ShiftLeft',8); up('MetaLeft');
  assert.deepEqual(actions,[{fullscreen:true}]);
  assert.deepEqual(take(),[]);
});
test('Mac client still swaps Command on a Windows host and ignores viewer-only shortcuts', t => {
  const {down,up,take,actions}=macSetup(t,{getHost:()=>({platform:'windows'})});
  down('MetaLeft',8); down('KeyC',8); up('KeyC',8); up('MetaLeft');
  assert.equal(take()[1][2],2);
  down('ControlLeft',2); down('AltLeft',6); down('KeyF',6); up('KeyF',6); up('AltLeft',2); up('ControlLeft');
  assert.deepEqual(actions,[]);
});

test('Mac Option Tab holds Command across cycles, reverses, releases on either side and blur', t => {
  const {down,up,take,keys}=macSetup(t);
  keys.altTab = false; // Windows policy is independent
  for (const side of ['Left','Right']) {
    const option = 'Alt'+side, meta = 'Meta'+side;
    down(option,4); down('Tab',4); up('Tab',4);
    down('Tab',4); up('Tab',4);
    down('ShiftLeft',5); down('Tab',5); up('Tab',5); up('ShiftLeft',4);
    if (side === 'Right') window.dispatchEvent(new Event('blur'));
    up(option);
    assert.deepEqual(take(), [
      ['down',meta,8],['down','Tab',8],['up','Tab',8],['down','Tab',8],['up','Tab',8],
      ['down','ShiftLeft',9],['down','Tab',9],['up','Tab',9],['up','ShiftLeft',8],['up',meta,0],
    ]);
  }
});
test('Mac switching respects physical remaps, custom chords and saved opt-out', t => {
  const {keys,down,up,take,actions}=macSetup(t);
  const cycle = () => {down('AltLeft',4); down('Tab',4); up('Tab',4); up('AltLeft');};
  keys.map.AltLeft='Control';
  cycle();
  assert.equal(take().find(e=>e[1]==='Tab')[2],2);
  delete keys.map.AltLeft;
  assert.equal(editBinding(keys,'spotlight',{enabled:true,chord:'Alt+Tab'}),null);
  cycle();
  assert.deepEqual(actions,[{spotlight:true}]);
  assert.deepEqual(take(),[]);
  keys.optionTab=false;
  saveKeys(keys);
  assert.equal(readKeys().optionTab,false);
});
test('Mac releases Option before Tab without losing the command down event or leaving keys held',t=>{
  const {down,up,take}=macSetup(t);
  down('AltLeft',4); down('Tab',4); up('AltLeft'); up('Tab');
  assert.deepEqual(take(),[['down','MetaLeft',8],['down','Tab',8],['up','MetaLeft',0],['up','Tab',0]]);
});

test('display shortcuts follow the live remote count without losing saved bindings', async t=>{
  const {actions,availableAction}=await import('../web/keyboard-shortcuts.js');
  const {keys}=macSetup(t);
  const screens=n=>actions.filter(id=>id.startsWith('screen') && availableAction(id,n,true));
  assert.deepEqual(screens(1),[]);
  assert.deepEqual(screens(2),['screen1','screen2']);
  assert.deepEqual(screens(3),['screen1','screen2','screen3']);
  assert.equal(screens(12).length,9);
  assert.equal(editBinding(keys,'screen3',{chord:'Ctrl+KeyU',enabled:true}),null);
  const event={code:'KeyU',ctrlKey:true};
  assert.equal(shortcut(event,keys,displays,'a',false,true),null);
  const third={id:'c'};
  assert.equal(shortcut(event,keys,[...displays,third],'a',false,true).display,third);
});

test('Mac alternates send remote system chords, keep saved Spotlight and work from Windows', t=>{
  const {input,keys,down,up,take}=macSetup(t,{runShortcut:action=>input.keyCombo(...remoteCombo(action))});
  assert.equal(binding(keys,'spotlight').chord,'Ctrl+Alt+KeyP');
  for(const [id,key,target,mask] of [
    ['desktopLeft','KeyJ','ArrowLeft',2],['desktopRight','KeyL','ArrowRight',2],
    ['appWindows','ArrowDown','ArrowDown',2],['inputSource','KeyI','Space',2],
    ['captureMenu','KeyS','Digit5',9],['appFullscreen','KeyG','KeyF',10],
  ]) {
    assert.equal(binding(keys,id).enabled,false);
    assert.equal(editBinding(keys,id,{enabled:true}),null);
    assert.deepEqual(shortcut({code:key,ctrlKey:true,altKey:true},keys,displays,'a',false,false),{[id]:true});
    down('ControlLeft',2);down('AltLeft',6);down(key,6);up(key,6);up('AltLeft',2);up('ControlLeft');
    const sent=take();
    assert.deepEqual(sent.find(e=>e[1]===target),['down',target,mask]);
    assert.equal(sent.at(-1)[2],0);
  }
  localStorage.setItem('silkdesk.desktopKeys.v2', JSON.stringify({bindings:{previousApp:binding(keys,'previousApp')}}));
  assert.equal(binding(readKeys(true),'spotlight').chord,'Ctrl+Alt+KeyP');
  assert.equal(binding(readKeys(false),'spotlight').chord,'Ctrl+Alt+KeyP');
  editBinding(keys,'spotlight',{chord:'Ctrl+Alt+Space',enabled:true});
  saveKeys(keys);
  assert.equal(binding(readKeys(true),'spotlight').chord,'Ctrl+Alt+Space');
});

for (const platform of ['Win32','MacIntel']) {
  test(platform + ' continuous switch navigates, cancels before Command up and waits for Alt release', t => {
    const {down,up,take,input} = setup(t,{},platform);
    for (const side of ['Left','Right']) for (const cancel of ['Escape','Period','KeyE','toolbar']) {
      const source = 'Alt'+side;
      const target = 'Meta'+side;
      down(source,4); down('Tab',4); up('Tab',4);
      for (const arrow of ['ArrowLeft','ArrowRight']) { down(arrow,4); up(arrow,4); }
      if (cancel === 'KeyE') down('ControlLeft',6);
      if (cancel === 'toolbar') input.sendEscape({altKey:true});
      else {
        const flags = cancel === 'KeyE' ? 6 : 4;
        down(cancel,flags); down(cancel,flags,{repeat:true}); up(cancel,flags);
      }
      if (cancel === 'KeyE') up('ControlLeft',4);
      const key = cancel === 'Period' ? cancel : 'Escape';
      assert.deepEqual(take(), [
        ['down',target,8],['down','Tab',8],['up','Tab',8],
        ['down','ArrowLeft',8],['up','ArrowLeft',8],['down','ArrowRight',8],['up','ArrowRight',8],
        ['down',key,8],['up',key,8],['up',target,0],
      ]);
      down('Tab',4); up('Tab',4); up(source);
      assert.deepEqual(take(),[['down',source,4],['down','Tab',4],['up','Tab',4],['up',source,0]]);
    }
  });
  test(platform + ' direct actions preserve physical sides for a subsequent ordinary key and Tab', t => {
    const {down,up,take} = setup(t,{},platform);
    for (const side of ['Left','Right']) {
      down('Control'+side,2); down('Alt'+side,6);
      for(let i=0;i<2;i++) {
        down('KeyE',6); up('KeyE',6);
        assert.deepEqual(take(),[['down','Escape',0],['up','Escape',0]]);
      }
      up('Control'+side,4);
      down('Tab',4); up('Tab',4); up('Alt'+side);
      assert.deepEqual(take(),[['down','Meta'+side,8],['down','Tab',8],['up','Tab',8],['up','Meta'+side,0]]);
      down('Alt'+side,4); down('Control'+side,6); down('KeyE',6); up('KeyE',6); up('Alt'+side,2);
      down('KeyB',2); up('KeyB',2); up('Control'+side);
      const mask = platform === 'MacIntel' ? 2 : 8;
      assert.deepEqual(take().slice(2),[
        ['down',(mask===2?'Control':'Meta')+side,mask],['down','KeyB',mask],['up','KeyB',mask],
        ['up',(mask===2?'Control':'Meta')+side,0]]);
    }
  });
  test(platform + ' optional same-window, reload, hide and minimize bypass remapping', t=>{
    const {input,keys,down,up,take} = setup(t,{runShortcut:action=>input.keyCombo(...remoteCombo(action))},platform);
    for (const [id,code,key] of [['nextWindow','Backquote','Backquote'],['reload','KeyR','KeyR'],
      ['hideApp','KeyH','KeyH'],['minimize','KeyN','KeyM']]) {
      assert.equal(binding(keys,id).enabled,false);
      assert.equal(editBinding(keys,id,{enabled:true}),null);
      const ctrl = id !== 'nextWindow';
      if (ctrl) down('ControlLeft',2);
      const mask = ctrl ? 6 : 4;
      down('AltLeft',mask); down(code,mask); up(code,mask); up('AltLeft',ctrl?2:0);
      if (ctrl) up('ControlLeft');
      assert.deepEqual(take(),[['down','MetaLeft',8],['down',key,8],['up',key,8],['up','MetaLeft',0]]);
    }
  });
}

test('developer keeps right Ctrl for terminals and restores the saved custom base after reload', async t=>{
  const {desktopLayout} = await import('../web/keyboard-client.js');
  let swap = true;
  const {input,keys,down,up,take} = setup(t,{getSwapCtrlCmd:()=>swap,setSwapCtrlCmd:v=>{swap=v;}});
  input.layout.select('mac');
  input.layout.select('custom');
  keys.map.AltRight = 'Meta';
  input.layout.select('developer');
  input.saveDesktopKeys();
  assert.equal(input.layout.current(),'developer');
  for (const [code,mask,target] of [['ControlLeft',2,8],['ControlRight',2,2],['MetaRight',8,2],['AltRight',4,4]]) {
    down(code,mask); down('KeyC',mask); up('KeyC',mask); up(code);
    assert.equal(take().find(e=>e[1]==='KeyC')[2],target);
  }
  const restored = readKeys();
  const layout = desktopLayout(input.client,restored,()=>swap,v=>{swap=v;});
  assert.equal(layout.current(),'developer');
  layout.select('win'); layout.select('custom');
  assert.equal(layout.swapped(),false);
  assert.deepEqual(restored.map,{AltRight:'Meta'});
});

test('recorded values beat new defaults, dormant display slots and legacy escape policy persist', t=>{
  setup(t);
  saveKeys({bindings:{
    screen9:{enabled:true,chord:'Ctrl+Alt+KeyF'},
    escape:{enabled:true,chord:'Ctrl+Alt+KeyE',auto:true},
    spotlight:{enabled:true,chord:'Ctrl+Alt+Space'},
  },savedLayout:{map:{ControlRight:'Meta',KeyQ:'Meta',AltLeft:'bad'},swap:false}});
  const keys=readKeys();
  assert.equal(binding(keys,'fullscreen').enabled,false);
  assert.equal(binding(keys,'screen9').enabled,true);
  assert.equal(binding(keys,'escape').auto,true);
  assert.equal(binding(keys,'spotlight').chord,'Ctrl+Alt+Space');
  assert.deepEqual(keys.savedLayout,{map:{ControlRight:'Meta'},swap:false});
  assert.equal(bindingRisk('Win+Tab',true,keys),'systemRisk');
  assert.equal(bindingRisk('Alt+F4',false,keys),'systemRisk');
  assert.equal(bindingRisk('Win+KeyW',true,keys),'browserRisk');
  assert.equal(bindingRisk('Ctrl+KeyT',false,keys),'browserRisk');
  assert.equal(bindingRisk('Alt+Tab',true,keys),'cycleRisk');
});

test('IME drafts require an open panel, an explicit send and a single bounded line', t=>{
  let paused = false;
  const {input,down,up,sent,panel} = setup(t,{inputPaused:()=>paused});
  assert.equal(input.commitText('测试'),false);
  panel.open=true;
  down('KeyF',6,{isComposing:true}); up('KeyF',6);
  for(const text of ['',null,'a\nb','\u0000','a'.repeat(257)]) assert.equal(input.commitText(text),false);
  assert.equal(input.commitText('拼音输入 🐈'),true);
  panel.open=false;
  paused=true;
  down('ControlRight',2); down('KeyP',2); up('KeyP',2); up('ControlRight');
  assert.deepEqual(sent,[{type:'text',text:'拼音输入 🐈'}]);
});

test('developer right Ctrl stays Control after a toolbar Escape, display change or fullscreen event',t=>{
  const {input,down,up,take,actions} = setup(t,{onRemoteClipboardAction:assert.fail});
  input.layout.select('developer');
  for (const trigger of ['toolbar','Digit1','KeyF']) {
    down('ControlRight',2);
    if (trigger==='toolbar') input.sendEscape({ctrlKey:true});
    else {
      down('AltLeft',6);down(trigger,6);
      input.releaseForView();
      up(trigger,6); up('AltLeft',2);
    }
    take();
    down('KeyC',2); up('KeyC',2); up('ControlRight');
    assert.deepEqual(take(),[
      ['down','ControlRight',2],['down','KeyC',2],['up','KeyC',2],['up','ControlRight',0]]);
  }
  assert.deepEqual(actions,[{display:displays[0]},{fullscreen:true}]);
  window.dispatchEvent(new Event('blur'));
  down('KeyQ',2); up('KeyQ',2);
  assert.deepEqual(take(),[['down','KeyQ',2],['up','KeyQ',0]]);
});

test('a new pointer action after a direct action restores Ctrl without contaminating an existing drag', t=>{
  const {input,stage,dispatch,down,up,sent}=setup(t);
  input.layout.select('developer');
  for (const type of ['mousedown','wheel']) {
    down('ControlRight',2);down('AltLeft',6);down('KeyE',6);up('KeyE',6);up('AltLeft',2);
    const point={clientX:12,clientY:24,button:0,buttons:type==='mousedown'?1:0,deltaY:2,deltaX:0};
    dispatch(stage,type,'',2,point);
    if (type==='mousedown') dispatch(window,'mouseup','',2,{...point,buttons:0});
    up('ControlRight');
    const pointerEvents=sent.splice(0).filter(e=>e.type!=='key');
    assert.deepEqual(pointerEvents.map(e=>[e.type,e.modifiers]),type==='mousedown'?
      [['pointer',2],['pointer',2]]:[['wheel',2]]);
  }
});

test('a direct action flushes a missing macOS Command chord keyup in order',t=>{
  const {input,down,up,take,keys}=macSetup(t);
  editBinding(keys,'escape',{chord:'Win+KeyE'});
  for(const toolbar of [true,false]) {
    down('MetaLeft',8); down('KeyS',8);
    if(toolbar) input.sendEscape({metaKey:true});
    else { down('KeyE',8); up('KeyE',8); }
    up('MetaLeft'); up('KeyS');
    assert.deepEqual(take(),[
      ['down','MetaLeft',8],['down','KeyS',8],['up','KeyS',8],['up','MetaLeft',0],
      ['down','Escape',0],['up','Escape',0]]);
  }
});

test('right AltGraph text mode respects real Control held through a direct action',t=>{
  const {keys,down,up,sent}=setup(t);
  keys.altGr='text';
  down('ControlRight',2);down('AltLeft',6);down('KeyE',6);up('KeyE',6);up('AltLeft',2);
  down('AltRight',6,{key:'AltGraph'});down('KeyQ',6,{key:'@'});up('KeyQ',6);up('AltRight',2);up('ControlRight');
  assert.equal(sent.find(e=>e.code==='KeyQ').modifiers,12);
  assert.ok(sent.every(e=>e.type==='key'));
});

test('Ctrl+Shift+V uses plain content, sends only one confirmed Command+V, preserves Shift', async t => {
  let complete;
  const { down, up, take } = setup(t, { onBeforePaste: async (ready, options) => {
    assert.ok(options.plain);
    await ready;
    return new Promise(resolve => { complete = resolve; });
  } });
  down('ControlLeft', 2); down('ShiftLeft', 3); down('KeyV', 3);
  down('KeyV', 3, {repeat: true});
  up('KeyV', 3); up('ShiftLeft', 2); up('ControlLeft');
  await wait(750);
  assert.equal(take().filter(e => e[1] === 'KeyV').length, 0);
  complete(true);
  await wait(10);
  const frames = take();
  assert.deepEqual(frames.filter(e => e[1] === 'KeyV' && e[0] === 'down'), [['down','KeyV',8]]);
  assert.equal(frames.at(-1)[2], 0);
});

test('a failed paste or held repeat never emits a V key', async t => {
  const { down, up, take } = setup(t, { onBeforePaste: async () => false });
  down('ControlLeft', 2); down('KeyV', 2); down('KeyV', 2, {repeat: true});
  up('KeyV', 2); up('ControlLeft');
  await wait(750);
  assert.deepEqual(take().filter(e => e[1] === 'KeyV'), []);
});

test('a delayed native file paste wins over text fallback and consumes V after direct upload', async t => {
  const received=[];
  const {down,up,take,stage}=setup(t,{onBeforePaste:async ready=>{
    received.push(await ready);
    return {handled:true};
  }});
  document.activeElement=stage;
  down('ControlLeft',2); down('KeyV',2); up('KeyV',2); up('ControlLeft',0);
  await wait(135);
  const file=new File(['demo'],'report.txt');
  window.dispatchEvent(Object.assign(new Event('paste',{cancelable:true}),{clipboardData:{files:[file]}}));
  await wait(20);
  assert.equal(received.length,1);
  assert.equal(received[0]?.files[0],file);
  assert.equal(take().some(row=>row[1]==='KeyV'),false);
});

test('a claimed Finder job does not block modifier release or further remote input',async t=>{
  let finish;
  const {input,down,up,take}=setup(t,{onBeforePaste:async(ready,{releaseInput})=>{
    await ready;
    releaseInput();
    return new Promise(r=>{finish=r});
  }});
  input.keyCombo('MetaLeft','KeyV',{payload:{kind:'files',files:[new File([],'a')]}});
  down('KeyA',0); up('KeyA',0);
  await wait(15);
  assert.deepEqual(take().map(row=>row[1]),['KeyA','KeyA']);
  finish(true);
  await wait(10);
  assert.deepEqual(take(),[]);
});

test('pending view admits a second display shortcut but no remote keys', t => {
  let switching = false;
  const {down,up,actions,sent,input} = setup(t, {
    inputPaused: () => switching, switchingView: () => switching,
    getDisplay: () => displays[Number(switching)],
  });
  down('ControlLeft',2); down('AltLeft',6); down('Digit2',6);
  switching = true;
  input.releaseForView();
  up('Digit2',6); down('KeyA',6); up('KeyA',6);
  down('Digit1',6); up('Digit1',6); up('AltLeft',2); up('ControlLeft');
  assert.deepEqual(actions.map(a => a.display.id), ['b','a']);
  assert.deepEqual(sent,[]);
  switching = false;
  down('KeyB'); up('KeyB');
  assert.equal(sent[0].modifiers,0);
});

test('Shift without code retains side through mixed releases, shortcut routing and focus loss', t => {
  const {down,up,take,stage,actions,keys} = setup(t);
  const right = {key:'Shift', location:2};
  down('',1,right); down('KeyA',1); up('KeyA',1); up('Unidentified',0,{key:'Shift'});
  assert.deepEqual(take(), [
    ['down','ShiftRight',1],['down','KeyA',1],['up','KeyA',1],['up','ShiftRight',0],
  ]);
  down('ShiftLeft',1); down('Unidentified',1,right); up('ShiftLeft',1); up('',0,right);
  assert.deepEqual(take(), [
    ['down','ShiftLeft',1],['down','ShiftRight',1],['up','ShiftLeft',1],['up','ShiftRight',0],
  ]);
  // Only the second keyup identifies a side after both physical keys were down.
  for (const [first,last] of [['ShiftLeft','ShiftRight'],['ShiftRight','ShiftLeft']]) {
    down(first,1); down(last,1); up('',1,{key:'Shift'}); up(last);
    down('KeyA'); up('KeyA');
    assert.deepEqual(take(), [
      ['down',first,1],['down',last,1],['up',last,1],['up',first,0],
      ['down','KeyA',0],['up','KeyA',0],
    ]);
  }
  down('',1,{key:'Shift'}); up('ShiftRight');
  assert.deepEqual(take(), [['down','ShiftLeft',1],['up','ShiftLeft',0]]);
  down('',1,right); stage.dispatchEvent(new Event('blur')); up('',0,right);
  assert.deepEqual(take(), [['down','ShiftRight',1],['up','ShiftRight',0]]);
  keys.prefix = 'Ctrl+Shift';
  down('ControlLeft',2); down('',3,right); down('Digit2',3);
  up('Digit2',3); up('',2,right); up('ControlLeft');
  assert.equal(actions[0]?.display.id, 'b');
  assert.deepEqual(take(), []);
});

test('IME fallback keys release the transmitted key and never latch Option', t => {
  const {down,up,take} = setup(t);
  for (const [key,code] of [['HanjaMode','Lang2'],['Eisu','Lang2'],['HangulMode','Lang1'],
       ['Hiragana','KanaMode'],['Convert','Convert'],['NonConvert','NonConvert']]) {
    down('Unidentified',0,{key}); up('',0,{key});
    assert.deepEqual(take(),[['down',code,0],['up',code,0]]);
  }
  down('AltRight',0,{key:'HangulMode',location:2});
  up('AltRight',0,{key:'Alt',location:2});
  down('KeyA'); up('KeyA');
  assert.deepEqual(take(),[['down','Lang1',0],['up','Lang1',0],['down','KeyA',0],['up','KeyA',0]]);
});

test('soft IME commits before Enter exactly once and cancels on blur', async t => {
  const field = new EventTarget();
  const {sent} = setup(t,{softKeyboard:field});
  const fire = (type, inputType) => field.dispatchEvent(Object.assign(new Event(type,{cancelable:true}),{inputType}));
  function compose(value) {
    fire('compositionstart');
    field.value = '\u200b' + value;
    fire('compositionend');
  }
  for (const type of ['insertLineBreak','insertParagraph']) {
    compose('你好');
    assert.equal(fire('beforeinput',type),false);
    assert.deepEqual(sent.splice(0).map(e => e.text || [e.action,e.code]), ['你好',['down','Enter'],['up','Enter']]);
    await wait(5);
    assert.deepEqual(sent,[]);
  }
  compose('取消'); fire('blur'); field.value = '取消'; fire('input','insertFromComposition');
  await wait(5);
  assert.deepEqual(sent,[]);
});
