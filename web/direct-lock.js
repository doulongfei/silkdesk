// The host owns the idle clock. Only meaningful input can extend it.
// The local deadline also obscures the last frame if the channel goes away.
const VERIFY_MS = 12000;

// A recovery budget is relative to the request, never to when ICE noticed a failure.
export function retryDeadline(lease, at) {
  if (!(lease.recovery > 0)) return 0; // older hosts retain the legacy retry policy
  return at + Math.min(lease.seconds, lease.recovery) * 1000;
}

export function watchLease({ read, now = Date.now, warn, lock, cover = () => {}, accept = () => {} }) {
  let verifyBy = 0;
  let generation = 0, deadline = 0, next = 0, busy = false, warning = false, active = false;
  let login = null;
  const stop = () => {
    generation++;
    busy = active = false;
    deadline = next = verifyBy = 0;
    login = null;
    cover(false);
    warn(0);
  };
  const expire = () => { stop(); lock(); };
  async function tick(force = false) {
    if (!active) return;
    const at = now();
    const seconds = Math.ceil((deadline - at) / 1000);
    // A last-second input may have already extended the host deadline.
    // Shield the old frame while waiting for confirmation, even offline.
    if (at >= verifyBy || (deadline && seconds <= 0)) cover(true);
    warn(warning && seconds > 0 && seconds <= 30 ? seconds : 0);
    if (busy || (!force && at < next && (!deadline || seconds > 0))) return;
    busy = true;
    const id = generation;
    next = at + (deadline && seconds <= 32 ? 1000 : 5000);
    try {
      const lease = await read();
      if (id !== generation) return;
      if (!(lease.seconds > 0) || (login && login !== lease.id)) return expire();
      login = lease.id;
      verifyBy = at + VERIFY_MS;
      accept(lease, at);
      deadline = at + lease.seconds * 1000;
      cover(Math.min(deadline, verifyBy) <= now());
      warning = lease.warn === true;
      warn(warning && lease.seconds <= 30 ? lease.seconds : 0);
    } catch (error) {
      if (id === generation && [401, 403].includes(error.status)) expire();
    } finally {
      if (id === generation) busy = false;
    }
  }
  return { tick, stop, start() { stop(); active = true; warning = false; verifyBy = now() + VERIFY_MS; return tick(true); } };
}

