import { caps, rates, sizes } from './stream-policy.js';
import { flow, number } from './performance-stats.js';
import { api } from './api.js';
import { copyTextToClipboard } from './clipboard-data.js';
import { getLanguage, t } from './i18n.js';
import { prefixes, sources } from './desktop-keys.js';
import { canSwapCtrlCmd } from './input.js';

export function formatNetworkPath(path) {
  if (!path) return '';
  if (path === 'direct') return 'Direct';
  if (path.startsWith('relay:')) {
    const region = path.slice(6).trim();
    return region ? 'DERP (' + region + ')' : 'DERP';
  }
  return '';
}

export function el(tag, text, css) {
  const n = document.createElement(tag);
  if (text) n.textContent = text;
  if (css) n.className = css;
  return n;
}

export function segmentedField(parent, label, choices, selected, onChange) {
  const row = el('div', null, 'field');
  const group = el('div', null, 'segmented');
  group.setAttribute('role', 'group');
  group.setAttribute('aria-label', label);
  const buttons = [];
  for (const [value, title] of choices) {
    const button = el('button', title);
    button.type = 'button';
    button.setAttribute('aria-pressed', String(value === selected));
    button.onclick = () => {
      for (const item of buttons) item.setAttribute('aria-pressed', String(item === button));
      onChange(value);
    };
    buttons.push(button);
    group.append(button);
  }
  row.append(el('span', label), group);
  parent.append(row);
  return row;
}

function selectField(parent, label, choices, selected, onChange) {
  const row = el('label', null, 'field');
  const select = el('select');
  for (const [value, title] of choices) select.add(new Option(title, value));
  select.value = selected;
  select.onchange = () => onChange(select.value);
  row.append(el('span', label), select);
  parent.append(row);
  return row;
}

export function renderDesktopKeys(details, input, closePanel, preview) {
  const keys = input.desktopKeys;
  const zh = getLanguage().startsWith('zh');
  const group = el('details');
  group.append(el('summary', zh ? '切屏快捷键与按键映射' : 'Display shortcuts & key mapping'));
  const info = el('p', t('keys.' + (document.getElementById('remoteEsc').dataset.lock || 'off')), 'sub');
  info.dataset.lockInfo = 'true';
  group.open = Boolean(preview);
  if (!preview) group.append(info);
  const actions = el('div', null, 'remoteShortcuts');
  for (const [label, mod, code] of [
    ['Esc', null, 'Escape'], ['F11', null, 'F11'], ['⌘ Tab', 'MetaLeft', 'Tab'],
    ['⌘ Space', 'MetaLeft', 'Space'], ['⌘ L', 'MetaLeft', 'KeyL'], ['⌘ T', 'MetaLeft', 'KeyT'],
    ['⌘ W', 'MetaLeft', 'KeyW'], ['⌃ ↑', 'ControlLeft', 'ArrowUp'],
    ['⌃ C', 'ControlLeft', 'KeyC'], ['⌃ D', 'ControlLeft', 'KeyD'], ['⌃ Z', 'ControlLeft', 'KeyZ'],
    ['⌃ ←', 'ControlLeft', 'ArrowLeft'], ['⌃ →', 'ControlLeft', 'ArrowRight'],
  ]) {
    const button = el('button', label);
    button.type = 'button';
    button.dataset.sendRemote = code;
    button.onclick = () => {
      closePanel();
      input.releaseAll();
      if (mod) input.keyCombo(mod, code);
      else input.keyTap(code);
      document.getElementById('stage').focus({ preventScroll: true });
    };
    actions.append(button);
  }
  group.append(el('p', t('keys.remote'), 'sub'), actions);
  const choices = prefixes.map(p => [p, p === 'off' ? t('panel.off') : p]);
  const prefix = selectField(group, zh ? '快捷键组合' : 'Shortcut keys', choices, keys.prefix, value => {
    keys.prefix = value;
    input.saveDesktopKeys();
  });
  const hint = zh ? '组合键 + 1–9 选屏，← / → 循环切屏，F 切换全屏，E 发送 Esc，A 切回上一应用，M 键盘面板，K 切换捕获，Z 释放并退出全屏。先识别快捷键，再映射按键。'
    : 'Add 1–9 for a display, ← / → to cycle, F for full screen, E for Esc, A for the previous app, M for keyboard, K for capture, Z to release and exit. Shortcuts use physical keys before remapping.';
  group.append(el('p', hint, 'sub'));
  const options = [['', zh ? '跟随默认设置' : 'Use default'], ['Meta', '⌘ Command'], ['Alt', '⌥ Option'], ['Control', '⌃ Control']];
  for (const code of sources) {
    const side = code.endsWith('Left') ? (zh ? '左' : 'Left ') : (zh ? '右' : 'Right ');
    const key = code.startsWith('Control') ? 'Ctrl' : code.startsWith('Meta') ? 'Win / ⌘' : 'Alt';
    const row = selectField(group, side + key, options, keys.map[code] || '', value => {
      if (value) keys.map[code] = value;
      else delete keys.map[code];
      preview?.();
      input.saveDesktopKeys();
    });
    row.querySelector('select').dataset.physicalKey = code;
  }
  const reset = el('button', zh ? '重置快捷键与映射' : 'Reset shortcuts & mappings');
  reset.type = 'button';
  reset.onclick = () => {
    keys.prefix = prefixes[0];
    keys.map = {};
    input.saveDesktopKeys();
    prefix.querySelector('select').value = keys.prefix;
    for (const select of group.querySelectorAll('[data-physical-key]')) select.value = '';
    preview?.();
  };
  group.append(reset);
  details.append(group);
}

