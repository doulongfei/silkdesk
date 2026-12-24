import { optionalStorage, createViewGate, coalesceRefresh } from './view-lifecycle.js';
const localStorage = optionalStorage('localStorage');
import { keyboardClient } from './keyboard-client.js';
import { switchDelivery } from './keyboard-switcher.js';
import { remoteCombo } from './keyboard-shortcuts.js';
import { defaultSwap } from './desktop-keys.js';
import { installCapture } from './keyboard-capture.js';
import { installLock } from './direct-lock.js';
import { api } from './api.js';
import { setAudioOffer } from './codec.js';
import { planStream, restoreProfile } from './stream-policy.js';
import { viewerMatchTarget } from './display-mode.js';
import { installDisplaySwitcher } from './display-switcher.js';
import { initLanguage, onLanguageChange, t } from './i18n.js';
import { createZoom, createDesktopView } from './zoom.js';
import { installInput } from './input.js';
import { installTransfer } from './transfer.js';
import { installMobileUI } from './mobile-ui.js';
import { installPanels } from './panels.js';
import { $, initOverlay } from './overlay.js';
import { codecName, initSession } from './session.js';

function measureViewerHz() {
  return new Promise((resolve) => {
    let done = false;
    const finish = (hz) => {
      if (done) return;
      done = true;
      resolve(hz);
    };
    const fallback = setTimeout(() => finish(60), 400);
    const deltas = [];
    let last = 0;
    const step = (now) => {
      if (done) return;
      if (last) deltas.push(now - last);
      last = now;
      if (deltas.length < 14) {
        requestAnimationFrame(step);
        return;
      }
      clearTimeout(fallback);
      deltas.sort((a, b) => a - b);
      const median = deltas[Math.floor(deltas.length / 2)];
      const hz = median > 0 ? 1000 / median : 60;
      finish(hz >= 110 ? 120 : hz >= 82 ? 90 : 60);
    };
    requestAnimationFrame(step);
  });
}

const DEFAULTS = {
  codec: 'auto',
  dataSaver: false,
  audio: true,
  touch: 'mouse',
  view: 'fit',
  hud: false,
  hdr: false,
};

startViewer();