export function installLock({ api, t, shutdown, privacy, verified, reconnect, terminate, release = () => {} }) {
  let recoverBy = 0, expiresAt = 0;
  const el = id => document.getElementById(id);
  const screen = el('lockedScreen'), prompt = el('leaseWarning'), button = el('lockDirect');
  const guard = el('leaseGuard');
  guard.oncancel = event => event.preventDefault();
  const logout = el('logoutDirect'), leave = el('lockLeave'), form = el('lockForm');
  const retry = el('lockRetry');
  let pending = false, submitting = false, unlocking = false;
  let loginID, invitation = false, locked = false, timer, ended = false, leaving = false, inspecting = false;
  // The lock heartbeat never authorizes control, clipboard or new transfers.
  let pauseTransfers = false;
  // This heartbeat is distinct from input and never extends the idle deadline.
  function finish(message) {
    clearInterval(timer);
    ended = retry.hidden = true;
    terminate?.();
    form.hidden = true;
    el('lockHint').textContent = t(message);
    leave.textContent = t('lock.signIn');
    leave.focus();
  }
  async function inspect() {
    if (!locked || ended || leaving || inspecting || submitting || unlocking) return;
    inspecting = true;
    try {
      const state = await api('/api/session-state', 'POST', {}, { loginID, signal: AbortSignal.timeout(4500) });
      if (!locked || ended || leaving || submitting || unlocking) return;
      if (pending && !state.locked && state.id === loginID) return;
      loginID ??= state.id;
      if (!state.locked || state.id !== loginID) { finish('lock.ended'); return; }
      if (pending) {
        pending = form.hidden = false;
        retry.hidden = true;
        el('lockCode').focus();
      }
      if (state.kind === 'invitation') { invitation = true; finish('lock.invite'); return; }
      el('lockHint').textContent = t(state.kind === 'temporary' ? 'lock.temp' : 'lock.hint');
    } catch (e) {
      if (locked && !unlocking && (e.status === 401 || e.status === 403)) finish(expiresAt && Date.now() >= expiresAt ? 'lock.expired' : 'lock.ended');
    } finally { inspecting = false; }
  }
  async function signOut() {
    if (ended && !invitation) { location.replace(location.pathname); return; }
    if (leaving || (!locked && !window.confirm(t('lock.endConfirm')))) return;
    leaving = true;
    try {
      await api('/api/session-logout', 'POST', {}, { loginID, signal: AbortSignal.timeout(8000) });
      clearInterval(timer);
      terminate?.();
      if (!locked) shutdown();
      location.replace(location.pathname);
    } catch (e) {
      leaving = false;
      if (e.code === 'direct-ended') { location.replace(location.pathname); return; }
      if (locked) el('lockError').textContent = t('lock.logoutFailed');
      else window.alert(t('lock.logoutFailed'));
    }
  }
  logout.onclick = signOut;
  const watch = watchLease({
    read: async () => {
      const lease = await api('/api/session-lease', 'GET', undefined, { signal: AbortSignal.timeout(4500), loginID });
      return lease;
    },
    accept(lease, at) {
      loginID ??= lease.id;
      recoverBy = retryDeadline(lease, at);
      expiresAt = lease.absolute > 0 ? at + lease.absolute * 1000 : 0;
      queueMicrotask(() => { if (!locked && !guard.open && lease.id === loginID) verified(); });
    },
    warn(seconds) {
      prompt.hidden = !seconds;
      if (seconds) prompt.textContent = t('lock.warn', { seconds });
    },
    cover(on) {
      if (on === guard.open) return;
      privacy(on);
      if (on) guard.showModal();
      if (!on && guard.open) guard.close();
    },
    lock: () => show(),
  });
  function stop() { clearInterval(timer); watch.stop(); button.hidden = logout.hidden = true; }
  function show(manual = false) {
    if (locked) return;
    try { release(); } catch {} // A congested channel must never delay the local shield.
    pending = manual;
    locked = true;
    stop();
    document.body.classList.add('direct-locked');
    screen.showModal();
    shutdown(manual && pauseTransfers);
    form.hidden = manual;
    if (!manual) el('lockCode').focus();
    timer = setInterval(inspect, 10000);
    if (!manual) void inspect();
  }
  async function requestLock() {
    if (submitting || ended || leaving) return;
    if (!locked) show(true);
    if (!pending) return;
    submitting = retry.hidden = true;
    el('lockHint').textContent = t('lock.check');
    try {
      await api('/api/session-lock' + (pauseTransfers ? '?pauseTransfers=1' : ''), 'POST', {}, { loginID, signal: AbortSignal.timeout(5000) });
    } catch (error) {
      if (error.code === 'direct-ended') finish('lock.ended');
    } finally { submitting = false; }
    await inspect();
    if (pending && !ended && !leaving) {
      el('lockHint').textContent = t('lock.unconfirmed');
      retry.hidden = false;
    }
  }
  button.onclick = () => { pauseTransfers = false; return requestLock(); };
  const pause = el('lockPause');
  if (pause) pause.onclick = () => { pauseTransfers = true; return requestLock(); };
  retry.onclick = requestLock;
  function restored() {
    if (leaving || ended || !locked) return;
    clearInterval(timer);
    loginID = undefined;
    recoverBy = expiresAt = 0;
    pending = locked = unlocking = submitting = pauseTransfers = false;
    el('lockError').textContent = '';
    el('lockSubmit').disabled = false;
    screen.close();
    document.body.classList.remove('direct-locked');
    window.__trInitialStatus = window.__trStatusFetch = null;
    // load() requests a fresh login and lease. It never recreates the
    // viewer or discards a File / FileSystemWritableFileStream.
    void reconnect();
  }
  screen.oncancel = event => event.preventDefault();
  leave.onclick = signOut;
  el('lockForm').onsubmit = async event => {
    event.preventDefault();
    const input = el('lockCode'), submit = el('lockSubmit');
    if (pending || ended || leaving || !input.value || submit.disabled) return;
    unlocking = submit.disabled = true;
    try {
      await api('/api/auth', 'POST', { token: input.value, unlock: true }, { loginID, signal: AbortSignal.timeout(8000) });
      input.value = '';
      restored();
    } catch (error) {
      input.value = '';
      if (error.code === 'direct-ended') { finish('lock.ended'); return; }
      if (!error.status) {
        // A lost response can still rotate the cookie. Never repeat an unlock automatically.
        try {
          const state = await api('/api/session-state', 'POST', {}, { signal: AbortSignal.timeout(4500) });
          if (!state.locked && state.id && state.id !== loginID) { restored(); return; }
        } catch {}
      }
      el('lockError').textContent = error.status === 429 ? t('lock.rate') : error.message;
      input.focus();
      unlocking = submit.disabled = false;
    }
  };
  document.addEventListener('visibilitychange', () => { if (!document.hidden) { if (locked) void inspect(); else void watch.tick(true); } });
  window.addEventListener('online', () => { if (locked) void inspect(); else void watch.tick(true); });
  window.addEventListener('pageshow', () => void watch.tick(true));
  window.addEventListener('silkdesk:locked', () => show());
  return {
    get locked() { return locked; },
    get shielded() { return locked || guard.open; },
    get loginID() { return loginID; },
    get recoverBy() { return recoverBy; },
    show,
    sync(enabled, expected) {
      if (locked) return;
      stop();
      loginID = expected;
      recoverBy = expiresAt = 0;
      if (!enabled) return;
      button.hidden = logout.hidden = false;
      void watch.start();
      timer = setInterval(() => void watch.tick(), 1000);
    },
  };
}
