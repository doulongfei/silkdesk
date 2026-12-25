import { renderKeyboardPanel } from './panel-keyboard.js';
import { api } from './api.js';
import { installPrivacy } from './privacy-screen.js';
import { sameOfferMaxSize } from './display-mode.js';
import { localizeError, t } from './i18n.js';
import { el, segmentedField } from './panel-fields.js';
import { renderStreamPanel } from './panel-stream.js';
import { renderNetworkPanel, formatNetworkPath } from './panel-network.js';
import { installDisplayPicker } from './panel-display.js';
import { renderClipboardPanel } from './panel-clipboard.js';
import { renderWakePanel } from './panel-session.js';
import { canSwapCtrlCmd } from './input.js';

export { formatNetworkPath };

const $ = (id) => document.getElementById(id);

export function installPanels({
  panel, clipboard,
  capture,
  isOsFullscreen,
  toolbar,
  zoom,
  touchViewer,
  input,
  getHost,
  setHost,
  getDisplay,
  setDisplay,
  getPrefs,
  getSwapCtrlCmd,
  setSwapCtrlCmd,
  getCurrent,
  save,
  streamMode,
  codecName,
  selectDisplay,
  beginSelection,
  getSelectionGeneration,
  isSelectionCurrent,
  connect,
  load,
  refreshBadges,
  refreshHud,
  subscribeRtcStats,
  getLatestRtcStats,
  scheduleHide,
  clearHideTimer,
  onHostUpdate,
  onCodecChange,
  showToast,
  restoreStageFocus,
  disconnect,
}) {
  const content = $('panelContent');
  let activeTrigger = null;
  let disposePage = null;
  let streamUpdates = Promise.resolve();

  let syncDataSaverUi = null;
  const picker = installDisplayPicker({content, panel, openPanel, closePanel, getDisplay, getHost, getPrefs,
    selectDisplay, beginSelection, isSelectionCurrent, getSelectionGeneration, getCurrent, touchViewer, input,
    load, setHost, setDisplay, connect, zoom, refreshBadges, showToast, save});

  let update = null;
  const updateButton = $('updateButton');
  const busyUpdate = () => ['downloading', 'verifying', 'installing'].includes(update?.state);

  function refreshUpdate(next) {
    update = next;
    const state = update?.state || 'available';
    updateButton.hidden = !update || !(update.available || ['available', 'downloading', 'verifying', 'installing', 'error'].includes(state));
    updateButton.dataset.state = state;
    $('moreTools').classList.toggle('hasUpdate', !updateButton.hidden);
    $('moreTools').setAttribute('aria-label', t('tools.more') + (updateButton.hidden ? '' : ' · ' + t('update.buttonAria')));
    const pct = Math.round(Math.min(1, Math.max(0, Number(update?.progress) || 0)) * 100);
    updateButton.style.setProperty('--update-progress', state === 'downloading' ? pct : 30);
    updateButton.title = t('update.buttonTitle', { version: update?.available || '' });
    if (panel.open && activeTrigger === updateButton) {
      if (update) renderUpdate();
      else closePanel();
    }
  }

  function renderUpdate() {
    if (!update) return;
    content.replaceChildren();
    const card = el('div', null, 'updateCard');
    const header = el('div', null, 'updateHeader');
    header.append(el('span', t('update.panelTitle'), 'updateTitle'),
      el('span', update.available ? `v${update.available}` : '', 'updateVersion'));
    card.append(header);
    if (update.notes) card.append(el('div', update.notes, 'updateNotes'));
    if (busyUpdate()) {
      const wrap = el('div', null, 'updateProgressWrap');
      const track = el('div', null, 'updateProgressTrack');
      const fill = el('div', null, 'updateProgressFill');
      const pct = Math.round(Math.min(1, Math.max(0, Number(update.progress) || 0)) * 100);
      if (update.state === 'downloading') fill.style.transform = `scaleX(${pct / 100})`;
      else fill.classList.add('indeterminate');
      track.append(fill);
      wrap.append(track, el('div', t('update.' + update.state, { version: update.available, pct }), 'updateStatus'));
      card.append(wrap);
    }
    if (update.state === 'error') card.append(el('div', update.error ? localizeError(update.error) : t('update.failed'), 'updateError'));
    if (!busyUpdate()) {
      const button = el('button', t('update.action'), 'updatePrimary');
      button.onclick = async () => {
        if (!window.confirm(t('ui.confirmUpdate'))) return;
        button.disabled = true;
        try {
          const result = await api('/api/update/install', 'POST');
          onHostUpdate(result.update);
          if (result?.ok && result.update?.state === 'available') closePanel();
        } catch (error) {
          onHostUpdate({ ...update, state: 'error', error: error.detail || error.message });
        }
      };
      card.append(button);
    }
    content.append(card);
  }

  updateButton.onclick = () => {
    if (update && openPanel(t('update.panelTitle'), updateButton)) renderUpdate();
  };

  const clearText = () => content.querySelector('#localIme')?.dispatchEvent(new Event('cleartext'));
  window.addEventListener('blur', clearText);
  document.addEventListener('visibilitychange', () => { if (document.hidden) clearText(); });
  function closePanel() {
    if (!panel.open) return;
    picker.dispose();
    clearText();
    panel.close();
  }

  function openPanel(title, trigger, kind = '') {
    if (!getPrefs() || !getDisplay()) return false;
    if (panel.open && activeTrigger === trigger) {
      closePanel();
      return false;
    }
    if (activeTrigger) activeTrigger.setAttribute('aria-expanded', 'false');
    disposePage?.();
    disposePage = null;
    input.releaseAll();
    picker.dispose();
    syncDataSaverUi = null;
    clearText();
    content.replaceChildren();
    panel.scrollTop = 0;
    if (kind) panel.dataset.kind = kind;
    else delete panel.dataset.kind;
    panel.setAttribute('aria-label', title);
    activeTrigger = trigger || null;
    if (activeTrigger) activeTrigger.setAttribute('aria-expanded', 'true');
    if (!panel.open) panel.show();
    clearHideTimer();
    return true;
  }

  panel.addEventListener('close', () => {
    if (panel.open) return;
    if (clipboard) clipboard.onPreferences = null;
    clearText();
    delete panel.dataset.kind;
    picker.dispose();
    syncDataSaverUi = null;
    disposePage?.();
    disposePage = null;
    const trigger = activeTrigger;
    if (activeTrigger) {
      activeTrigger.setAttribute('aria-expanded', 'false');
      activeTrigger = null;
    }
    restoreStageFocus?.(panel);
    if (trigger) restoreStageFocus?.(trigger);
    scheduleHide();
  });
  document.addEventListener('pointerdown', (e) => {
    if (!panel.open) return;
    if (panel.contains(e.target) || toolbar.contains(e.target)) return;
    closePanel();
  });
  document.addEventListener('keydown', (e) => {
    if (!e.defaultPrevented && !e.isComposing && e.keyCode !== 229 && e.key === 'Escape' && panel.open) {
      e.preventDefault();
      closePanel();
    }
  });

  function preference(key, value) {
    const prefs = getPrefs();
    if (prefs[key] === value) return;
    prefs[key] = value;
    if (key === 'codec') onCodecChange?.();
    save();
    refreshBadges();
    connect();
  }

  function updateLiveStream(payload) {
    const session = getCurrent();
    const epoch = getSelectionGeneration();
    streamUpdates = streamUpdates.then(async () => {
      if (getCurrent() !== session || !isSelectionCurrent(epoch)) return;
      await applyLiveStream(payload);
    });
  }

  async function applyLiveStream(payload) {
    const current = getCurrent();
    if (current?.id) {
      try {
        await api('/api/sessions/' + encodeURIComponent(current.id) + '/stream', 'POST', payload);
        return;
      } catch {
      }
    }
    if (current !== getCurrent()) return;
    connect();
  }

  function setStreamProfile(patch) {
    const p = getPrefs();
    if (!p) return;
    const before = streamMode(p);
    const wasLan = p.lan;
    Object.assign(p, patch);
    const mode = streamMode(p);
    p.fps = mode.fps;
    save();
    refreshBadges();
    syncDataSaverUi?.();
    const current = getCurrent();
    // Re-probe codec levels on FPS changes. A bitrate-only update stays in-session.
    if (!current?.id || (wasLan || p.lan) && (wasLan !== p.lan || mode.fps !== before.fps)
        || !sameOfferMaxSize(current.offerMaxSize, mode.size)) {
      connect();
      return;
    }
    updateLiveStream({
      fps: mode.fps,
      updateBitrate: true,
      maxBitrateMbps: mode.maxBitrateMbps,
    });
  }

  function setDataSaver(enabled) {
    setStreamProfile({ dataSaver: Boolean(enabled), lan: false });
  }

  installPrivacy({ button: $('privacyButton'), openPanel, closePanel, content, getHost, getCurrent, api, showToast, disconnect });

  if (clipboard) $('clipboardButton').onclick = () => {
    if (openPanel(t('clip.title'), $('clipboardButton'), 'clipboard'))
      disposePage = renderClipboardPanel({content, clipboard, input, closePanel});
  };

  function openKeyboardPanel() {
    if ($('keyboardButton').hidden || !openPanel(t('keys.title'), $('keyboardButton'), 'keyboard')) return;
    if (getHost()?.platform === 'macos' && input.desktopKeys) {
      renderKeyboardPanel({ content, input, capture, closePanel, isOsFullscreen, showToast, getHost, getDisplay });
    } else {
      if (canSwapCtrlCmd(getHost()?.platform, touchViewer))
        segmentedField(content, t('panel.swapCtrlCmd'), [['off', t('panel.off')], ['on', t('panel.on')]],
          getSwapCtrlCmd?.() ? 'on' : 'off', v => setSwapCtrlCmd?.(v === 'on'));
      if (getHost()?.platform === 'windows') {
        const cad = el('button', t('panel.sendCad'), 'panelActionBtn');
        cad.onclick = () => { input?.sendSas?.(); closePanel(); };
        content.append(cad);
      }
    }
  }
  $('keyboardButton').onclick = openKeyboardPanel;

  $('qualityButton').onclick = () => {
    if (!openPanel(t('ui.quality'), $('qualityButton'), 'stream')) return;
    const stream = renderStreamPanel({content, getHost, getPrefs, getCurrent, getDisplay, getLatestRtcStats,
      codecName, preference, setStreamProfile, streamMode});
    syncDataSaverUi = stream.syncDataSaverUi;
    disposePage = subscribeRtcStats(stream.updateCodec, { localOnly: true });
  };
  $('networkButton').onclick = () => {
    if (openPanel(t('ui.network'), $('networkButton'), 'network'))
      disposePage = renderNetworkPanel({panel, content, getPrefs, getHost, getDisplay, getCurrent,
        save, refreshHud, subscribeRtcStats, showToast});
  };
  $('wakeTools').onclick = () => {
    if (openPanel(t('wol.section'), $('wakeTools'), 'wake')) renderWakePanel({content, getHost, showToast});
  };

  return { closePanel, openKeyboardPanel, openDisplayPanel: picker.openDisplayPanel, refreshUpdate, setDataSaver };
}
