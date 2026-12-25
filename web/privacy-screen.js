import { t } from './i18n.js';

const VALID_MS = 5500;
let required = false;
// Direct logins retain their own intent on the Mac. Tailnet viewers have
// no login cookie, so carry the opt-in across this tab's reconnects only.
export function requiresCover(host) {
  if (host?.directLoginID) return false;
  try { return required || sessionStorage.getItem('silkdesk.cover') === '1'; }
  catch { return required; }
}

function remember(host, on) {
  if (host?.directLoginID) return;
  required = on;
  try {
    if (on) sessionStorage.setItem('silkdesk.cover', '1');
    else sessionStorage.removeItem('silkdesk.cover');
  } catch {}
}

export function disconnectOutcome(result, sessionID) {
  if (result?.ok !== true || result.session !== sessionID ||
      !['locked', 'shared', 'unconfirmed', 'ended'].includes(result.outcome)) return 'localOnly';
  return result.outcome;
}

export async function disconnectViewer(session, send, stop) {
  let response;
  try { response = Promise.resolve(send(session)).catch(() => null); } catch { response = null; }
  const finish = stop();
  finish?.(disconnectOutcome(await response, session.id));
}

// Success requires both the host's filter acknowledgement and full coverage.
// Treat stale, partial and future/unknown responses as unconfirmed.
export function privacyView(data) {
  const complete = data?.state === 'protected' && Number.isSafeInteger(data.total)
    && data.total > 0 && data.covered === data.total && !data.recovering
    && (data.desktops === undefined || (Array.isArray(data.desktops) && data.desktops.length === data.total
      && data.desktops.every(d => d?.verified === true && Number.isSafeInteger(d.id) && d.id > 0)
      && new Set(data.desktops.map(d => d.id)).size === data.total));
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

export function createPrivacyMonitor({ current, read, change, now = Date.now }) {
  let validUntil = 0, invalidations = 0;
  function invalidate() {
    ++invalidations;
    if (!sending) { ++seq; busy = false; }
    validUntil = 0;
    change(null, sending, true);
  }
  function expire() {
    if (validUntil && now() >= validUntil) {
      validUntil = 0;
      change(null, sending);
    }
  }
  let bound = null, seq = 0, busy = false, sending = false;
  function bind() {
    const next = current();
    if (bound !== next) {
      ++seq;
      validUntil = 0;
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
    const epoch = ++seq, revision = invalidations, started = now();
    if (write) validUntil = 0;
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
    if (revision !== invalidations || now() - started >= VALID_MS || now() < started) {
      change(null, false, true);
      // A push can overtake the acknowledgement of our own write. The
      // command result is still valid, its coverage snapshot is not.
      return write && result ? { acknowledged: true } : undefined;
    }
    validUntil = result ? started + VALID_MS : 0;
    change(result, false);
    return result;
  }
  return { bind, request, invalidate, expire };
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
    change(next, sending, invalidated = false) {
      if (next?.state === 'protected' && !next.automatic) remember(getHost(), true);
      if (next?.state === 'off') remember(getHost(), false);
      const lost = !invalidated && privacyView(data).complete && !sending && !privacyView(next).complete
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
      closePanel();
      await disconnectViewer(session, target => api('/api/sessions/' + encodeURIComponent(target.id) + '/privacy',
        'POST', { action }, { loginID: getHost()?.directLoginID, signal: AbortSignal.timeout(9000), keepalive: true }),
      () => {
        const finish = disconnect();
        monitor.bind();
        return finish;
      });
      return;
    }
    if (action === 'enable') remember(getHost(), true);
    const result = await monitor.request(action);
    if (current() !== session) return;
    if (result && action === 'disable') remember(getHost(), false);
    if (result?.acknowledged) tick();
    if (!result) showToast(t('shield.unknown'), 4500);
    else if (['enable', 'disable', 'lock'].includes(action)) setTimeout(tick, 550);
  }

  function render() {
    const view = privacyView(data);
    const screens = Array.isArray(data?.desktops) ? data.desktops : [];
    const count = screens.filter(d => d?.verified).length;
    const partial = view.state === 'covering' && count > 0 && count < data.total;
    const text = pending ? t('shield.pending') : data?.allowed === false ? t('shield.unavailable')
      : data?.recovering ? t('shield.recovering')
      : partial ? t('shield.partial', { count, total: data.total })
      : t('shield.' + view.state, { count: data?.covered, total: data?.total });
    button.hidden = !getHost()?.privacyScreen;
    const powerButton = document.getElementById('disconnectViewer');
    if (powerButton) {
      powerButton.hidden = button.hidden;
      powerButton.disabled = !current() || Boolean(pending);
    }
    button.disabled = !current();
    button.dataset.state = data?.recovering ? 'recovering' : partial ? 'partial' : view.state;
    button.title = text;
    button.setAttribute('aria-label', text);
    button.querySelector('span').textContent = view.complete ? data.covered + '/' + data.total : '';
    if (!controls || !controls.status.isConnected) return;
    const { status, details, toggle, hint, audio, lock, end } = controls;
    details.hidden = !screens.length || !['covering', 'protected'].includes(view.state);
    details.textContent = screens.filter(Boolean).map(d => {
      const size = d.width + '×' + d.height + (d.scale > 0 ? ' @' + d.scale + '×' : '');
      return (d.verified ? '✓ ' : '… ') + (d.primary ? t('shield.primary') : t('shield.screen')) + ' ' + d.id + ' · ' + size;
    }).join('\n');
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
      : data?.muteWarning ? t('shield.muteWarning')
      : data?.sole === false ? t('shield.shared') : data?.automatic ? t('shield.auto') : t('shield.info');
  }

  function tick() {
    monitor.bind();
    render();
    if (!document.hidden && current()) void monitor.request();
  }

  // Use the same confirmed, session-scoped disconnect as the privacy panel.
  const endViewer = document.getElementById('disconnectViewer');
  if (endViewer) endViewer.onclick = () => run('disconnect');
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
      details: add('small'),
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
  function recheck() {
    monitor.invalidate();
    tick();
  }
  document.addEventListener('visibilitychange', recheck);
  for (const type of ['online', 'offline', 'pageshow', 'silkdesk:privacy']) window.addEventListener(type, recheck);
  window.addEventListener('pagehide', monitor.invalidate);
  window.addEventListener('silkdesk:retired', monitor.invalidate);
  window.setInterval(monitor.expire, 250);
  window.setInterval(tick, 2500);
  tick();
  function $(id) { return document.getElementById(id); }
}
