import { el, segmentedField, selectField } from './panel-stream.js';
import { mappedKey, sources } from './keyboard-mapping.js';
import { composing } from './keyboard-shortcuts.js';
import { keyboardProbe } from './keyboard-router.js';
import { actionName, renderBindings } from './panel-shortcuts.js';
import { canSwapCtrlCmd } from './input.js';
import { t } from './i18n.js';

let installer;
if (typeof window !== 'undefined') {
  window.addEventListener('beforeinstallprompt', event => { installer = event; });
  window.addEventListener('appinstalled', () => { installer = null; });
}

function button(label, run) {
  const b = el('button', label);
  b.type = 'button';
  b.onclick = run;
  return b;
}

export function renderKeyboardPanel({
  content, input, capture, closePanel, getSwapCtrlCmd, setSwapCtrlCmd, isOsFullscreen, showToast, getHost, getDisplay,
}) {
  const keys = input.desktopKeys;
  const swap = canSwapCtrlCmd('macos');
  const getSwap = () => swap && getSwapCtrlCmd();
  const target = code => mappedKey(code, keys.map, getSwap());
  const save = () => {
    if (!input.saveDesktopKeys()) showToast(t('keys.unsaved'), 3500);
  };
  const focus = () => {
    closePanel();
    document.getElementById('stage').focus({preventScroll:true});
  };
  const section = title => {
    const group = el('details');
    group.append(el('summary', title));
    content.append(group);
    return group;
  };
  const secure = window.isSecureContext;
  const standalone = window.matchMedia('(display-mode: standalone)').matches;
  const heading = el('strong');
  const note = el('p', null, 'sub');
  note.dataset.lockInfo = 'true';
  note.setAttribute('role','status');
  const tools = el('div', null, 'remoteShortcuts');
  const toggle = button('', () => {
    const enable = !capture.engaged();
    focus();
    void capture.toggle(enable);
  });
  toggle.id = 'temporaryCapture';
  function refreshCapture() {
    const native = isOsFullscreen();
    const state = native ? 'native' : !secure ? 'http' : capture.status();
    heading.textContent = location.host + ' · ' + (secure ? t('keys.secure') : 'HTTP') +
      (standalone ? ' · App' : '') + (document.fullscreenElement ? ' · ' + t('toolbar.fullscreen') : native ? ' · F11' : '');
    note.textContent = t('keys.' + state);
    const channel = !capture.connected() ? 'keys.disconnected' : capture.inputOpen() ? 'keys.ready' : 'keys.waiting';
    heading.textContent += ' · ' + t(channel);
    toggle.textContent = t(capture.engaged() ? 'keys.release' : state === 'retry' ? 'keys.restoreCapture' : 'keys.acquire');
    toggle.disabled = !capture.ready() || native || !secure || !document.fullscreenEnabled;
  }
  heading.addEventListener('capturechange', refreshCapture);
  refreshCapture();
  tools.append(toggle);
  if (secure && !standalone && installer) {
    const install = button(t('keys.install'), async () => {
      const prompt = installer;
      installer = null;
      install.remove();
      try { await prompt?.prompt(); } catch { showToast(t('keys.appHint'), 4500); }
    });
    tools.append(install);
  }
  content.append(heading,note,tools);
  const options = [['off', t('panel.off')], ['on', t('panel.on')]];
  const automatic = segmentedField(content, t('keys.capture'), options,
    keys.capture === false ? 'off' : 'on', value => {
      keys.capture = value === 'on';
      save();
      if (document.fullscreenElement) {
        focus();
        void capture.toggle(keys.capture);
      }
    });
  automatic.id = 'autoCapture';

  let refreshBindings;
  const custom = el('div', null, 'keyMapping');
  const profile = () => keys.custom || Object.keys(keys.map).length ? 'custom' : getSwap() ? 'win' : 'mac';
  const profiles = [['win', 'Windows'], ['mac', 'Mac'], ['custom', t('keys.custom')]];
  const presets = swap ? segmentedField(content, t('keys.layout'), profiles, profile(), value => {
    keys.custom = value === 'custom';
    if (!keys.custom) {
      keys.map = {};
      setSwapCtrlCmd(value === 'win');
    }
    save();
    refreshMapping();
  }) : null;
  if (presets) {
    const items = presets.querySelectorAll('button');
    items[0].id = 'symmetricKeys';
    items[1].id = 'nativeKeys';
    items[2].id = 'customKeys';
  }
  const preview = el('p', '', 'sub keyPreview');
  content.append(preview, custom);
  function refreshMapping() {
    custom.hidden = swap && profile() !== 'custom';
    custom.replaceChildren();
    const names = {Control:'Ctrl', Meta:'Win', Alt:'Alt'};
    const symbols = {Control:'⌃', Meta:'⌘', Alt:'⌥'};
    const summary = [];
    for (const name of Object.keys(names)) {
      const targets = ['Left','Right'].map(side => symbols[target(name + side).replace(/Left|Right/, '')]);
      summary.push(names[name] + ' → ' + [...new Set(targets)].join('/'));
    }
    preview.textContent = summary.join('   ·   ');
    if (!custom.hidden) for (const code of sources) {
      const name = code.replace(/Left|Right/, '');
      const side = t(code.endsWith('Left') ? 'keys.left' : 'keys.right');
      const inherited = mappedKey(code, {}, getSwap()).replace(/Left|Right/, '');
      const choices = [['',t('keys.default') + ' · ' + symbols[inherited]],['Meta','⌘ Command'],['Control','⌃ Control'],['Alt','⌥ Option']];
      const row = selectField(custom, side + ' ' + names[name], choices, keys.map[code] || '', value => {
        if (value) keys.map[code] = value;
        else delete keys.map[code];
        save();
        refreshMapping();
      });
      row.querySelector('select').dataset.physicalKey = code;
    }
    refreshBindings?.();
  }
  refreshMapping();
  if (swap) {
    const mode = keys.altTab === false ? 'off' : keys.altTab === 'native' ? 'native' : 'safe';
    selectField(content, 'Alt + Tab', [['safe',t('keys.safe')],['native',t('keys.holdCmd')],['off',t('panel.off')]],
      mode, value => { keys.altTab = value === 'off' ? false : value; save(); });
    selectField(content, 'AltGr', [['auto',t('panel.auto')],['both',t('keys.both')],['protect',t('keys.protect')],['text',t('keys.altText')]],
      keys.altGr || 'auto', value => { keys.altGr = value; save(); });
  }

  const shortcuts = section(t('keys.bindings'));
  refreshBindings = renderBindings({ group:shortcuts, keys, save, button, getSwap, getHost });
  const direct = section(t('keys.remote'));
  const remote = el('div', null, 'remoteShortcuts');
  const once = button(t('keys.once'), () => {
    focus();
    input.armControl();
    showToast(t('keys.armed'), 3500);
  });
  once.id = 'onceControl';
  remote.append(once);
  for (const [name, mod, code] of [
    ['Esc', null, 'Escape'], ['F11', null, 'F11'], ['Delete', null, 'Delete'],
    ['⌘ Tab', 'MetaLeft', 'Tab'], ['⌘ Space', 'MetaLeft', 'Space'], ['⌘ L', 'MetaLeft', 'KeyL'],
    ['⌘ T', 'MetaLeft', 'KeyT'], ['⌘ W', 'MetaLeft', 'KeyW'], ['⌃ ↑', 'ControlLeft', 'ArrowUp'],
    ['⌃ C', 'ControlLeft', 'KeyC'], ['⌃ D', 'ControlLeft', 'KeyD'], ['⌃ Z', 'ControlLeft', 'KeyZ'],
    ['⌃ ←', 'ControlLeft', 'ArrowLeft'], ['⌃ →', 'ControlLeft', 'ArrowRight'],
    ['⌃ Space','ControlLeft','Space'], ['⌘ ⌥ Esc',['MetaLeft','AltLeft'],'Escape'],
  ]) {
    const b = button(name, () => {
      focus();
      input.releaseAll();
      if (mod) input.keyCombo(mod, code);
      else input.keyTap(code);
    });
    b.dataset.sendRemote = code;
    remote.append(b);
  }
  direct.append(remote);
  const diag = section(t('keys.diagnostics'));
  const report = el('p', t('keys.localOnly'), 'sub');
  report.setAttribute('role', 'status');
  const probe = button(t('keys.probe'), () => probe.focus());
  probe.id = 'keyProbe';
  const probeRouter = keyboardProbe(keys, getSwap, getHost, () => capture.status() === 'locked', getDisplay);
  probe.onkeydown = e => {
    e.stopPropagation();
    if (composing(e)) return;
    if (e.code === 'Tab' && !e.ctrlKey && !e.altKey && !e.metaKey) return;
    e.preventDefault();
    const { action, wire } = probeRouter.process(e, true);
    probe.textContent = wire ? e.code + ' → ' + wire.replace('Meta','Command').replace('Alt','Option') : t('keys.probe');
    report.textContent = (action ? actionName(action) : t('keys.noMatch')) + ' · ' + t('keys.localOnly');
  };
  probe.onkeyup = e => probeRouter.process(e, false);
  probe.onblur = () => { probeRouter.reset(); probe.textContent = t('keys.probe'); report.textContent = t('keys.localOnly'); };
  const test = button(t('keys.testSend'), () => {
    report.textContent = input.testEscape() ? t('keys.sent') : t('keys.notSent');
  });
  diag.append(el('p', t('keys.limit'), 'sub'), probe, report, test);
  if (secure && !standalone && !installer) diag.append(el('p', t('keys.appHint'), 'sub'));
}
