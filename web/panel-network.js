import { el, segmentedField } from './panel-fields.js';
import { flow, number } from './performance-stats.js';
import { copyTextToClipboard } from './clipboard-data.js';
import { t } from './i18n.js';

export function formatNetworkPath(path) {
  if (!path) return '';
  if (path === 'vpn') return 'VPN';
  if (path === 'direct') return 'Direct';
  if (path.startsWith('relay:')) {
    const region = path.slice(6).trim();
    return region ? 'DERP (' + region + ')' : 'DERP';
  }
  return '';
}

export function renderNetworkPanel({ panel, content, getPrefs, getHost, getDisplay, getCurrent,
    save, refreshHud, subscribeRtcStats, showToast }) {
  const prefs = getPrefs();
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
  const hostDelay = reading(t('perf.hostDelay'));
  const buffer = reading(t('perf.buffer'));
  const discard = reading(t('perf.discard'));
  const recovery = reading('NACK / RTX / PLI');
  const switchTime = reading(t('perf.switch'));
  const bandwidth = reading(t('perf.rate'));
  const trends = reading(t('perf.history'));
  const overview = el('div', null, 'netOverview');
  const network = el('div', '—');
  const videoInfo = el('div', '—');
  const automatic = el('div', '');
  const adjustment = reading(t('auto.change'));
  overview.append(el('strong', t('ui.network')), network, videoInfo, automatic);
  automatic.hidden = true;
  content.append(overview);
  const details = el('details');
  details.append(el('summary', t('ui.diagnostics')));
  const relayFixRow = el('div', null, 'relay-fix-row');
  relayFixRow.hidden = true;
  const relayFixBtn = el('button', t('panel.relayFixAction'), 'relay-fix-btn');
  relayFixBtn.type = 'button';
  let relayCopyTimer = null;
  let stopStats = null;
  let lastNetworkPath = '';
  let lastRttText = '';
  let lastLossText = '';

  relayFixBtn.onclick = async () => {
    const path = formatNetworkPath(lastNetworkPath) || 'DERP';
    const detail = lastRttText ? ' (' + lastRttText + ')' : '';
    const host = getHost().name || 'this host';
    const prompt = t('panel.relayFixPrompt', { path, detail, host });
    try { if (!await copyTextToClipboard(prompt)) throw Error(); } catch { showToast(t('ui.copyFailed'), 3500); return; }
    if (!relayFixBtn.isConnected) return;
    relayFixBtn.textContent = t('panel.relayFixCopied');
    clearTimeout(relayCopyTimer);
    relayCopyTimer = setTimeout(() => {
      relayCopyTimer = null;
      relayFixBtn.textContent = t('panel.relayFixAction');
    }, 1800);
  };
  relayFixRow.append(relayFixBtn);
  overview.append(relayFixRow);
  const copy = el('button', t('ui.copyStats'), 'panelActionBtn');
  copy.type = 'button';
  copy.disabled = true;
  copy.onclick = async () => {
    // Copy only the visible metrics. Never include the URL, session ID or raw ICE report.
    const lines = [network.textContent, videoInfo.textContent];
    if (!automatic.hidden) lines.push(automatic.textContent);
    for (const field of readings.querySelectorAll('dt')) {
      if (!field.hidden) lines.push(field.textContent + ' · ' + field.nextElementSibling.textContent);
    }
    try {
      if (!await copyTextToClipboard(lines.join('\n'))) throw Error();
      showToast(t('ui.copiedStats'), 1800);
    } catch { showToast(t('ui.copyFailed'), 3500); }
  };
  details.append(readings, copy);
  const hud = segmentedField(content, t('panel.statsHud'),
    [['off', t('panel.off')], ['simple', t('perf.simple')], ['detail', t('perf.detail')]],
    prefs.hud === 'detail' ? 'detail' : prefs.hud ? 'simple' : 'off',
    v => {
      prefs.hud = v === 'detail' ? 'detail' : v === 'simple';
      save();
      refreshHud();
    });
  hud.dataset.hud = 'true';
  content.append(details);

  const join = (...values) => values.filter(Boolean).join(' · ');
  const renderNetwork = () => {
    network.textContent = join(formatNetworkPath(lastNetworkPath), lastRttText, lastLossText) || t('ui.wait');
    relayFixRow.hidden = !lastNetworkPath.startsWith('relay:');
  };
  const isVisible = (session) =>
    document.visibilityState === 'visible' &&
    session === getCurrent() &&
    panel.open &&
    details.isConnected;

  function onStatsTick(session, report, error, sample) {
    if (!isVisible(session)) return;
    automatic.hidden = true;
    adjustment.hidden = adjustment.previousElementSibling.hidden = true;
    copy.disabled = Boolean(error || !sample);
    if (copy.disabled) {
      for (const node of [...readings.querySelectorAll('dd'), network, videoInfo]) node.textContent = '—';
      relayFixRow.hidden = true;
      return;
    }
    const { stats: s, sender: host, videoIn: video, pair } = sample;
    if (session.adaptive) {
      const { current, reason } = session.adaptive;
      automatic.hidden = false;
      automatic.textContent = reason === 'paused' ? t('auto.paused') :
        t('auto.tier', { size: current.autoHeight, fps: current.fps, cap: current.maxBitrateMbps });
      if (reason) {
        adjustment.hidden = adjustment.previousElementSibling.hidden = false;
        adjustment.textContent = t('auto.' + reason);
      }
    }
    const codec = report.get(video.codecId)?.mimeType?.split('/')[1];
    const resolution = record => record?.frameWidth && record.frameHeight && record.frameWidth + ' × ' + record.frameHeight;
    videoInfo.textContent = join(codec, resolution(video), number(s.decode, 1) + ' fps', number(s.mbps, 1) + ' Mbps');
    pipeline.textContent = join(getDisplay()?.name, s.idle && t('perf.idle'), flow(s), (s.fps || prefs.fps) + ' fps ' + t('perf.target'));
    sender.textContent = join(host?.encoderImplementation, resolution(host), host?.powerEfficientEncoder && 'HW') || '—';
    receiver.textContent = join(codec, video.decoderImplementation, resolution(video), video.powerEfficientDecoder && 'HW') || '—';
    delay.textContent = [s.encMs, s.bufferMs, s.decMs].map(v => number(v, 1)).join(' / ') + ' ms';
    hostDelay.textContent = [s.waitMs, s.sendMs].map(v => number(v, 1)).join(' / ') + ' ms';
    buffer.textContent = [s.jitterMs, s.minBufferMs, s.targetBufferMs].map(v => number(v, 1)).join(' / ') + ' ms';
    discard.textContent = [s.coalesced, s.encoderDrops, s.sendDrops].map(v => number(v)).join(' / ');
    recovery.textContent = [s.nack, s.rtx, s.pli].map(v => number(v)).join(' / ');
    switchTime.textContent = session.switchMs == null ? '—' : number(session.switchMs) + ' ms';
    bandwidth.textContent = [s.mbps, s.target, s.limit].map(v => number(v, 1)).join(' / ') + ' Mbps';
    trends.textContent = [s.ten, s.minute].map(v => number(v?.decode, 1) + ' fps · ' + number(v?.dropped) + ' ' + t('perf.drops')).join('   /   ');
    lastNetworkPath = getHost()?.vpnPath ? 'vpn' : host?.networkPath || '';
    lastRttText = Number.isFinite(pair?.currentRoundTripTime)
      ? Math.round(pair.currentRoundTripTime * 1000) + ' ms RTT' : '';
    lastLossText = Number.isFinite(s.loss) ? number(s.loss, 2) + '% ' + t('perf.loss') : '';
    renderNetwork();
  }
  stopStats = subscribeRtcStats(onStatsTick);
  return () => {
    stopStats();
    clearTimeout(relayCopyTimer);
  };
}
