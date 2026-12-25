import { el, segmentedField, selectField } from './panel-fields.js';
import { t } from './i18n.js';
import { rates, caps, sizes } from './stream-policy.js';

export function renderStreamPanel({content, getHost, getPrefs, getCurrent, getDisplay, getLatestRtcStats,
    codecName, preference, setStreamProfile, streamMode}) {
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
  const browserCodecs = window.RTCRtpReceiver?.getCapabilities?.('video')?.codecs;
  const supported = (getHost().codecs || []).filter(
    (c) => !browserCodecs || browserCodecs.some((b) => codecName(b.mimeType) === codecName(c)),
  );
  const codecRow = selectField(
    content,
    t('panel.codec'),
    [['auto', t('panel.automatic')], ...supported.map((c) => [c, c])],
    prefs.codec,
    (v) => preference('codec', v),
  );
  const codecSelect = codecRow.querySelector('select');
  if (getDisplay()?.hdr === true) {
    segmentedField(content, t('panel.hdr'), [['off', t('panel.off')], ['on', t('panel.on')]],
      prefs.hdr ? 'on' : 'off', (v) => preference('hdr', v === 'on'));
  }
  const updateCodec = (session, report) => {
    if (session !== getCurrent() || !codecSelect.isConnected) return;
    const inbound = report && [...report.values()].find(r => r.type === 'inbound-rtp' && r.kind === 'video');
    const codec = report?.get(inbound?.codecId)?.mimeType?.split('/')[1];
    const text = codec && prefs.codec === 'auto' ? t('panel.automaticCodec', { codec }) : auto;
    if (codecSelect.options[0].text !== text) codecSelect.options[0].text = text;
  };
  updateCodec(getCurrent(), getLatestRtcStats?.(getCurrent()));
  return { syncDataSaverUi, updateCodec };
}
