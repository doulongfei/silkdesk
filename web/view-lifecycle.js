// Nonessential preferences must never decide whether a connection may proceed.
export function optionalStorage(name) {
  const local = new Map();
  return {
    getItem(k) {
      if (local.has(k)) return local.get(k);
      try { return globalThis[name]?.getItem(k) ?? null; } catch { return null; }
    },
    setItem(k, v) {
      local.set(k, String(v));
      try { globalThis[name]?.setItem(k, v); } catch {}
    },
    removeItem(k) {
      local.set(k, null);
      try { globalThis[name]?.removeItem(k); } catch {}
    },
  };
}

// Ordinary playing events prove readiness only for a replacement stream.
// Do not release the gate from an old stream's delayed playing event.
export function createViewGate() {
  let target = null, retired = null;
  return {
    reset() { target = retired = null; },
    begin(id, previous) { target = id; retired = previous; },
    confirmSwitch(session, current, id, sequence) {
      if (!session || session !== current || session !== retired || id !== target ||
          !sequence || sequence !== session.viewSequence) return false;
      target = retired = null;
      return true;
    },
    ready(session, current, id) {
      if (!session || session !== current || session === retired ||
          session.displayID !== id || (target !== null && target !== id)) return false;
      target = retired = null;
      return true;
    },
    get pending() { return target !== null; },
  };
}

// A notification arriving during a read invalidates the snapshot and requests
// one trailing read. Manual selections use their own generation.
export function coalesceRefresh(read, apply, failed) {
  let running = null, dirty = false;
  return function refresh() {
    dirty = true;
    if (!running) {
      running = (async () => {
        while (dirty) {
          dirty = false;
          try {
            const value = await read();
            if (!dirty) await apply(value);
          } catch (error) { if (!dirty) failed(error); }
        }
      })().finally(() => {
        running = null;
        if (dirty) void refresh();
      });
    }
    return running;
  };
}

// Compare user intent, not completion order. Automatic retries retain the
// original priority. Only a live channel with video can take over another tab.
export function tabOwnership({ channel, id, now = Date.now, lost }) {
  let intent, active = false;
  const newer = (a, b) => a.time > b.time || (a.time === b.time && a.tabId > b.tabId);
  function publish() { channel?.postMessage(intent); }
  if (channel) channel.onmessage = ({data}) => {
    if (!intent || data?.type !== 'claim' || typeof data.tabId !== 'string' ||
        !Number.isFinite(data.time) || data.tabId === id ||
        data.displayId !== intent.displayId || data.login !== intent.login) return;
    if (newer(data, intent)) {
      intent = null;
      active = false;
      lost();
    } else if (active) publish();
  };
  return {
    select(displayId, login, manual = false) {
      if (manual || intent?.displayId !== displayId || intent?.login !== login) {
        intent = { type:'claim', tabId:id, displayId, login, time:now() };
      }
      active = false;
    },
    ready(displayId, login) {
      if (!intent || active || intent.displayId !== displayId || intent.login !== login) return;
      active = true;
      publish();
    },
    suspend() { active = false; },
    clear() { active = false; intent = null; },
  };
}
