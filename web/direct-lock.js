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

export function installLock({ api, t, shutdown, privacy, verified }) {
  let recoverBy = 0, expiresAt = 0;
  const el = id => document.getElementById(id);
  const screen = el('lockedScreen'), prompt = el('leaseWarning'), button = el('lockDirect');
  const guard = el('leaseGuard');
  guard.oncancel = event => event.preventDefault();
  const logout = el('logoutDirect'), leave = el('lockLeave'), form = el('lockForm');
  let loginID, invitation = false, locked = false, timer, ended = false, leaving = false, inspecting = false;
  // A locked cookie can query its own state but cannot access media or files.
  // This heartbeat is distinct from input and never extends the idle deadline.
  function finish(message) {
    clearInterval(timer);
    ended = true;
    form.hidden = true;
    el('lockHint').textContent = t(message);
    leave.textContent = t('lock.signIn');
    leave.focus();
  }
  async function inspect() {
    if (!locked || ended || leaving || inspecting) return;
    inspecting = true;
    try {
      const state = await api('/api/session-state', 'POST', {}, { loginID, signal: AbortSignal.timeout(4500) });
      if (ended || leaving) return;
      loginID ??= state.id;
      if (!state.locked || state.id !== loginID) { finish('lock.ended'); return; }
      if (state.kind === 'invitation') { invitation = true; finish('lock.invite'); return; }
      el('lockHint').textContent = t(state.kind === 'temporary' ? 'lock.temp' : 'lock.hint');
    } catch (e) {
      if (e.status === 401 || e.status === 403) finish(expiresAt && Date.now() >= expiresAt ? 'lock.expired' : 'lock.ended');
    } finally { inspecting = false; }
  }
  async function signOut() {
    if (ended && !invitation) { location.replace(location.pathname); return; }
    if (leaving || (!locked && !window.confirm(t('lock.endConfirm')))) return;
    leaving = true;
    try {
      await api('/api/session-logout', 'POST', {}, { loginID, signal: AbortSignal.timeout(8000) });
      clearInterval(timer);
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
  function show() {
    if (locked) return;
    locked = true;
    stop();
    document.body.classList.add('direct-locked');
    screen.showModal();
    shutdown();
    el('lockCode').focus();
    timer = setInterval(inspect, 10000);
    void inspect();
  }
  button.onclick = async () => {
    button.disabled = true;
    try {
      await api('/api/session-lock', 'POST', {}, { loginID });
      show();
    } catch (e) {
      if (e.status === 401) show();
      else { button.disabled = false; prompt.hidden = false; prompt.textContent = t('lock.failed'); }
    }
  };
  screen.oncancel = event => event.preventDefault();
  leave.onclick = signOut;
  el('lockForm').onsubmit = async event => {
    event.preventDefault();
    const input = el('lockCode'), submit = el('lockSubmit');
    if (ended || leaving || !input.value || submit.disabled) return;
    submit.disabled = true;
    try {
      await api('/api/auth', 'POST', { token: input.value, unlock: true }, { loginID });
      input.value = '';
      location.reload();
    } catch (error) {
      input.value = '';
      if (error.code === 'direct-ended') { finish('lock.ended'); return; }
      el('lockError').textContent = error.status === 429 ? t('lock.rate') : error.message;
      input.focus();
      submit.disabled = false;
    }
  };
  document.addEventListener('visibilitychange', () => { if (!document.hidden) { if (locked) void inspect(); else void watch.tick(true); } });
  window.addEventListener('online', () => { if (locked) void inspect(); else void watch.tick(true); });
  window.addEventListener('pageshow', () => void watch.tick(true));
  window.addEventListener('tailremote:locked', show);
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