export function renderStreamPanel({
  panel,
  content,
  touchViewer,
  input,
  getHost,
  getDisplay,
  getPrefs,
  getSwapCtrlCmd,
  setSwapCtrlCmd,
  getCurrent,
  save,
  codecName,
  preference,
  setStreamProfile,
  streamMode,
  refreshHud,
  subscribeRtcStats,
  getLatestRtcStats,
  closePanel,
  showToast,
}) {
  const prefs = getPrefs();
  const supportsLan = getHost()?.platform === 'macos';
  const modes = [['auto', t('panel.auto')], ['saver', t('panel.dataSaver')]];
  if (supportsLan) modes.push(['lan', t('panel.lan')]);
  const selectedMode = () => prefs.lan ? 'lan' : prefs.dataSaver ? 'saver' : 'auto';
  const modeRow = segmentedField(content, t('panel.streamMode'), modes, selectedMode(), value => {
    if (selectedMode() !== value) setStreamProfile({ dataSaver: value === 'saver', lan: value === 'lan' });
  });
  const hint = el('p', t('panel.streamModeDesc'), 'sub');
  const group = el('div', null, 'lanSettings');
  content.append(hint, group);
  const auto = t('panel.automatic');
  const control = (key, choices) => {
    const row = selectField(group, t('panel.' + key), choices, String(prefs[key]), v => {
      setStreamProfile({ [key]: key === 'lanSize' ? v : Number(v) });
    });
    row.querySelector('select').dataset.profile = key;
  };
  if (supportsLan) {
    control('lanFps', [0, ...rates].map(n => [String(n), n ? n + ' FPS' : auto]));
    const labels = [auto, '1080p', '1440p', '4K', t('panel.native')];
    control('lanSize', sizes.map((v, i) => [v, labels[i]]));
    control('lanCap', caps.map(v => [String(v), v ? v + ' Mbps' : auto]));
  }
  const syncDataSaverUi = () => {
    modeRow.querySelectorAll('button').forEach((b, i) => {
      b.dataset.mode = modes[i][0];
      b.setAttribute('aria-pressed', String(modes[i][0] === selectedMode()));
    });
    group.hidden = !prefs.lan;
    hint.textContent = prefs.lan ? t('panel.lanHint', { fps: streamMode(prefs).fps }) : t('panel.streamModeDesc');
  };
  syncDataSaverUi();
  const hud = segmentedField(content, t('panel.statsHud'),
    [['off', t('panel.off')], ['simple', t('perf.simple')], ['detail', t('perf.detail')]],
    prefs.hud === 'detail' ? 'detail' : prefs.hud ? 'simple' : 'off',
    v => {
      prefs.hud = v === 'detail' ? 'detail' : v === 'simple';
      save();
      refreshHud();
    });
  hud.dataset.hud = 'true';
  if (getHost()?.platform === 'windows') {
    const cadBtn = el('button', t('panel.sendCad'), 'panelActionBtn');
    cadBtn.type = 'button';
    cadBtn.onclick = () => {
      input?.sendSas?.();
      closePanel();
    };
    content.append(cadBtn);
  }
  const details = el('details');
  const summary = el('summary', t('panel.advanced'));
  details.append(summary);
  const browserCodecs = window.RTCRtpReceiver?.getCapabilities?.('video')?.codecs;
  const supported = (getHost().codecs || []).filter(
    (c) => !browserCodecs || browserCodecs.some((b) => codecName(b.mimeType) === codecName(c)),
  );
  const codecRow = selectField(
    details,
    t('panel.codec'),
    [['auto', t('panel.automatic')], ...supported.map((c) => [c, c])],
    prefs.codec,
    (v) => preference('codec', v),
  );
  const codecSelect = codecRow.querySelector('select');
  if (getDisplay()?.hdr === true) {
    segmentedField(details, t('panel.hdr'), [['off', t('panel.off')], ['on', t('panel.on')]],
      prefs.hdr ? 'on' : 'off', (v) => preference('hdr', v === 'on'));
  }
  if (canSwapCtrlCmd(getHost()?.platform, touchViewer)) {
    segmentedField(details, t('panel.swapCtrlCmd'), [['off', t('panel.off')], ['on', t('panel.on')]],
      getSwapCtrlCmd?.() ? 'on' : 'off', (v) => setSwapCtrlCmd?.(v === 'on'));
  }
  if (!touchViewer && getHost()?.platform === 'macos' && input.desktopKeys) renderDesktopKeys(details, input, closePanel);
  const readings = el('dl', null, 'readings');
  function reading(label) {
    const value = el('dd', '—');
    readings.append(el('dt', label), value);
    return value;
  }
  const pipeline = reading(t('perf.flow'));
  const sender = reading(t('perf.encoder'));
  const receiver = reading(t('perf.decoder'));
  const delay = reading(t('perf.delay'));
  const bandwidth = reading(t('perf.rate'));
  const trends = reading(t('perf.history'));
  const network = reading(t('perf.network'));
  const relayFixRow = el('dd', null, 'relay-fix-row');
  relayFixRow.hidden = true;
  const relayFixBtn = el('button', t('panel.relayFixAction'), 'relay-fix-btn');
  relayFixBtn.type = 'button';
  let relayCopyTimer = null;
  let stopStats = null;
  let lastNetworkPath = '';
  let lastRttText = '';
  let lastMbpsText = '';

  relayFixBtn.onclick = async () => {
    const path = formatNetworkPath(lastNetworkPath) || 'DERP';
    const detail = lastRttText ? ' (' + lastRttText + ')' : '';
    const host = getHost().name || 'this host';
    const prompt = t('panel.relayFixPrompt', { path, detail, host });
    await copyTextToClipboard(prompt);
    relayFixBtn.textContent = t('panel.relayFixCopied');
    clearTimeout(relayCopyTimer);
    relayCopyTimer = setTimeout(() => {
      relayCopyTimer = null;
      relayFixBtn.textContent = t('panel.relayFixAction');
    }, 1800);
  };
  relayFixRow.append(relayFixBtn);
  readings.append(relayFixRow);
  details.append(readings);
  content.append(details);

  const wakeablePeers = getHost()?.wakeablePeers;
  if (Array.isArray(wakeablePeers) && wakeablePeers.length > 0) {
    const wolSection = el('div', null, 'wolSection');
    wolSection.append(el('div', t('wol.section'), 'wolTitle'));
    const wolList = el('div', null, 'wolList');
    const formatLastSeen = (raw) => {
      if (!raw || typeof raw !== 'string') return '';
      const ts = Date.parse(raw);
      if (!Number.isFinite(ts) || new Date(ts).getUTCFullYear() < 2000) return '';
      const elapsed = Math.max(0, Math.floor((Date.now() - ts) / 1000));
      if (elapsed < 60) return t('time.justNow');
      if (elapsed < 3600) return t('time.minAgo', { n: Math.floor(elapsed / 60) });
      if (elapsed < 86400) return t('time.hourAgo', { n: Math.floor(elapsed / 3600) });
      return t('time.dayAgo', { n: Math.floor(elapsed / 86400) });
    };
    for (const peer of wakeablePeers) {
      if (!peer?.mac) continue;
      const row = el('div', null, 'wolRow');
      const info = el('div', null, 'wolInfo');
      const rel = formatLastSeen(peer.lastSeen);
      const meta = rel ? `${t('wol.offline')} · ${rel}` : t('wol.offline');
      info.append(el('span', peer.name || peer.mac, 'wolName'), el('span', meta, 'wolMeta'));
      const btn = el('button', t('wol.wake'), 'wolBtn');
      btn.type = 'button';
      btn.onclick = async () => {
        btn.disabled = true;
        try {
          const payload = { mac: peer.mac };
          if (peer.broadcast) payload.broadcast = peer.broadcast;
          const res = await api('/api/wake', 'POST', payload);
          const via = res?.via || getHost()?.name || '';
          if (showToast) showToast(t('wol.sentVia', { host: via }), 4000);
        } catch (error) {
          if (showToast) showToast(error?.message || t('wol.failed'), 5000);
        } finally {
          btn.disabled = false;
        }
      };
      row.append(info, btn);
      wolList.append(row);
    }
    if (wolList.childElementCount > 0) {
      wolSection.append(wolList);
      content.append(wolSection);
    }
  }

  const join = (...values) => values.filter(Boolean).join(' · ');
  const renderNetwork = () => {
    network.textContent = join(formatNetworkPath(lastNetworkPath), lastRttText, lastMbpsText) || 'Waiting for network…';
    relayFixRow.hidden = !lastNetworkPath.startsWith('relay:');
  };
  const isVisible = (session) =>
    document.visibilityState === 'visible' &&
    session === getCurrent() &&
    panel.open &&
    details.open &&
    details.isConnected;

  function updateCodec(report, inbound) {
    const codec = report.get(inbound?.codecId)?.mimeType?.split('/')[1];
    if (codec && getPrefs()?.codec === 'auto')
      codecSelect.options[0].text = t('panel.automaticCodec', { codec });
    return codec;
  }
  function onStatsTick(session, report, error, sample) {
    if (!isVisible(session)) return;
    if (error || !sample) {
      for (const node of [pipeline, sender, receiver, delay, bandwidth, trends, network]) node.textContent = '—';
      return;
    }
    const { stats: s, sender: host, videoIn: video, pair } = sample;
    const codec = updateCodec(report, video);
    const resolution = record => record?.frameWidth && record.frameHeight && record.frameWidth + ' × ' + record.frameHeight;
    pipeline.textContent = join(getDisplay()?.name, s.idle && t('perf.idle'), flow(s), (s.fps || prefs.fps) + ' fps ' + t('perf.target'));
    sender.textContent = join(host?.encoderImplementation, resolution(host), host?.powerEfficientEncoder && 'HW') || '—';
    receiver.textContent = join(codec, video.decoderImplementation, resolution(video), video.powerEfficientDecoder && 'HW') || '—';
    delay.textContent = [s.encMs, s.bufferMs, s.decMs].map(v => number(v, 1)).join(' / ') + ' ms';
    bandwidth.textContent = [s.mbps, s.target, s.limit].map(v => number(v, 1)).join(' / ') + ' Mbps';
    trends.textContent = [s.ten, s.minute].map(v => number(v?.decode, 1) + ' fps · ' + number(v?.dropped) + ' ' + t('perf.drops')).join('   /   ');
    lastNetworkPath = host?.networkPath || '';
    lastRttText = Number.isFinite(pair?.currentRoundTripTime)
      ? Math.round(pair.currentRoundTripTime * 1000) + ' ms RTT' : '';
    lastMbpsText = Number.isFinite(s.loss) ? number(s.loss, 2) + '% ' + t('perf.loss') : '';
    renderNetwork();
  }
  details.ontoggle = () => {
    stopStats?.();
    stopStats = details.open && details.isConnected ? subscribeRtcStats?.(onStatsTick) : null;
  };
  const cached = getLatestRtcStats?.(getCurrent());
  if (cached) updateCodec(cached, [...cached.values()].find(r => r.type === 'inbound-rtp' && r.kind === 'video'));

  return {
    syncDataSaverUi,
    dispose() {
      stopStats?.();
      stopStats = null;
      clearTimeout(relayCopyTimer);
      relayCopyTimer = null;
    },
  };
}
