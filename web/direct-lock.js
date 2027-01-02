// The host owns the idle clock. Only meaningful input can extend it.
// The local deadline also obscures the last frame if the channel goes away.
const VERIFY_MS = 12000;
const PROBE_MS = 5000;

// A retry can supersede a read, never an unlock or a logout. Identity checks
// below also discard late responses from transports that ignore cancellation.
function probeSignal(probe) {
  const timeout = AbortSignal.timeout(PROBE_MS);
  return AbortSignal.any?.([probe.signal, timeout]) ?? timeout;
}

// A recovery budget is relative to the request, never to when ICE noticed a failure.
export function retryDeadline(lease, at) {
  if (!(lease.recovery > 0)) return 0; // older hosts retain the legacy retry policy
  return at + Math.min(lease.seconds, lease.recovery) * 1000;
}

export function watchLease({ read, now = Date.now, warn, lock, cover = () => {}, accept = () => {} }) {
  let verifyBy = 0;
  let probe, deadline = 0, next = 0, warning = false, active = false;
  let login = null;
  const stop = () => {
    probe?.abort();
    probe = null;
    active = false;
    deadline = next = verifyBy = 0;
    login = null;
    cover(false);
    warn(0);
  };
  const expire = () => { stop(); lock(); };
  const overdue = at => at >= verifyBy || (deadline > 0 && at >= deadline);
  async function tick(force = false, replace = false) {
    if (!active) return;
    const at = now();
    const seconds = Math.ceil((deadline - at) / 1000);
    // A last-second input may have already extended the host deadline.
    // Shield the old frame while waiting for confirmation, even offline.
    if (overdue(at)) cover(true);
    warn(warning && seconds > 0 && seconds <= 30 ? seconds : 0);
    if ((probe && !replace) || (!force && at < next && (!deadline || seconds > 0))) return;
    probe?.abort();
    const request = probe = new AbortController();
    next = at + (deadline && seconds <= 32 ? 1000 : 5000);
    try {
      const lease = await read(probeSignal(request));
      if (request !== probe) return;
      if (!(lease.seconds > 0) || (login && login !== lease.id)) return expire();
      login = lease.id;
      verifyBy = at + VERIFY_MS;
      accept(lease, at);
      deadline = at + lease.seconds * 1000;
      cover(overdue(now()));
      warning = lease.warn === true;
      warn(warning && lease.seconds <= 30 ? lease.seconds : 0);
    } catch (error) {
      if (request !== probe) return;
      if ([401, 403].includes(error.status)) expire();
      else if (overdue(now())) cover(true, true);
    } finally {
      if (request === probe) probe = null;
    }
  }
  return {
    tick, stop,
    get overdue() { return active && overdue(now()); },
    start() { stop(); active = true; warning = false; verifyBy = now() + VERIFY_MS; return tick(true); },
  };
}

