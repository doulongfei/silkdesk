import { t } from './i18n.js';

// Success requires both the host's filter acknowledgement and full coverage.
// Treat stale, partial and future/unknown responses as unconfirmed.
export function privacyView(data) {
  const complete = data?.state === 'protected' && Number.isSafeInteger(data.total)
    && data.total > 0 && data.covered === data.total;
  const state = complete ? 'protected'
    : ['off', 'covering', 'systemLocked', 'ending', 'locking', 'failed', 'lockFailed'].includes(data?.state) ? data.state : 'unknown';
  const permitted = data?.allowed === true;
  const sole = data?.sole === true;
  const removable = !data?.automatic && sole && ['protected', 'failed'].includes(state);
  const ready = state === 'off' || complete;
  return {
    state, complete,
    toggle: permitted && (state === 'off' || (state === 'failed' && data?.automatic) || removable) ? (state === 'off' || (state === 'failed' && data?.automatic) ? 'enable' : 'disable') : null,
    canLock: permitted && ready && sole && data.systemLock !== 'pending',
    audio: permitted && ready && sole && (data.managedMute || (data.muteAvailable && !data.muted))
      ? (data.managedMute ? 'restore' : 'mute') : null,
  };
}

export function createPrivacyMonitor({ current, read, change }) {
  let bound = null, seq = 0, busy = false, sending = false;
  function bind() {
    const next = current();
    if (bound !== next) {
      ++seq;
      bound = next;
      busy = sending = false;
      change(null, false);
    }
    return bound;
  }
  async function request(action = 'state') {
    const previous = bound;
    const session = bind();
    const write = action !== 'state';
    if (!session || sending || (!write && busy) || (write && session !== previous)) return;
    const epoch = ++seq;
    busy = true;
    sending = write;
    if (write) change(null, true);
    let result;
    try {
      result = await read(session, action);
    } catch {
      result = null;
    }
    if (epoch !== seq) return;
    busy = sending = false;
    if (session !== current()) { bind(); return; }
    change(result, false);
    return result;
  }
  return { bind, request };
}

export function installPrivacy({ button, openPanel, closePanel, content, getHost, getCurrent, api, showToast, disconnect }) {
  let data, pending, controls;
  function current() {
    const session = getCurrent();
    return getHost()?.privacyScreen && session?.id && session.pc?.connectionState === 'connected' ? session : null;
  }
  const monitor = createPrivacyMonitor({
    current,
    read: (session, action) => api('/api/sessions/' + encodeURIComponent(session.id) + '/privacy', 'POST', { action },
      { loginID: getHost()?.directLoginID, signal: AbortSignal.timeout(4500) }),
    change(next, sending) {
      const lost = privacyView(data).complete && !sending && !privacyView(next).complete
        && next?.state !== 'systemLocked';
      data = next;
      pending = sending;
      render();
      if (lost && current()) showToast(t('shield.unknown'), 5000);
    },
  });

  async function run(action) {
    const session = current();
    if (!session || !action || pending) return;
    if (['disable', 'disconnect'].includes(action) && !window.confirm(t('shield.confirm.' + action))) return;
    // Retire this viewer synchronously. The peer may close before HTTP returns,
    // and a lost response must never trigger an automatic reconnection.
    if (action === 'disconnect') {
      const result = monitor.request(action);
      closePanel();
      disconnect();
      monitor.bind();
      await result;
      return;
    }
    const result = await monitor.request(action);
    if (current() !== session) return;
    if (!result) showToast(t('shield.unknown'), 4500);
    else if (['enable', 'disable', 'lock'].includes(action)) setTimeout(tick, 550);
  }

  function render() {
    const view = privacyView(data);
    const text = pending ? t('shield.pending') : data?.allowed === false ? t('shield.unavailable')
      : t('shield.' + view.state, { count: data?.covered, total: data?.total });
    button.hidden = !getHost()?.privacyScreen;
    button.disabled = !current();
    button.dataset.state = view.state;
    button.title = text;
    button.setAttribute('aria-label', text);
    button.querySelector('span').textContent = view.complete ? data.covered + '/' + data.total : '';
    if (!controls || !controls.status.isConnected) return;
    const { status, toggle, hint, audio, lock, end } = controls;
    status.textContent = text;
    status.dataset.state = view.state;
    toggle.textContent = t(view.toggle === 'enable' || view.state === 'off' || !data ? 'shield.enable' : 'shield.disable');
    toggle.disabled = !view.toggle;
    audio.textContent = t(data?.managedMute ? 'shield.restore' : data?.muted ? 'shield.muted' : 'shield.mute');
    audio.disabled = !view.audio;
    lock.textContent = t(data?.systemLock === 'pending' ? 'shield.pending' : 'shield.macLock');
    lock.disabled = !view.canLock;
    end.disabled = pending || !current();
    hint.textContent = data?.systemLock === 'unconfirmed' ? t('shield.lockFailed')
      : data?.sole === false ? t('shield.shared') : data?.automatic ? t('shield.auto') : t('shield.info');
  }

  function tick() {
    monitor.bind();
    render();
    if (!document.hidden && current()) void monitor.request();
  }

  button.onclick = () => {
    if (!openPanel(t('shield.title'), button, 'privacy')) return;
    const add = (tag, key, fn) => {
      const n = document.createElement(tag);
      if (key) n.textContent = t(key);
      if (fn) { n.type = 'button'; n.onclick = fn; }
      content.append(n);
      return n;
    };
    add('strong', 'shield.title');
    controls = {
      status: add('div'),
      toggle: add('button', null, () => run(privacyView(data).toggle)),
      audio: add('button', null, () => run(privacyView(data).audio)),
      lock: add('button', null, () => run('lock')),
      hint: add('small'),
      end: add('button', 'shield.disconnect', () => run('disconnect')),
    };
    controls.status.setAttribute('role', 'status');
    if (!$('lockDirect').hidden) {
      const lockSession = add('button', 'lock.now', () => { closePanel(); $('lockDirect').click(); });
      controls.lock.before(lockSession);
    }
    tick();
  };
  document.addEventListener('visibilitychange', tick);
  window.addEventListener('online', tick);
  window.addEventListener('offline', () => {
    // A LAN can still reach the Mac when Internet connectivity is absent.
    data = null;
    tick();
  });
  window.setInterval(tick, 2500);
  tick();
  function $(id) { return document.getElementById(id); }
}
