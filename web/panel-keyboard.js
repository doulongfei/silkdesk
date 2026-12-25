import { el, pageGroup, segmentedField, selectField } from './panel-fields.js';
import { mappedKey, sources } from './keyboard-mapping.js';
import { composing, remoteCombos } from './keyboard-shortcuts.js';
import { keyboardProbe } from './keyboard-router.js';
import { actionName, renderBindings } from './panel-shortcuts.js';
import { keyName } from './keyboard-client.js';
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
  content, input, capture, closePanel, isOsFullscreen, showToast, getHost, getDisplay,
}) {
  const keys = input.desktopKeys;
  const { client, layout } = input;
  const { mac } = client;
  const getSwap = layout.swapped;
  const target = code => mappedKey(code, keys.map, getSwap());
  const save = () => {
    if (!input.saveDesktopKeys()) showToast(t('keys.unsaved'), 3500);
  };
  const focus = () => {
    closePanel();
    document.getElementById('stage').focus({preventScroll:true});
  };
  const pages = pageGroup(content, t('keys.title'), [
    ['mapping', t('ui.mapping')], ['shortcuts', t('ui.shortcuts')],
    ['direct', t('ui.direct')], ['diagnostics', t('ui.diag')],
  ], 'silkdesk.keys.page');
  content = pages.mapping;
  const section = (parent, title, expanded = true) => {
    const group = el('details');
    group.append(el('summary', title));
    group.open = expanded;
    parent.append(group);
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
      (standalone ? ' · App' : '') + (document.fullscreenElement ? ' · ' + t('toolbar.fullscreen') : native ? ' · ' + (mac ? '⌃ ⌘ F' : 'F11') : '');
    note.textContent = t(native ? client.nativeMessage : 'keys.' + state);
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
  const profiles = [['win', 'Windows'], ['mac', 'Mac'], ['developer', t('keys.developer')], ['custom', t('keys.custom')]];
  const presets = segmentedField(content, t('keys.layout'), profiles, layout.current(), value => {
    layout.select(value);
    save();
    refreshMapping();
  });
  const items = presets.querySelectorAll('button');
  items[0].id = 'symmetricKeys';
  items[1].id = 'nativeKeys';
  items[2].id = 'developerKeys';
  items[3].id = 'customKeys';
  presets.id = 'keyProfiles';
  const preview = el('p', '', 'sub keyPreview');
  const cycleHint = el('p', '', 'sub');
  content.append(preview, custom);
  function refreshMapping() {
    custom.hidden = layout.current() !== 'custom';
    custom.replaceChildren();
    const names = client.names;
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
    const blocked = ['Left','Right'].filter(side => {
      const source = 'Alt' + side;
      return target(source) !== source || (!mac && side === 'Right' && keys.altGr === 'protect');
    });
    cycleHint.textContent = (mac ? t('keys.optionHint') : t('keys.altHint')) + ' ' + t('keys.cycleHint');
    if (blocked.length) cycleHint.textContent += ' ' + t('keys.cycleBlocked') + ' ' +
      blocked.map(side => t('keys.' + side.toLowerCase()) + ' ' + names.Alt).join(', ');
    refreshBindings?.();
  }
  refreshMapping();
  if (mac) {
    const toggle = segmentedField(content, '⌥ Tab → ⌘ Tab', options, keys.optionTab === false ? 'off' : 'on', value => {
      keys.optionTab = value === 'on';
      save();
      refreshMapping();
    });
    toggle.id = 'optionTab';

  } else {
    const mode = keys.altTab === false ? 'off' : keys.altTab === 'native' ? 'native' : 'safe';
    const tabField = selectField(content, 'Alt + Tab', [['safe',t('keys.safe')],['native',t('keys.holdCmd')],['off',t('panel.off')]],
      mode, value => { keys.altTab = value === 'off' ? false : value; save(); refreshMapping(); });
    tabField.querySelector('select').id = 'altTabMode';
    selectField(content, 'AltGr', [['auto',t('panel.auto')],['both',t('keys.both')],['protect',t('keys.protect')],['text',t('keys.altText')]],
      keys.altGr || 'auto', value => { keys.altGr = value; save(); refreshMapping(); });
  }

  content.append(cycleHint);
  function enableCycle() {
    if (mac) document.getElementById('optionTab').querySelectorAll('button')[1].click();
    else {
      keys.altTab = 'safe';
      document.getElementById('altTabMode').value = 'safe';
    }
  }

  const shortcuts = section(pages.shortcuts, t('keys.bindings'));
  shortcuts.id = 'viewerBindings';
  refreshBindings = renderBindings({ group:shortcuts, keys, save, button, getSwap, getHost, mac, enableCycle });
  const direct = section(pages.direct, t('keys.remote'));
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
    ['⌘ Tab', ...remoteCombos.previousApp], ['⌘ Space', ...remoteCombos.spotlight], ['⌘ L', 'MetaLeft', 'KeyL'],
    ['⌘ `', ...remoteCombos.nextWindow], ['⌘ R', ...remoteCombos.reload],
    ['⌘ H', ...remoteCombos.hideApp], ['⌘ M', ...remoteCombos.minimize],
    ['⌘ F', 'MetaLeft', 'KeyF'], ['⌘ N', 'MetaLeft', 'KeyN'], ['⇧ ⌘ T',['ShiftLeft','MetaLeft'],'KeyT'],
    ['⌘ +','MetaLeft','Equal'], ['⌘ −','MetaLeft','Minus'], ['⌘ 0','MetaLeft','Digit0'],
    ['⌘ T', 'MetaLeft', 'KeyT'], ['⌘ W', 'MetaLeft', 'KeyW'], ['⌃ ↑', ...remoteCombos.missionControl],
    ['⌃ C', 'ControlLeft', 'KeyC'], ['⌃ D', 'ControlLeft', 'KeyD'], ['⌃ Z', 'ControlLeft', 'KeyZ'],
    ['⌃ ←', 'ControlLeft', 'ArrowLeft'], ['⌃ →', 'ControlLeft', 'ArrowRight'],
    ['⌃ Space','ControlLeft','Space'], ['⌃ ↓', ...remoteCombos.appWindows],
    ['⇧ ⌘ 3',['ShiftLeft','MetaLeft'],'Digit3'], ['⇧ ⌘ 4',['ShiftLeft','MetaLeft'],'Digit4'],
    ['⌃ ⌘ Space',['ControlLeft','MetaLeft'],'Space'],
    ['⌘ Q', 'MetaLeft','KeyQ'], ['⌃ ⌘ Q',['ControlLeft','MetaLeft'],'KeyQ'],
    ['⌃ ⌘ F', ...remoteCombos.appFullscreen], ['⇧ ⌘ 5', ...remoteCombos.captureMenu], ['⌘ ⌥ Esc',['MetaLeft','AltLeft'],'Escape'],
  ]) {
    const b = button(name, () => {
      if (code === 'KeyQ' && !window.confirm(t(Array.isArray(mod) ? 'keys.lockConfirm' : 'keys.quitConfirm'))) return;
      focus();
      input.releaseAll();
      if (mod) input.keyCombo(mod, code);
      else input.keyTap(code);
    });
    b.dataset.sendRemote = code;
    remote.append(b);
  }
  direct.append(remote);
  // Local IME composition stays in this field. Only an explicit click
  // transmits the committed line. The remote Mac handles ordinary typing.
  const composer = section(pages.direct, t('keys.localIme'), false);
  const line = el('input');
  line.id = 'localIme';
  line.type = 'text';
  line.maxLength = 256;
  line.autocomplete = 'off';
  line.spellcheck = false;
  line.setAttribute('aria-label', t('keys.localIme'));
  let composingText = false;
  const submit = button(t('keys.sendText'), () => {
    if (composingText || !line.value || !capture.ready() || !input.commitText(line.value))
      return showToast(t('keys.notSent'), 3000);
    clearText();
    focus();
  });
  function updateText() {
    submit.disabled = composingText || !line.value || !capture.ready();
  }
  function clearText() {
    line.value = '';
    composingText = false;
    updateText();
  }
  line.oninput = updateText;
  line.addEventListener('compositionstart', () => { composingText = true; updateText(); });
  line.addEventListener('compositionend', () => { composingText = false; updateText(); });
  line.addEventListener('cleartext', clearText);
  composer.ontoggle = () => { if (!composer.open) clearText(); };
  heading.addEventListener('capturechange', () => capture.ready() ? updateText() : clearText());
  updateText();
  composer.append(el('p', t('keys.localImeHint'), 'sub'), line, submit);

  const diag = section(pages.diagnostics, t('keys.diagnostics'));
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
    const targetLabel = wire?.split(' + ').map(code => mac ? keyName(code,true) :
      code.replace('Meta','Command').replace('Alt','Option')).join(' + ');
    probe.textContent = wire ? keyName(e.code,mac) + ' → ' + targetLabel : t('keys.probe');
    report.textContent = (action ? actionName(action) : t('keys.noMatch')) + ' · ' + t('keys.localOnly');
  };
  probe.onkeyup = e => probeRouter.process(e, false);
  probe.onblur = () => { probeRouter.reset(); probe.textContent = t('keys.probe'); report.textContent = t('keys.localOnly'); };
  const test = button(t('keys.testSend'), () => {
    report.textContent = input.testEscape() ? t('keys.sent') : t('keys.notSent');
  });
  diag.append(el('p', t(mac ? 'keys.macLimit' : 'keys.limit'), 'sub'), probe, report, test);
  const last = el('p', '', 'sub');
  const refreshStatus = () => {
    const status = document.getElementById('remoteApp').dataset.status;
    last.textContent = status ? '⌘ Tab · ' + t('keys.' + status) : '';
  };
  last.id = 'switchReceipt';
  last.addEventListener('receipt', refreshStatus);
  diag.ontoggle = refreshStatus;
  refreshStatus();
  diag.append(last);
  if (secure && !standalone && !installer) diag.append(el('p', t('keys.appHint'), 'sub'));
}
