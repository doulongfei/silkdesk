import { el, segmentedField, renderDesktopKeys } from './panel-stream.js';
import { mappedKey, sources } from './desktop-keys.js';
import { canSwapCtrlCmd } from './input.js';
import { t } from './i18n.js';

let installer;
if (typeof window !== 'undefined') {
  window.addEventListener('beforeinstallprompt', event => { installer = event; });
  window.addEventListener('appinstalled', () => { installer = null; });
}

export function renderKeyboardPanel({
  content, input, capture, closePanel, getSwapCtrlCmd, setSwapCtrlCmd, isOsFullscreen,
}) {
  const keys = input.desktopKeys;
  const swap = canSwapCtrlCmd('macos');
  const options = [['off', t('panel.off')], ['on', t('panel.on')]];
  const button = (label, run) => {
    const b = el('button', label);
    b.type = 'button';
    b.onclick = run;
    return b;
  };
  const secure = window.isSecureContext;
  const native = isOsFullscreen();
  const state = native ? 'native' : !secure ? 'http' : capture.status();
  const note = el('p', t('keys.' + state), 'sub');
  note.dataset.lockInfo = 'true';
  const standalone = window.matchMedia('(display-mode: standalone)').matches;
  const heading = el('strong', location.host + ' · ' + (secure ? t('keys.secure') : 'HTTP') +
    (standalone ? ' · App' : '') + (document.fullscreenElement ? ' · Fullscreen' : native ? ' · F11' : ''));
  content.append(heading, note);
  const actions = el('div', null, 'remoteShortcuts');
  const active = ['pending', 'locked', 'requested'].includes(state);
  const toggle = button(t(active ? 'keys.release' : 'keys.acquire'), () => {
    closePanel();
    document.getElementById('stage').focus({ preventScroll: true });
    if (!active && keys.capture === false) {
      keys.capture = true;
      input.saveDesktopKeys();
    }
    void capture.toggle(!active);
  });
  toggle.disabled = native || !secure || !document.fullscreenEnabled;
  actions.append(toggle);
  if (secure && !standalone && installer) {
    const install = button(t('keys.install'), async () => {
      const prompt = installer;
      installer = null;
      install.remove();
      try { await prompt?.prompt(); } catch { note.textContent = t('keys.appHint'); }
    });
    actions.append(install);
  }
  content.append(actions);
  if (secure && !standalone && !installer) content.append(el('p', t('keys.appHint'), 'sub'));
  function setting(name) {
    segmentedField(content, t('keys.' + name), options, keys[name] === false ? 'off' : 'on', value => {
      keys[name] = value === 'on';
      input.saveDesktopKeys();
      if (name === 'capture' && document.fullscreenElement) {
        closePanel();
        void capture.toggle(keys.capture);
      }
    });
  }
  setting('capture');
  if (swap) setting('altTab');
  const target = code => mappedKey(code, keys.map, swap && getSwapCtrlCmd());
  const preview = () => {
    for (const row of content.querySelectorAll('[data-physical-key]')) {
      const name = target(row.dataset.physicalKey).replace(/Left|Right$/, '');
      row.options[0].text = row.value ? t('keys.default') :
        t('keys.default') + ' · ' + ({ Meta: '⌘', Alt: '⌥', Control: '⌃' })[name];
    }
  };
  if (swap) {
    const row = segmentedField(content, t('panel.swapCtrlCmd'), options, getSwapCtrlCmd() ? 'on' : 'off',
      value => { setSwapCtrlCmd(value === 'on'); preview(); });
    const preset = button(t('keys.symmetric'), () => {
      keys.map = {};
      input.saveDesktopKeys();
      for (const select of content.querySelectorAll('[data-physical-key]')) select.value = '';
      row.querySelectorAll('button')[1].click();
    });
    preset.id = 'symmetricKeys';
    content.append(preset);
  }
  const test = button(t('keys.probe'), () => test.focus());
  test.id = 'keyProbe';
  test.onkeydown = event => {
    if (!sources.includes(event.code) && !['Escape', 'Tab', 'ShiftLeft', 'ShiftRight'].includes(event.code)) return;
    event.stopPropagation();
    if (event.code !== 'Tab' || event.ctrlKey || event.altKey || event.metaKey) event.preventDefault();
    test.textContent = event.code + ' → ' + target(event.code).replace('Meta', 'Command').replace('Alt', 'Option');
  };
  test.onblur = () => { test.textContent = t('keys.probe'); };
  content.append(el('p', t('keys.limit'), 'sub'), test);
  renderDesktopKeys(content, input, closePanel, preview);
  preview();
}
