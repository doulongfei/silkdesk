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
      if (id !== generation) return;
      if ([401, 403].includes(error.status)) expire();
      else if (now() >= verifyBy || (deadline && now() >= deadline)) cover(true, true);
    } finally {
      if (id === generation) busy = false;
    }
  }
  return { tick, stop, start() { stop(); active = true; warning = false; verifyBy = now() + VERIFY_MS; return tick(true); } };
}

export function installLock({ api, t, shutdown, privacy, verified, reconnect, signIn, terminate, release = () => {} }) {
  const el = id => document.getElementById(id);
  const screen = el('lockedScreen'), guard = el('leaseGuard'), prompt = el('leaseWarning');
  const button = el('lockDirect'), logout = el('logoutDirect'), leave = el('lockLeave');
  const form = el('lockForm'), input = el('lockCode'), submit = el('lockSubmit');
  const retry = el('lockRetry'), check = el('lockReconnect'), reload = el('lockReload');
  const hint = el('lockHint'), error = el('lockError');
  let recoverBy = 0, expiresAt = 0, timer, leaseTimer, loginID;
  let locked = false, pending = false, pauseTransfers = false, leaving = false, submitting = false;
  let ended = '', attempt, inspecting = false, generation = 0, failures = 0, retryUntil = 0;

  const watch = watchLease({
    read: () => api('/api/session-lease', 'GET', undefined, { signal: AbortSignal.timeout(5000), loginID }),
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
    cover(on, offline = false) {
      if (on && (!guard.open || offline)) el('leaseHint').textContent = t(offline ? 'lock.offline' : 'lock.check');
      if (on === guard.open) return;
      privacy(on);
      if (on) guard.showModal();
      if (!on && guard.open) guard.close();
    },
    lock: () => show(),
  });

  // A submit, logout or new lock invalidates even a late rejection from an older probe.
  function invalidate() {
    clearTimeout(timer);
    inspecting = check.disabled = false;
    return ++generation;
  }
  function stop() { invalidate(); clearInterval(leaseTimer); watch.stop(); button.hidden = logout.hidden = true; }
  function schedule(delay) {
    clearTimeout(timer);
    timer = setTimeout(inspect, delay);
  }
  function resetRecovery() {
    failures = retryUntil = 0;
    check.hidden = reload.hidden = true;
  }
  function awaitingRotation() { return !!attempt && attempt.prior === loginID; }
  function unreachable() {
    const now = Date.now();
    if (!failures) retryUntil = now + 30000;
    const delay = [1000, 2000, 4000, 8000][failures++] ?? 15000;
    input.value = error.textContent = '';
    form.hidden = retry.hidden = true;
    check.hidden = reload.hidden = false;
    leave.disabled = !loginID || awaitingRotation();
    hint.textContent = t(now < retryUntil ? 'lock.recovering' : 'lock.offline');
    schedule(now < retryUntil ? Math.min(delay, retryUntil - now) : 15000);
  }
  function finish(message = expiresAt && Date.now() >= expiresAt ? 'lock.expired' : 'lock.ended') {
    invalidate();
    resetRecovery();
    ended = message;
    attempt = undefined;
    terminate?.();
    input.value = error.textContent = '';
    form.hidden = retry.hidden = true;
    hint.textContent = t(message);
    leave.disabled = false;
    leave.textContent = t('lock.signIn');
    leave.focus();
  }
  function closeLock() {
    invalidate();
    resetRecovery();
    loginID = attempt = undefined;
    recoverBy = expiresAt = 0;
    pending = locked = submitting = pauseTransfers = leaving = false;
    ended = input.value = error.textContent = '';
    submit.disabled = leave.disabled = false;
    leave.textContent = t('lock.logout');
    screen.close();
    document.body.classList.remove('direct-locked');
    window.__trInitialStatus = window.__trStatusFetch = null;
  }

  // Heartbeats never submit a credential or extend the host's idle deadline.
  async function inspect() {
    if (!locked || ended || leaving || inspecting || submitting) return;
    const generationAtStart = generation;
    inspecting = check.disabled = true;
    clearTimeout(timer);
    try {
      // Only the response to this unlock can have rotated the cookie. An unrelated
      // login in another tab must never inherit this page's pending transfers.
      const state = await api('/api/session-state', 'POST', {}, {
        loginID: awaitingRotation() ? undefined : loginID, signal: AbortSignal.timeout(5000),
      });
      if (generationAtStart !== generation) return;
      if (!state?.id || typeof state.locked !== 'boolean') return unreachable();
      if (attempt && !state.locked && state.id !== attempt.prior && state.unlockAttempt === attempt.key &&
          (awaitingRotation() || state.id === loginID)) {
        loginID = state.id;
        leave.disabled = false;
        window.__trInitialStatus = window.__trStatusFetch = null;
        const status = await api('/api/status', 'GET', undefined, {
          loginID: state.id, signal: AbortSignal.timeout(5000),
        });
        if (generationAtStart !== generation) return;
        if (status.directLoginID !== state.id) return finish('lock.ended');
        closeLock();
        void reconnect(status);
        return;
      }
      loginID ??= state.id;
      leave.disabled = false;
      if (state.id !== loginID) return finish('lock.ended');
      const focus = form.hidden;
      resetRecovery();
      if (pending && !state.locked) {
        hint.textContent = t('lock.unconfirmed');
        retry.hidden = false;
      } else {
        if (!state.locked) return finish('lock.ended');
        if (state.kind === 'invitation') return finish('lock.invite');
        pending = form.hidden = false;
        retry.hidden = true;
        hint.textContent = t(state.kind === 'temporary' ? 'lock.temp' : 'lock.hint');
        if (attempt) error.textContent = t('lock.again');
        attempt = undefined;
        if (focus) input.focus();
      }
      schedule(10000);
    } catch (e) {
      if (generationAtStart !== generation) return;
      if (e.status === 401 || e.status === 403) finish();
      else unreachable();
    } finally {
      if (generationAtStart === generation) inspecting = check.disabled = false;
    }
  }
  function show(manual = false) {
    if (locked) return;
    try { release(); } catch {} // A congested channel must never delay the local shield.
    pending = manual;
    locked = true;
    stop();
    document.body.classList.add('direct-locked');
    screen.showModal();
    shutdown(manual && pauseTransfers);
    form.hidden = retry.hidden = true;
    hint.textContent = t('lock.check');
    if (!manual) void inspect();
  }
  async function requestLock() {
    if (submitting || ended || leaving) return;
    if (!locked) show(true);
    if (!pending) return;
    invalidate();
    submitting = retry.hidden = leave.disabled = true;
    hint.textContent = t('lock.check');
    try {
      await api('/api/session-lock' + (pauseTransfers ? '?pauseTransfers=1' : ''), 'POST', {}, { loginID, signal: AbortSignal.timeout(5000) });
    } catch (e) {
      if (e.code === 'direct-ended') finish();
    } finally { submitting = leave.disabled = false; }
    await inspect();
  }
  async function signOut() {
    if (leaving || submitting || awaitingRotation()) return;
    if (ended && ended !== 'lock.invite') {
      const message = t(ended);
      closeLock();
      signIn(message);
      return;
    }
    if (!locked && !window.confirm(t('lock.endConfirm'))) return;
    leaving = true;
    if (locked) invalidate();
    try {
      await api('/api/session-logout', 'POST', {}, { loginID, signal: AbortSignal.timeout(8000) });
      stop();
      terminate?.();
      if (!locked) shutdown();
      location.replace(location.pathname);
    } catch (e) {
      leaving = false;
      if (e.code === 'direct-ended') {
        if (!locked) show(true);
        return finish();
      }
      if (!locked) return window.alert(t('lock.logoutFailed'));
      error.textContent = t('lock.logoutFailed');
      if (!ended) schedule(10000);
    }
  }
  form.onsubmit = async event => {
    event.preventDefault();
    if (!locked || form.hidden || !loginID || ended || leaving || submitting || !input.value) return;
    invalidate();
    submitting = submit.disabled = leave.disabled = true;
    error.textContent = '';
    const token = input.value;
    input.value = '';
    const key = Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('');
    attempt = { key, prior: loginID };
    try {
      await api('/api/auth', 'POST', { token, unlock: true, unlockAttempt: key },
        { loginID, signal: AbortSignal.timeout(12000) });
    } catch (e) {
      if (e.code === 'direct-ended' || e.status === 403 ||
          (e.status === 401 && e.code !== 'direct-wrong')) return finish();
      if (e.status && e.status < 500 && e.status !== 408) {
        attempt = undefined;
        error.textContent = e.status === 429 ? t('lock.rate') : e.status === 401 ? t('lock.wrong') : e.message;
        input.focus();
        schedule(10000);
        return;
      }
      // A timeout or lost response can still rotate the cookie. Check status only.
    } finally {
      submitting = submit.disabled = false;
      leave.disabled = awaitingRotation();
    }
    form.hidden = true;
    hint.textContent = t('lock.check');
    await inspect();
  };
  const wake = () => locked ? inspect() : watch.tick(true);
  screen.oncancel = guard.oncancel = event => event.preventDefault();
  button.onclick = () => { pauseTransfers = false; return requestLock(); };
  const pause = el('lockPause');
  if (pause) pause.onclick = () => { pauseTransfers = true; return requestLock(); };
  retry.onclick = requestLock;
  logout.onclick = leave.onclick = signOut;
  check.onclick = el('leaseRetry').onclick = wake;
  reload.onclick = el('leaseReload').onclick = () => {
    if (window.confirm(t('lock.reloadWarning'))) location.replace(location.pathname);
  };
  // After tab suspension, cover an overdue lease before keyboard capture's
  // focus/visibility listeners can request permission on the stale session.
  document.addEventListener('visibilitychange', () => { if (!document.hidden) void wake(); }, true);
  window.addEventListener('focus', event => {
    if (event.target === window && !locked) void watch.tick();
  }, true);
  window.addEventListener('online', wake);
  window.addEventListener('pageshow', wake);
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
      leaseTimer = setInterval(() => void watch.tick(), 1000);
    },
  };
}