function startViewer() {
  const viewGate = createViewGate();
  initLanguage();
  document.body.classList.add('view-mode');
  const video = $('screen');
  const touchViewer =
    matchMedia('(pointer: coarse)').matches ||
    (navigator.maxTouchPoints > 0 && matchMedia('(max-width: 1024px)').matches && !matchMedia('(pointer: fine)').matches);
  const phoneViewer = touchViewer && Math.min(screen.width, screen.height) < 600;
  document.body.classList.toggle('touch-mode', touchViewer);
  $('viewer').hidden = false;
  $('viewer').classList.remove('booting');
  const stage = $('stage');
  const toolbar = $('toolbar');
  const panel = $('panel');
  let host, display, prefs, input, panels, transfer, displaySwitcher, session, overlay;
  let hideTimer;
  let viewerHz = 60;
  let selectionGeneration = 0;

  const getHost = () => host;
  const getDisplay = () => display;
  const syncCursorBaked = () => {
    stage.classList.toggle('cursor-baked', !touchViewer && Boolean(display?.cursorBaked));
  };
  const setDisplay = (next) => {
    display = next;
    syncCursorBaked();
    displaySwitcher?.refresh();
  };
  const getPrefs = () => prefs;
  let swapCtrlCmd = defaultSwap(null, navigator.platform);
  try {
    swapCtrlCmd = defaultSwap(localStorage.getItem('silkdesk.swapCtrlCmd'), navigator.platform);
  } catch {}
  const getSwapCtrlCmd = () => swapCtrlCmd;
  const setSwapCtrlCmd = (enabled) => {
    swapCtrlCmd = Boolean(enabled);
    try {
      localStorage.setItem('silkdesk.swapCtrlCmd', swapCtrlCmd ? '1' : '0');
    } catch {}
    input?.releaseKeyboard?.();
  };
  const getCurrent = () => session?.current;
  const beginSelection = () => ++selectionGeneration;
  const getSelectionGeneration = () => selectionGeneration;
  const isSelectionCurrent = (generation) => generation === selectionGeneration;

  function streamMode(p = prefs) {
    return planStream(p, display, viewerHz, touchViewer, getCurrent()?.videoCodec);
  }

  // Selection always waits for this measurement before negotiating.
  const viewerHzReady = measureViewerHz().then(hz => { viewerHz = hz; });

  const prefKey = () => 'silkdesk.display.' + display.id;
  function save() {
    if (!display || !prefs) return;
    try {
      localStorage.setItem(prefKey(), JSON.stringify(prefs));
    } catch {}
  }
  const setLabel = (id, text) => {
    const el = $(id);
    const label = el.querySelector('.btnLabel');
    if (label) label.textContent = text;
    else el.textContent = text;
  };

  function refreshBadges() {
    if (!display || !prefs) return;
    const isWin = host?.platform === 'windows';
    const target = viewerMatchTarget(host?.platform);
    const curW = isWin ? (display.pixelWidth || display.width) : display.width;
    const curH = isWin ? (display.pixelHeight || display.height) : display.height;
    const mismatch = !phoneViewer && (curW !== target.width || curH !== target.height);
    $('displayMismatchDot').hidden = !mismatch;
    setLabel('qualityButton', prefs.lan ? t('panel.lan') : prefs.dataSaver ? t('panel.dataSaver') : t('panel.auto'));
    $('qualityButton').title = t('toolbar.streamTitle');
    $('remoteEsc').hidden = touchViewer || host?.platform !== 'macos';
    $('keyboardButton').hidden = $('remoteEsc').hidden;
    $('remoteApp').hidden = $('remoteEsc').hidden;
    $('keyboardButton').title = t('keys.title') + ' · ' + t(isOsFullscreen() ? client.nativeMessage : 'keys.' + capture.status());
    $('remoteEsc').title = t('keys.sendEscape');
  }

  function restoreStageFocus(expectedEl) {
    if (panel.open || !$('connection').hidden) return;
    const active = document.activeElement;
    if (
      !active ||
      active === document.body ||
      active === document.documentElement ||
      (expectedEl && (active === expectedEl || expectedEl.contains?.(active)))
    ) {
      stage.focus({ preventScroll: true });
    }
  }

  function refreshSound() {
    if (!prefs) return;
    const active = prefs.audio && !video.muted;
    setLabel('sound', t('toolbar.sound'));
    $('sound').setAttribute('aria-pressed', String(active));
    $('sound').title = active ? t('toolbar.mute') : t('toolbar.unmute');
  }

  $('sound').onclick = async () => {
    const activeSession = getCurrent();
    if (!prefs || !activeSession?.id) return;
    const enable = !(prefs.audio && !video.muted);
    prefs.audio = enable;
    save();
    video.muted = !enable;
    refreshSound();
    if (!enable) {
      restoreStageFocus($('sound'));
      return;
    }
    const sound = $('sound');
    sound.title = t('toolbar.sound');
    const playing = video.play().then(() => null, (error) => error);
    try {
      if (!activeSession.audio) {
        sound.disabled = true;
        activeSession.pc.addTransceiver('audio', { direction: 'recvonly' });
        await setAudioOffer(activeSession.pc);
        const answer = await api('/api/sessions/' + encodeURIComponent(activeSession.id) + '/audio', 'POST', {
          sdp: activeSession.pc.localDescription.sdp,
        });
        if (getCurrent() !== activeSession) return;
        await activeSession.pc.setRemoteDescription({ type: 'answer', sdp: answer.sdp });
        activeSession.audio = true;
      }
      const playbackError = await playing;
      if (playbackError) throw playbackError;
    } catch (error) {
      if (getCurrent() !== activeSession) return;
      video.muted = true;
      prefs.audio = false;
      save();
      refreshSound();
      sound.title = t('toolbar.unmute');
    } finally {
      if (getCurrent() === activeSession) sound.disabled = false;
      restoreStageFocus(sound);
    }
  };

  // Installed Chrome windows can also request DOM fullscreen.
  const client = keyboardClient();
  const isOsFullscreen = () =>
    !document.fullscreenElement &&
    window.matchMedia('(display-mode: fullscreen)').matches;
  const syncFullscreenButton = () => {
    const active = Boolean(document.fullscreenElement);
    const hideFull = !document.fullscreenEnabled;
    const restore = !active && capture.status() === 'reenter' && capture.ready() && !isOsFullscreen();
    const title = t(active ? 'toolbar.exitFullscreen' : restore ? 'keys.resumeFull' : 'toolbar.fullscreen');
    setLabel('full', title);
    $('full').setAttribute('aria-label', title);
    $('full').title = title;
    $('full').dataset.restore = String(restore);
    $('full').dataset.fullscreen = String(active);
    $('full').hidden = hideFull;
    const prev = $('full').previousElementSibling;
    if (prev?.classList.contains('divider')) prev.hidden = hideFull;
  };
  const capture = installCapture({
    viewer: $('viewer'), requireSession: true,
    settings: () => !touchViewer && host?.platform === 'macos' ? input?.desktopKeys : null,
    releaseKeys: reason => reason === 'fullscreen' ? input?.releaseForView() : input?.releaseAll(),
    onError: error => transfer?.showToast(error.message || t('keys.rejected'), 4000),
    onState: showKeyboardState,
    onTransport() {
      if (!capture.ready()) {
        delivery.reset();
        delete switchButton.dataset.status;
        switchButton.title = t('keys.targetApp');
        $('switchReceipt')?.dispatchEvent(new Event('receipt'));
      }
      $('inputGap').hidden = !capture.inGap() || touchViewer || host?.platform !== 'macos';
      syncFullscreenButton();
      refreshCapturePanel();
    },
  });
  function refreshCapturePanel() {
    if (panel?.open) $('panelContent').querySelector('strong')?.dispatchEvent(new Event('capturechange'));
  }
  function showKeyboardState(state) {
    syncFullscreenButton();
    const button = $('remoteEsc');
    button.dataset.lock = state;
    $('keyboardButton').dataset.lock = state;
    $('keyboardButton').title = t('keys.title') + ' · ' + t(isOsFullscreen() ? client.nativeMessage : 'keys.' + state);
    refreshCapturePanel();
    if (state === 'reenter') transfer?.showToast(t('keys.reenter'), 6000);
    if (button.hidden || !document.fullscreenElement || !['unavailable', 'rejected', 'locked', 'paused', 'requested', 'http', 'retry', 'suspended'].includes(state)) return;
    if (!transfer?.hasActionToast?.()) transfer?.showToast(t('keys.' + state), 6000);
  }
  document.addEventListener('fullscreenchange', () => {
    const active = Boolean(document.fullscreenElement);
    syncFullscreenButton();
    refreshBadges();
    void capture.sync();
    if (active && !panel.open && $('connection').hidden) stage.focus({ preventScroll: true });
  });
  const switchButton = $('remoteApp');
  const delivery = switchDelivery(appStatus);
  function appStatus(status) {
    switchButton.dataset.status = status;
    $('switchReceipt')?.dispatchEvent(new Event('receipt'));
    switchButton.title = t('keys.targetApp') + ' · ' + t('keys.' + status);
    if ((status === 'notSent' || status === 'appUnknown') && !transfer?.hasActionToast?.())
      transfer?.showToast(t('keys.' + status), 3500);
  }
  function sendControl(data) {
    const current = getCurrent();
    const releasing = data.action === 'up' || data.phase === 'end';
    const target = !viewGate.pending && !directLock.shielded && !current?.waitingForScreen && (!capture.inGap() || releasing) ? current : null;
    if (data.type === 'key' && data.code === 'Tab' && (data.modifiers & 14) === 8 && !data.repeat &&
        data.action === 'down' && host?.platform === 'macos') {
      return delivery.send(target, data, host.appSwitchAck === 1);
    }
    return target?.sendInput(data) ?? false;
  }
  switchButton.onclick = () => {
    panels?.closePanel();
    input.releaseAll();
    input.keyCombo('MetaLeft', 'Tab');
    stage.focus({ preventScroll: true });
  };
  $('remoteEsc').onmousedown = event => event.preventDefault();
  $('remoteEsc').onclick = event => {
    panels?.closePanel();
    input.sendEscape(event);
    stage.focus({ preventScroll: true });
  };
  const onViewportChange = () => {
    syncFullscreenButton();
    refreshBadges();
    refreshCapturePanel();
  };
  window.addEventListener('resize', onViewportChange);
  screen?.orientation?.addEventListener?.('change', onViewportChange);
  syncFullscreenButton();
  $('full').onclick = async () => {
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else if (isOsFullscreen()) transfer?.showToast(t(client.nativeMessage), 4000);
      else if (document.fullscreenEnabled) await capture.enter(capture.status() === 'reenter');
    } catch (error) {
      transfer?.showToast(error.message || t('keys.off'), 4000);
    }
    stage.focus({ preventScroll: true });
  };

  let hasPlayedFirstFrame = false;
  let initialHideUntil = 0;
  let toolbarPinned = localStorage.getItem('silkdesk.pinBar') === '1';
  function refreshPin() {
    const btn = $('pinBarButton');
    btn.setAttribute('aria-pressed', String(toolbarPinned));
    btn.title = toolbarPinned ? t('toolbar.unpinTitle') : t('toolbar.pinTitle');
    if (toolbarPinned) {
      clearTimeout(hideTimer);
      toolbar.classList.remove('collapsed');
      $('revealBar').classList.remove('visible');
    } else {
      scheduleHide();
    }
  }
  $('pinBarButton').onclick = () => {
    toolbarPinned = !toolbarPinned;
    localStorage.setItem('silkdesk.pinBar', toolbarPinned ? '1' : '0');
    refreshPin();
    restoreStageFocus($('pinBarButton'));
  };
  function reveal(delay = 2400) {
    toolbar.classList.remove('collapsed');
    $('revealBar').classList.remove('visible');
    scheduleHide(delay);
  }
  function collapse() {
    clearTimeout(hideTimer);
    if (!hasPlayedFirstFrame || toolbarPinned || panel.open || !$('connection').hidden) return;
    toolbar.classList.add('collapsed');
    $('revealBar').classList.add('visible');
  }
  function scheduleHide(delay = 2400) {
    clearTimeout(hideTimer);
    if (!hasPlayedFirstFrame || toolbarPinned || panel.open || !$('connection').hidden) return;
    const baseMs = typeof delay === 'number' ? delay : 2400;
    const waitMs = Math.max(baseMs, initialHideUntil - performance.now());
    hideTimer = setTimeout(() => {
      if (toolbarPinned || toolbar.matches(':focus-within') || panel.open) return;
      collapse();
    }, waitMs);
  }
  refreshPin();

  let previousVolume = 1;
  const directLock = installLock({ api, t, verified: () => session?.resumeVerified(), privacy(on) {
    if (on) {
      previousVolume = video.volume;
      video.volume = 0;
      input?.releaseAll();
      transfer?.cancelTransfers?.();
      transfer?.resetSession?.();
      panels?.closePanel();
      void capture.release(true).catch(() => {});
    } else {
      video.volume = previousVolume;
    }
    video.style.visibility = on || getCurrent()?.waitingForScreen ? 'hidden' : '';
  }, shutdown() {
    beginSelection();
    panels?.closePanel();
    session.setSuppressAutoReconnect(true);
    void capture.release(true).catch(() => {});
    transfer?.cancelTransfers?.();
    session.stopSession({ deleteRemote: false });
    video.pause();
    video.srcObject = null;
    video.removeAttribute('src');
    video.load();
    display = prefs = null;
  } });
  async function load() {
    if (directLock.locked) return;
    const generation = beginSelection();
    panels?.closePanel();
    session.stopSession();
    viewGate.reset();
    display = null;
    syncCursorBaked();
    displaySwitcher?.refresh();
    prefs = null;
    session.setSuppressAutoReconnect(true);
    try {
      const status = await api('/api/status');
      if (!isSelectionCurrent(generation)) return;
      host = status;
      directLock.sync(status.directLock === true, status.directLoginID);
      if (overlay.completedUpdateVersion && status.update?.current !== overlay.completedUpdateVersion) {
        overlay.clearCompletedUpdateVersion();
      }
      overlay.receiveHostUpdate(host.update);
      if (overlay.hostUpdating) return;
      if (host.sameDevice) {
        overlay.showConnection(t('conn.sameDevice'), true);
        $('reconnect').hidden = true;
        return;
      }
      const routeID =
        location.pathname.split('/')[1] === 'display'
          ? decodeURIComponent(location.pathname.split('/')[2] || '')
          : null;
      const id = routeID ?? localStorage.getItem('silkdesk.lastDisplay');
      let next = host.displays.find((d) => d.id === id);
      const fellBackFromRoute = Boolean(routeID && !next);
      next ??= host.displays.find((d) => d.primary) || host.displays[0];
      if (!host.screenRecording && host.platform === 'macos')
        throw new Error(t('conn.needScreenPerm'));
      if (!next) {
        overlay.showConnection(t('conn.noDisplay'), true);
        $('addVirtualButton').hidden = host.virtualDisplays === false;
        return;
      }
      if (fellBackFromRoute) {
        history.replaceState(null, '', '/display/' + encodeURIComponent(next.id));
      }
      await selectDisplay(next, false, generation);
    } catch (error) {
      if (!isSelectionCurrent(generation)) return;
      if (error.status === 401 || error.authRequired) {
        if (error.code === 'direct-locked') directLock.show();
        else overlay.showAuth();
        return;
      }
      const isPrereq = error.message === t('conn.needScreenPerm') || error.message === t('conn.displayGone');
      if (isPrereq) overlay.showConnection(error.message, true);
      else overlay.showConnection(t('conn.failed'), true, { context: 'Web Viewer status', error: error.detail || error.message || String(error) });
    }
  }

  async function selectDisplay(next, push, generation = beginSelection(), matchViewer = true) {
    if (!isSelectionCurrent(generation)) return;
    if (display || viewGate.pending) {
      input?.releaseForView();
      viewGate.begin(next.id, getCurrent());
      session.stopSession({ replacing: true });
    }
    await viewerHzReady;
    if (!isSelectionCurrent(generation)) return;
    if (next.isVirtual && matchViewer && !phoneViewer) {
      const isWin = host.platform === 'windows';
      const target = viewerMatchTarget(host.platform, { virtual: true });
      const curW = isWin ? (next.pixelWidth || next.width) : next.width;
      const curH = isWin ? (next.pixelHeight || next.height) : next.height;
      const curHiDPI = !isWin && (next.pixelWidth || next.width) > next.width;
      if (curW !== target.width || curH !== target.height || curHiDPI !== target.hiDPI) {
        try {
          next = await api('/api/displays/' + encodeURIComponent(next.id) + '/mode', 'POST', target, { signal: AbortSignal.timeout(8000) });
        } catch {
          // Keep current virtual mode if the host cannot apply this geometry.
        }
      }
    }
    if (!isSelectionCurrent(generation)) return;
    display = next;
    syncCursorBaked();
    displaySwitcher?.refresh();
  };
  const getPrefs = () => prefs;
  let swapCtrlCmd = defaultSwap(null, navigator.platform);
  try {
    swapCtrlCmd = defaultSwap(localStorage.getItem('silkdesk.swapCtrlCmd'), navigator.platform);
  } catch {}
  const getSwapCtrlCmd = () => swapCtrlCmd;
  const setSwapCtrlCmd = (enabled) => {
    swapCtrlCmd = Boolean(enabled);
    try {
      localStorage.setItem('silkdesk.swapCtrlCmd', swapCtrlCmd ? '1' : '0');
    } catch {}
    input?.releaseKeyboard?.();
  };
  const getCurrent = () => session?.current;
  const beginSelection = () => ++selectionGeneration;
  const getSelectionGeneration = () => selectionGeneration;
  const isSelectionCurrent = (generation) => generation === selectionGeneration;

  function streamMode(p = prefs) {
    return planStream(p, display, viewerHz, touchViewer, getCurrent()?.videoCodec);
  }

  // Selection always waits for this measurement before negotiating.
  const viewerHzReady = measureViewerHz().then(hz => { viewerHz = hz; });

  const prefKey = () => 'silkdesk.display.' + display.id;
  function save() {
    if (!display || !prefs) return;
    try {
      localStorage.setItem(prefKey(), JSON.stringify(prefs));
    } catch {}
  }
  const setLabel = (id, text) => {
    const el = $(id);
    const label = el.querySelector('.btnLabel');
    if (label) label.textContent = text;
    else el.textContent = text;
  };

  function refreshBadges() {
    if (!display || !prefs) return;
    const isWin = host?.platform === 'windows';
    const target = viewerMatchTarget(host?.platform);
    const curW = isWin ? (display.pixelWidth || display.width) : display.width;
    const curH = isWin ? (display.pixelHeight || display.height) : display.height;
    const mismatch = !phoneViewer && (curW !== target.width || curH !== target.height);
    $('displayMismatchDot').hidden = !mismatch;
    setLabel('qualityButton', prefs.lan ? t('panel.lan') : prefs.dataSaver ? t('panel.dataSaver') : t('panel.auto'));
    $('qualityButton').title = t('toolbar.streamTitle');
    $('remoteEsc').hidden = touchViewer || host?.platform !== 'macos';
    $('keyboardButton').hidden = $('remoteEsc').hidden;
    $('remoteApp').hidden = $('remoteEsc').hidden;
    $('keyboardButton').title = t('keys.title') + ' · ' + t(isOsFullscreen() ? client.nativeMessage : 'keys.' + capture.status());
    $('remoteEsc').title = t('keys.sendEscape');
  }

  function restoreStageFocus(expectedEl) {
    if (panel.open || !$('connection').hidden) return;
    const active = document.activeElement;
    if (
      !active ||
      active === document.body ||
      active === document.documentElement ||
      (expectedEl && (active === expectedEl || expectedEl.contains?.(active)))
    ) {
      stage.focus({ preventScroll: true });
    }
  }

  function refreshSound() {
    if (!prefs) return;
    const active = prefs.audio && !video.muted;
    setLabel('sound', t('toolbar.sound'));
    $('sound').setAttribute('aria-pressed', String(active));
    $('sound').title = active ? t('toolbar.mute') : t('toolbar.unmute');
  }

  $('sound').onclick = async () => {
    const activeSession = getCurrent();
    if (!prefs || !activeSession?.id) return;
    const enable = !(prefs.audio && !video.muted);
    prefs.audio = enable;
    save();
    video.muted = !enable;
    refreshSound();
    if (!enable) {
      restoreStageFocus($('sound'));
      return;
    }
    const sound = $('sound');
    sound.title = t('toolbar.sound');
    const playing = video.play().then(() => null, (error) => error);
    try {
      if (!activeSession.audio) {
        sound.disabled = true;
        activeSession.pc.addTransceiver('audio', { direction: 'recvonly' });
        await setAudioOffer(activeSession.pc);
        const answer = await api('/api/sessions/' + encodeURIComponent(activeSession.id) + '/audio', 'POST', {
          sdp: activeSession.pc.localDescription.sdp,
        });
        if (getCurrent() !== activeSession) return;
        await activeSession.pc.setRemoteDescription({ type: 'answer', sdp: answer.sdp });
        activeSession.audio = true;
      }
      const playbackError = await playing;
      if (playbackError) throw playbackError;
    } catch (error) {
      if (getCurrent() !== activeSession) return;
      video.muted = true;
      prefs.audio = false;
      save();
      refreshSound();
      sound.title = t('toolbar.unmute');
    } finally {
      if (getCurrent() === activeSession) sound.disabled = false;
      restoreStageFocus(sound);
    }
  };

  // Installed Chrome windows can also request DOM fullscreen.
  const client = keyboardClient();
  const isOsFullscreen = () =>
    !document.fullscreenElement &&
    window.matchMedia('(display-mode: fullscreen)').matches;
  const syncFullscreenButton = () => {
    const active = Boolean(document.fullscreenElement);
    const hideFull = !document.fullscreenEnabled;
    const restore = !active && capture.status() === 'reenter' && capture.ready() && !isOsFullscreen();
    const title = t(active ? 'toolbar.exitFullscreen' : restore ? 'keys.resumeFull' : 'toolbar.fullscreen');
    setLabel('full', title);
    $('full').setAttribute('aria-label', title);
    $('full').title = title;
    $('full').dataset.restore = String(restore);
    $('full').dataset.fullscreen = String(active);
    $('full').hidden = hideFull;
    const prev = $('full').previousElementSibling;
    if (prev?.classList.contains('divider')) prev.hidden = hideFull;
  };
  const capture = installCapture({
    viewer: $('viewer'), requireSession: true,
    settings: () => !touchViewer && host?.platform === 'macos' ? input?.desktopKeys : null,
    releaseKeys: reason => reason === 'fullscreen' ? input?.releaseForView() : input?.releaseAll(),
    onError: error => transfer?.showToast(error.message || t('keys.rejected'), 4000),
    onState: showKeyboardState,
    onTransport() {
      if (!capture.ready()) {
        delivery.reset();
        delete switchButton.dataset.status;
        switchButton.title = t('keys.targetApp');
        $('switchReceipt')?.dispatchEvent(new Event('receipt'));
      }
      $('inputGap').hidden = !capture.inGap() || touchViewer || host?.platform !== 'macos';
      syncFullscreenButton();
      refreshCapturePanel();
    },
  });
  function refreshCapturePanel() {
    if (panel?.open) $('panelContent').querySelector('strong')?.dispatchEvent(new Event('capturechange'));
  }
  function showKeyboardState(state) {
    syncFullscreenButton();
    const button = $('remoteEsc');
    button.dataset.lock = state;
    $('keyboardButton').dataset.lock = state;
    $('keyboardButton').title = t('keys.title') + ' · ' + t(isOsFullscreen() ? client.nativeMessage : 'keys.' + state);
    refreshCapturePanel();
    if (state === 'reenter') transfer?.showToast(t('keys.reenter'), 6000);
    if (button.hidden || !document.fullscreenElement || !['unavailable', 'rejected', 'locked', 'paused', 'requested', 'http', 'retry', 'suspended'].includes(state)) return;
    if (!transfer?.hasActionToast?.()) transfer?.showToast(t('keys.' + state), 6000);
  }
  document.addEventListener('fullscreenchange', () => {
    const active = Boolean(document.fullscreenElement);
    syncFullscreenButton();
    refreshBadges();
    void capture.sync();
    if (active && !panel.open && $('connection').hidden) stage.focus({ preventScroll: true });
  });
  const switchButton = $('remoteApp');
  const delivery = switchDelivery(appStatus);
  function appStatus(status) {
    switchButton.dataset.status = status;
    $('switchReceipt')?.dispatchEvent(new Event('receipt'));
    switchButton.title = t('keys.targetApp') + ' · ' + t('keys.' + status);
    if ((status === 'notSent' || status === 'appUnknown') && !transfer?.hasActionToast?.())
      transfer?.showToast(t('keys.' + status), 3500);
  }
  function sendControl(data) {
    const current = getCurrent();
    const releasing = data.action === 'up' || data.phase === 'end';
    const target = !viewGate.pending && !directLock.shielded && !current?.waitingForScreen && (!capture.inGap() || releasing) ? current : null;
    if (data.type === 'key' && data.code === 'Tab' && (data.modifiers & 14) === 8 && !data.repeat &&
        data.action === 'down' && host?.platform === 'macos') {
      return delivery.send(target, data, host.appSwitchAck === 1);
    }
    return target?.sendInput(data) ?? false;
  }
  switchButton.onclick = () => {
    panels?.closePanel();
    input.releaseAll();
    input.keyCombo('MetaLeft', 'Tab');
    stage.focus({ preventScroll: true });
  };
  $('remoteEsc').onmousedown = event => event.preventDefault();
  $('remoteEsc').onclick = event => {
    panels?.closePanel();
    input.sendEscape(event);
    stage.focus({ preventScroll: true });
  };
  const onViewportChange = () => {
    syncFullscreenButton();
    refreshBadges();
    refreshCapturePanel();
  };
  window.addEventListener('resize', onViewportChange);
  screen?.orientation?.addEventListener?.('change', onViewportChange);
  syncFullscreenButton();
  $('full').onclick = async () => {
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else if (isOsFullscreen()) transfer?.showToast(t(client.nativeMessage), 4000);
      else if (document.fullscreenEnabled) await capture.enter(capture.status() === 'reenter');
    } catch (error) {
      transfer?.showToast(error.message || t('keys.off'), 4000);
    }
    stage.focus({ preventScroll: true });
  };

  let hasPlayedFirstFrame = false;
  let initialHideUntil = 0;
  let toolbarPinned = localStorage.getItem('silkdesk.pinBar') === '1';
  function refreshPin() {
    const btn = $('pinBarButton');
    btn.setAttribute('aria-pressed', String(toolbarPinned));
    btn.title = toolbarPinned ? t('toolbar.unpinTitle') : t('toolbar.pinTitle');
    if (toolbarPinned) {
      clearTimeout(hideTimer);
      toolbar.classList.remove('collapsed');
      $('revealBar').classList.remove('visible');
    } else {
      scheduleHide();
    }
  }
  $('pinBarButton').onclick = () => {
    toolbarPinned = !toolbarPinned;
    localStorage.setItem('silkdesk.pinBar', toolbarPinned ? '1' : '0');
    refreshPin();
    restoreStageFocus($('pinBarButton'));
  };
  function reveal(delay = 2400) {
    toolbar.classList.remove('collapsed');
    $('revealBar').classList.remove('visible');
    scheduleHide(delay);
  }
  function collapse() {
    clearTimeout(hideTimer);
    if (!hasPlayedFirstFrame || toolbarPinned || panel.open || !$('connection').hidden) return;
    toolbar.classList.add('collapsed');
    $('revealBar').classList.add('visible');
  }
  function scheduleHide(delay = 2400) {
    clearTimeout(hideTimer);
    if (!hasPlayedFirstFrame || toolbarPinned || panel.open || !$('connection').hidden) return;
    const baseMs = typeof delay === 'number' ? delay : 2400;
    const waitMs = Math.max(baseMs, initialHideUntil - performance.now());
    hideTimer = setTimeout(() => {
      if (toolbarPinned || toolbar.matches(':focus-within') || panel.open) return;
      collapse();
    }, waitMs);
  }
  refreshPin();

  let previousVolume = 1;
  const directLock = installLock({ api, t, verified: () => session?.resumeVerified(), privacy(on) {
    if (on) {
      previousVolume = video.volume;
      video.volume = 0;
      input?.releaseAll();
      transfer?.cancelTransfers?.();
      transfer?.resetSession?.();
      panels?.closePanel();
      void capture.release(true).catch(() => {});
    } else {
      video.volume = previousVolume;
    }
    video.style.visibility = on || getCurrent()?.waitingForScreen ? 'hidden' : '';
  }, shutdown() {
    beginSelection();
    panels?.closePanel();
    session.setSuppressAutoReconnect(true);
    void capture.release(true).catch(() => {});
    transfer?.cancelTransfers?.();
    session.stopSession({ deleteRemote: false });
    video.pause();
    video.srcObject = null;
    video.removeAttribute('src');
    video.load();
    display = prefs = null;
  } });
  async function load() {
    if (directLock.locked) return;
    const generation = beginSelection();
    panels?.closePanel();
    session.stopSession();
    viewGate.reset();
    display = null;
    syncCursorBaked();
    displaySwitcher?.refresh();
    prefs = null;
    session.setSuppressAutoReconnect(true);
    try {
      const status = await api('/api/status');
      if (!isSelectionCurrent(generation)) return;
      host = status;
      directLock.sync(status.directLock === true, status.directLoginID);
      if (overlay.completedUpdateVersion && status.update?.current !== overlay.completedUpdateVersion) {
        overlay.clearCompletedUpdateVersion();
      }
      overlay.receiveHostUpdate(host.update);
      if (overlay.hostUpdating) return;
      if (host.sameDevice) {
        overlay.showConnection(t('conn.sameDevice'), true);
        $('reconnect').hidden = true;
        return;
      }
      const routeID =
        location.pathname.split('/')[1] === 'display'
          ? decodeURIComponent(location.pathname.split('/')[2] || '')
          : null;
      const id = routeID ?? localStorage.getItem('silkdesk.lastDisplay');
      let next = host.displays.find((d) => d.id === id);
      const fellBackFromRoute = Boolean(routeID && !next);
      next ??= host.displays.find((d) => d.primary) || host.displays[0];
      if (!host.screenRecording && host.platform === 'macos')
        throw new Error(t('conn.needScreenPerm'));
      if (!next) {
        overlay.showConnection(t('conn.noDisplay'), true);
        $('addVirtualButton').hidden = host.virtualDisplays === false;
        return;
      }
      if (fellBackFromRoute) {
        history.replaceState(null, '', '/display/' + encodeURIComponent(next.id));
      }
      await selectDisplay(next, false, generation);
    } catch (error) {
      if (!isSelectionCurrent(generation)) return;
      if (error.status === 401 || error.authRequired) {
        if (error.code === 'direct-locked') directLock.show();
        else overlay.showAuth();
        return;
      }
      const isPrereq = error.message === t('conn.needScreenPerm') || error.message === t('conn.displayGone');
      if (isPrereq) overlay.showConnection(error.message, true);
      else overlay.showConnection(t('conn.failed'), true, { context: 'Web Viewer status', error: error.detail || error.message || String(error) });
    }
  }

  async function selectDisplay(next, push, generation = beginSelection(), matchViewer = true) {
    if (!isSelectionCurrent(generation)) return;
    if (display || viewGate.pending) {
      input?.releaseForView();
      viewGate.begin(next.id, getCurrent());
      session.stopSession({ replacing: true });
    }
    await viewerHzReady;
    if (!isSelectionCurrent(generation)) return;
    if (next.isVirtual && matchViewer && !phoneViewer) {
      const isWin = host.platform === 'windows';
      const target = viewerMatchTarget(host.platform, { virtual: true });
      const curW = isWin ? (next.pixelWidth || next.width) : next.width;
      const curH = isWin ? (next.pixelHeight || next.height) : next.height;
      const curHiDPI = !isWin && (next.pixelWidth || next.width) > next.width;
      if (curW !== target.width || curH !== target.height || curHiDPI !== target.hiDPI) {
        try {
          next = await api('/api/displays/' + encodeURIComponent(next.id) + '/mode', 'POST', target, { signal: AbortSignal.timeout(8000) });
        } catch {
          // Keep current virtual mode if the host cannot apply this geometry.
        }
      }
    }
    if (!isSelectionCurrent(generation)) return;
    const prevSession = getCurrent();
    const prevCodec = prefs?.codec;
    const previousProfile = prefs;
    const prevHdrActive = Boolean(prefs?.hdr && display?.hdr);
    display = next;
    syncCursorBaked();
    let saved = {};
    try {
      const parsed = JSON.parse(localStorage.getItem(prefKey()) || '{}');
      if (parsed && typeof parsed === 'object') saved = parsed;
    } catch {}
    prefs = Object.fromEntries(Object.entries(DEFAULTS).map(([key, value]) => [key, saved[key] ?? value]));
    Object.assign(prefs, restoreProfile(saved, host.platform === 'macos'));
    prefs.hdr = Boolean(prefs.hdr);
    prefs.fps = streamMode(prefs).fps;
    const hostCodecs = Array.isArray(host.codecs) ? host.codecs : [];
    if (prefs.codec !== 'auto' && !hostCodecs.includes(prefs.codec)) prefs.codec = 'auto';
    const path = '/display/' + encodeURIComponent(display.id);
    if (push) history.pushState(null, '', path);
    else if (location.pathname !== path) history.replaceState(null, '', path);
    document.title =
      host.displays.length > 1
        ? host.name + ' · ' + display.name + ' · SilkDesk'
        : host.name + ' · SilkDesk';
    if (!touchViewer) zoom.setViewMode(prefs.view);
    setLabel('displayButton', display.name);
    $('displayButton').title = t('toolbar.displayTitle');
    displaySwitcher?.refresh();
    refreshBadges();
    refreshTouchMode();
    refreshSound();
    overlay.resetWeakNetworkDetector();
    overlay.refreshHud();
    if (push) session.selectTab(display.id);
    await session.connect();
  }

  function createDisplayConfigHandler(activeSession) {
    let gen;
    return coalesceRefresh(async () => {
      gen = selectionGeneration;
      if (getCurrent() !== activeSession || viewGate.pending && activeSession.displayID !== display?.id) return null;
      return api('/api/status', 'GET', undefined, { signal: AbortSignal.timeout(4500) });
    }, async status => {
      if (!status || getCurrent() !== activeSession || !isSelectionCurrent(gen)) return;
      host = status;
      $('viewerBindings')?.dispatchEvent(new Event('displaychange'));
      const next = status.displays.find(d => d.id === display?.id);
      const target = next || status.displays.find(d => d.primary) || status.displays[0];
      if (target) {
        if (next && !activeSession.waitingForScreen &&
            ['width','height','pixelWidth','pixelHeight','hdr','rotation','isVirtual'].every(k => next[k] === display[k])) {
          display = next;
          setLabel('displayButton', display.name);
          displaySwitcher?.refresh();
          return;
        }
        await selectDisplay(target, false, beginSelection(), false);
        return;
      }
      panels?.closePanel();
      if (status.platform === 'macos' && status.privacyScreen) {
        input.releaseAll();
        transfer?.resetSession?.();
        activeSession.waitingForScreen = true;
        video.style.visibility = 'hidden';
      } else {
        session.stopSession();
        display = prefs = null;
        syncCursorBaked();
        displaySwitcher?.refresh();
        session.setSuppressAutoReconnect(true);
        $('addVirtualButton').hidden = status.virtualDisplays === false;
      }
      overlay.showConnection(t('conn.noDisplay'), true);
    }, err => {
      if (getCurrent() === activeSession && isSelectionCurrent(gen)) {
        overlay.showConnection(t('conn.failed'), true, { context: 'Display refresh', error: err.detail || err.message || String(err) });
      }
    });
  }

  session = initSession({
    touchViewer,
    getHost,
    getDisplay,
    getPrefs,
    streamMode,
    refreshSound,
    scheduleHide,
    onViewReady: active => {
      if (!display || active.waitingForScreen || !viewGate.ready(active, getCurrent(), display.id)) return false;
      localStorage.setItem('silkdesk.lastDisplay', display.id);
      return true;
    },
    onFirstFrame: () => {
      if (!hasPlayedFirstFrame) {
        hasPlayedFirstFrame = true;
        initialHideUntil = performance.now() + 2800;
        reveal(2800);
      } else {
        scheduleHide();
      }
    },
    onDisplayChange: createDisplayConfigHandler,
    onMissingDisplay: load,
    bindCapture: capture.bind,
    onAppReceived: delivery.received,
    getLoginID: () => directLock.loginID,
    getRecoveryDeadline: () => directLock.recoverBy,
    shielded: () => directLock.shielded,
    getInput: () => input,
    getTransfer: () => transfer,
    getOverlay: () => overlay,
  });
  overlay = initOverlay({
    getHost,
    getPrefs,
    getPanels: () => panels,
    getTransfer: () => transfer,
    session,
    reveal,
    load,
  });

  $('revealBar').onclick = (e) => {
    reveal();
    if (e?.detail > 0) restoreStageFocus($('revealBar'));
  };
  $('switchDirection').onclick = () => session.connect(true);
  $('keepDirection').onclick = () => overlay.showConnection(t('conn.kept'), true);
  $('reconnect').onclick = load;
  $('dataSaverButton').onclick = () => {
    if (overlay.hostUpdating || !display || !prefs) return;
    session.resetStartupRecovery();
    prefs.lan = false;
    prefs.dataSaver = true;
    prefs.fps = streamMode(prefs).fps;
    save();
    refreshBadges();
    session.connect();
  };
  $('fallbackH264Button').onclick = () => {
    if (overlay.hostUpdating || !display || !prefs) return;
    session.resetStartupRecovery();
    session.resetHevcAutoFallback();
    prefs.codec = 'H264';
    save();
    refreshBadges();
    session.connect();
  };
  $('addVirtualButton').onclick = async () => {
    const button = $('addVirtualButton');
    button.disabled = true;
    const generation = beginSelection();
    try {
      const created = await api('/api/displays', 'POST', viewerMatchTarget(host?.platform, { virtual: true }));
      await selectDisplay(created, true, generation);
    } catch (error) {
      if (!isSelectionCurrent(generation)) return;
      if (error.code === 'vdd-not-installed') overlay.showConnection(error.message, true);
      else overlay.showConnection(t('conn.failed'), true, { context: 'Add virtual display', error: error.detail || error.message || String(error) });
      button.hidden = false;
    } finally {
      button.disabled = false;
    }
  };
  toolbar.onpointerenter = () => clearTimeout(hideTimer);
  toolbar.onpointerleave = () => scheduleHide();
  toolbar.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !panel.open) {
      e.preventDefault();
      stage.focus({ preventScroll: true });
      collapse();
    }
  });
  stage.addEventListener('pointerdown', () => {
    if (!toolbar.classList.contains('collapsed') && !panel.open) collapse();
  });

  const zoom = touchViewer ? createZoom(stage, video) : createDesktopView(stage, video, $('desktopExtent'), () => (
    display && display.width > 0 ? display.pixelWidth / display.width : 1
  ));
  transfer = installTransfer({
    stage,
    zoom,
    getLoginID: () => directLock.loginID,
    getCurrent: () => viewGate.pending || directLock.shielded || getCurrent()?.waitingForScreen ? null : getCurrent(),
    getDisplay,
    getHostName: () => host?.name || 'host',
    restoreStageFocus,
  });
  input = installInput({
    zoom,
    touchViewer,
    stage,
    touchCursor: $('touchCursor'),
    softKeyboard: $('softKeyboard'),
    mode: () => (prefs?.touch === 'direct' ? 'direct' : 'mouse'),
    getHost,
    getSwapCtrlCmd, setSwapCtrlCmd,
    getDisplay,
    isKeyboardLocked: () => capture.status() === 'locked',
    runShortcut: action => {
      const { display: target, fullscreen, capture: toggle, release, keyboardPanel } = action;
      const combo = remoteCombo(action);
      if (fullscreen) $('full').click();
      else if (combo) input.keyCombo(...combo);
      else if (release) void capture.release(true).catch(err => transfer.showToast(err.message));
      else if (toggle) {
        if (isOsFullscreen()) transfer.showToast(t(client.nativeMessage), 4000);
        else void capture.toggle();
      } else if (keyboardPanel) $('keyboardButton').click();
      else if (target.id !== getDisplay()?.id) selectDisplay(target, true);
    },
    inputPaused: () => viewGate.pending || directLock.shielded || getCurrent()?.waitingForScreen || capture.inGap(),
    send: sendControl,
    cancelPending: () => getCurrent()?.sendInput.cancelPending?.(),
    onBeforePaste: transfer.syncClipboardBeforePaste,
    onRemoteClipboardAction: transfer.noteRemoteClipboardAction,
  });
  panels = installPanels({
    capture,
    isOsFullscreen,
    panel,
    toolbar,
    zoom,
    touchViewer,
    input,
    getHost,
    setHost: (next) => {
      host = next;
      $('viewerBindings')?.dispatchEvent(new Event('displaychange'));
      displaySwitcher?.refresh();
    },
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
    connect: session.connect,
    load,
    refreshBadges,
    refreshHud: overlay.refreshHud,
    subscribeRtcStats: overlay.subscribeRtcStats,
    getLatestRtcStats: overlay.getLatestRtcStats,
    scheduleHide,
    clearHideTimer: () => clearTimeout(hideTimer),
    disconnect() {
      const generation = beginSelection();
      session.setSuppressAutoReconnect(true);
      input.releaseAll();
      transfer.cancelTransfers?.();
      void capture.release(true).catch(() => {});
      session.stopSession({ deleteRemote: false });
      overlay.showConnection(t('shield.disconnecting'), true);
      return outcome => {
        if (isSelectionCurrent(generation) && !getCurrent() && !directLock.locked) {
          overlay.showConnection(t('shield.end.' + outcome), true);
        }
      };
    },
    onHostUpdate: overlay.receiveHostUpdate,
    onCodecChange: session.resetHevcAutoFallback,
    showToast: (msg, ms) => transfer.showToast(msg, ms),
    restoreStageFocus,
  });
  displaySwitcher = installDisplaySwitcher({
    toolbar,
    container: $('displaySwitcher'),
    items: $('displaySwitcherItems'),
    moreButton: $('displayMoreButton'),
    getHost,
    getDisplay,
    phoneViewer,
    onSelectDisplay: (nextDisplay) => selectDisplay(nextDisplay, true),
    onOpenPanel: (trigger) => panels.openDisplayPanel(trigger),
    onClosePanel: () => panels.closePanel(),
    restoreStageFocus,
    getMoreLabel: () => t('toolbar.displayTitle'),
  });
  const { refreshTouchMode } = installMobileUI({
    touchViewer,
    zoom,
    input,
    getHost,
    getPrefs,
    save,
    closePanel: panels.closePanel,
    restoreStageFocus,
  });

  window.addEventListener('popstate', load);
  window.addEventListener('pagehide', () => {
    beginSelection();
    session.retireOnPageHide();
  });
  window.addEventListener('pageshow', (event) => {
    if (event.persisted) load();
  });
  onLanguageChange(() => {
    if (display) {
      setLabel('displayButton', display.name);
      $('displayButton').title = t('toolbar.displayTitle');
    }
    displaySwitcher?.refresh();
    refreshBadges();
    if (prefs) refreshSound();
    refreshPin();
    const activeFS = Boolean(document.fullscreenElement);
    setLabel('full', activeFS ? t('toolbar.exitFullscreen') : t('toolbar.fullscreen'));
    if (panel.open) panels.closePanel();
  });
  load();
}