export function installLock({ api, t, shutdown, privacy, verified, reconnect, signIn, terminate, release = () => {} }) {
  const el = id => document.getElementById(id);
  const screen = el('lockedScreen'), guard = el('leaseGuard'), prompt = el('leaseWarning');
  const button = el('lockDirect'), logout = el('logoutDirect'), leave = el('lockLeave');
  const form = el('lockForm'), input = el('lockCode'), submit = el('lockSubmit');
  const retry = el('lockRetry'), check = el('lockReconnect'), reload = el('lockReload');
  const local = el('lockLocal');
  const hint = el('lockHint'), error = el('lockError');
  let recoverBy = 0, expiresAt = 0, timer, leaseTimer, loginID;
  let locked = false, pending = false, pauseTransfers = false, leaving = false, submitting = false;
  let ended = '', attempt, probe, probeStarted = 0, failures = 0, retryUntil = 0;
  let loginKind, logoutFailed = false;

  const watch = watchLease({
    read: signal => api('/api/session-lease', 'GET', undefined, { signal, loginID }),
    accept(lease, at) {
      loginID ??= lease.id;
      if (lease.id === loginID) loginKind = lease.kind;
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
    probe?.abort();
    probe = null;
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
  function showExitOptions() {
    // Never send a logout against an unknown or potentially rotated cookie.
    leave.hidden = leave.disabled = !loginID || awaitingRotation();
    local.hidden = !leave.hidden && !logoutFailed;
  }
  function unreachable(failure) {
    const now = Date.now();
    if (!failures) retryUntil = now + 30000;
    const delay = [1000, 2000, 4000, 8000][failures++] ?? 15000;
    input.value = '';
    if (!logoutFailed) error.textContent = '';
    form.hidden = retry.hidden = true;
    check.hidden = reload.hidden = false;
    showExitOptions();
    const reason = failure?.name === 'TimeoutError' ? 'lock.timeout' :
      failure?.status ? 'lock.http' : failure ? 'lock.offline' : 'lock.invalid';
    hint.textContent = now < retryUntil ? t('lock.recovering') : t(reason, { status: failure?.status });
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
    local.hidden = true;
    leave.hidden = leave.disabled = false;
    leave.textContent = t('lock.signIn');
    leave.focus();
  }
  function closeLock() {
    invalidate();
    resetRecovery();
    loginKind = loginID = attempt = undefined;
    recoverBy = expiresAt = 0;
    pending = locked = submitting = pauseTransfers = leaving = false;
    ended = input.value = error.textContent = '';
    local.hidden = true;
    logoutFailed = submit.disabled = leave.hidden = leave.disabled = false;
    leave.textContent = t('lock.logout');
    screen.close();
    document.body.classList.remove('direct-locked');
    window.__trInitialStatus = window.__trStatusFetch = null;
  }

  async function readState(request, manual) {
    try {
      return await api('/api/session-state', 'POST', {}, {
        loginID: awaitingRotation() ? undefined : loginID, signal: probeSignal(request),
      });
    } catch (error) {
      if (!manual || request !== probe || !loginID || attempt || !['fixed', 'temporary'].includes(loginKind) ||
          [401, 403, 429].includes(error.status)) throw error;
      // The bound lease endpoint can confirm a lock if the normal POST failed.
      // Never treat a live lease as proof that this tab performed an unlock.
      try {
        await api('/api/session-lease', 'GET', undefined, { loginID, signal: probeSignal(request) });
      } catch (leaseError) {
        if (leaseError.status === 401 && leaseError.code === 'direct-locked') {
          return { id: loginID, kind: loginKind, locked: true };
        }
        throw leaseError;
      }
      throw error;
    }
  }

  // Heartbeats never submit a credential or extend the host's idle deadline.
  async function inspect(manual = false) {
    if (!locked || ended || leaving || submitting) return;
    if (probe && !manual && Date.now() - probeStarted < PROBE_MS) return;
    invalidate();
    const request = probe = new AbortController();
    probeStarted = Date.now();
    if (manual) hint.textContent = t('lock.check');
    try {
      // Only the response to this unlock can have rotated the cookie. An unrelated
      // login in another tab must never inherit this page's pending transfers.
      const state = await readState(request, manual);
      if (request !== probe) return;
      if (!state?.id || typeof state.locked !== 'boolean') return unreachable();
      if (attempt && !state.locked && state.id !== attempt.prior && state.unlockAttempt === attempt.key &&
          (awaitingRotation() || state.id === loginID)) {
        loginID = state.id;
        showExitOptions();
        window.__trInitialStatus = window.__trStatusFetch = null;
        const status = await api('/api/status', 'GET', undefined, {
          loginID: state.id, signal: probeSignal(request),
        });
        if (request !== probe) return;
        if (status.directLoginID !== state.id) return finish('lock.ended');
        closeLock();
        void reconnect(status);
        return;
      }
      loginID ??= state.id;
      if (state.id !== loginID) return finish('lock.ended');
      loginKind = state.kind;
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
      showExitOptions();
      schedule(10000);
    } catch (e) {
      if (request !== probe) return;
      if (e.status === 401 || e.status === 403) finish();
      else unreachable(e);
    } finally {
      if (request === probe) probe = null;
    }
  }
  function show(manual = false) {
    if (locked) return;
    try { release(); } catch {} // A congested channel must never delay the local shield.
    pending = manual;
    locked = true;
    stop();
    showExitOptions();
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
    if (locked && !loginID) return;
    leaving = true;
    if (locked) {
      invalidate();
      check.disabled = leave.disabled = local.disabled = true;
      leave.textContent = t('lock.signingOut');
    }
    try {
      await api('/api/session-logout', 'POST', {}, { loginID, signal: AbortSignal.timeout(8000) });
      stop();
      terminate?.();
      if (locked) {
        closeLock();
        signIn();
        return;
      }
      shutdown();
      location.replace(location.pathname);
    } catch (e) {
      leaving = false;
      if (e.code === 'direct-ended') {
        if (!locked) show(true);
        return finish();
      }
      if (!locked) return window.alert(t('lock.logoutFailed'));
      logoutFailed = true;
      showExitOptions();
      error.textContent = t('lock.logoutFailed');
      if (!ended) schedule(10000);
    } finally {
      check.disabled = local.disabled = false;
      if (locked && (!ended || ended === 'lock.invite')) {
        leave.textContent = t(ended ? 'lock.signIn' : 'lock.logout');
      }
    }
  }
  local.onclick = () => {
    if (!locked || local.hidden || leaving || submitting || !window.confirm(t('lock.localConfirm'))) return;
    stop();
    terminate?.();
    closeLock();
    signIn(t('lock.localNotice'));
  };
  form.onsubmit = async event => {
    event.preventDefault();
    if (!locked || form.hidden || !loginID || ended || leaving || submitting || !input.value) return;
    invalidate();
    logoutFailed = false;
    local.hidden = true;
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
      if (!ended) showExitOptions();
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
  check.onclick = () => inspect(true);
  el('leaseRetry').onclick = () => watch.tick(true, true);
  reload.onclick = el('leaseReload').onclick = () => {
    if (window.confirm(t('lock.reloadWarning'))) location.replace(location.pathname);
  };
  document.addEventListener('visibilitychange', () => { if (!document.hidden) void wake(); });
  window.addEventListener('focus', () => {
    if (locked && !check.hidden) void inspect();
    else if (watch.overdue) void watch.tick();
  });
  window.addEventListener('online', wake);
  window.addEventListener('pageshow', wake);
  window.addEventListener('silkdesk:locked', () => show());
  return {
    get locked() { return locked; },
    get shielded() { return locked || guard.open; },
    get needsVerification() { return locked || guard.open || watch.overdue; },
    get loginID() { return loginID; },
    get recoverBy() { return recoverBy; },
    show,
    sync(enabled, expected) {
      if (locked) return;
      stop();
      loginKind = undefined;
      loginID = expected;
      recoverBy = expiresAt = 0;
      if (!enabled) return;
      button.hidden = logout.hidden = false;
      void watch.start();
      leaseTimer = setInterval(() => void watch.tick(), 1000);
    },
  };
}
