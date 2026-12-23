// The host owns the idle clock. Only meaningful input can extend it.
// The local deadline also obscures the last frame if the channel goes away.
export function watchLease({ read, now = Date.now, warn, lock }) {
  let generation = 0, deadline = 0, next = 0, busy = false, warning = false, active = false;
  const stop = () => { generation++; busy = active = false; deadline = next = 0; warn(0); };
  const expire = () => { stop(); lock(); };
  async function tick(force = false) {
    if (!active) return;
    const at = now();
    const seconds = Math.ceil((deadline - at) / 1000);
    if (deadline && seconds <= 0) return expire();
    warn(warning && seconds > 0 && seconds <= 30 ? seconds : 0);
    if (busy || (!force && at < next)) return;
    busy = true;
    const id = generation;
    next = at + (deadline && seconds <= 32 ? 1000 : 5000);
    try {
      const lease = await read();
      if (id !== generation) return;
      if (!(lease.seconds > 0)) return expire();
      deadline = at + lease.seconds * 1000;
      warning = lease.warn === true;
      warn(warning && lease.seconds <= 30 ? lease.seconds : 0);
    } catch (error) {
      if (id === generation && [401, 403, 429].includes(error.status)) expire();
    } finally {
      if (id === generation) busy = false;
    }
  }
  return { tick, stop, start() { stop(); active = true; warning = false; return tick(true); } };
}

export function installLock({ api, t, shutdown }) {
  const el = id => document.getElementById(id);
  const screen = el('lockedScreen'), prompt = el('leaseWarning'), button = el('lockDirect');
  let locked = false, timer;
  const watch = watchLease({
    read: () => api('/api/session-lease', 'GET', undefined, { signal: AbortSignal.timeout(4500) }),
    warn(seconds) {
      prompt.hidden = !seconds;
      if (seconds) prompt.textContent = t('lock.warn', { seconds });
    },
    lock: () => show(),
  });
  function stop() { clearInterval(timer); watch.stop(); button.hidden = true; }
  function show() {
    if (locked) return;
    locked = true;
    stop();
    document.body.classList.add('direct-locked');
    shutdown();
    screen.showModal();
    el('lockCode').focus();
  }
  button.onclick = async () => {
    button.disabled = true;
    try {
      await api('/api/session-lock', 'POST', {});
      show();
    } catch (e) {
      if (e.status === 401) show();
      else { button.disabled = false; prompt.hidden = false; prompt.textContent = t('lock.failed'); }
    }
  };
  screen.oncancel = event => event.preventDefault();
  el('lockLeave').onclick = () => location.replace('about:blank');
  el('lockForm').onsubmit = async event => {
    event.preventDefault();
    const input = el('lockCode'), submit = el('lockSubmit');
    if (!input.value || submit.disabled) return;
    submit.disabled = true;
    try {
      await api('/api/auth', 'POST', { token: input.value });
      input.value = '';
      location.reload();
    } catch (error) {
      input.value = '';
      el('lockError').textContent = error.status === 429 ? t('lock.rate') : error.message;
      input.focus();
      submit.disabled = false;
    }
  };
  document.addEventListener('visibilitychange', () => { if (!document.hidden) void watch.tick(true); });
  window.addEventListener('tailremote:locked', show);
  return {
    get locked() { return locked; },
    show,
    sync(enabled) {
      if (locked) return;
      stop();
      if (!enabled) return;
      button.hidden = false;
      void watch.start();
      timer = setInterval(() => void watch.tick(), 1000);
    },
  };
}
