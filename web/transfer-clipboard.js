import { api } from './api.js';
import { bytes, cleanHTML, clipboardSignature, extractClipboardData, looksLikeFileList, pngLimit, readLocalClipboard, textLimit } from './clipboard-data.js';
import { t } from './i18n.js';
import { formatBytes } from './transfer-queue.js';

export { extractClipboardData };

const prefKey = 'silkdesk.clipboard.v1';
const kinds = ['text', 'html', 'image', 'files'];
const cancelled = () => Object.assign(Error(t('transfer.cancelled')), { aborted: true });
// UInt32 changeCount can wrap. A delayed HTTP ack must not overwrite a newer notice.
const newer = (a, b) => Number.isInteger(a) && Number.isInteger(b) && a !== b && ((a - b) >>> 0) < 0x80000000;
const visible = () => !document.hidden && document.hasFocus?.() !== false;

function settings(raw) {
  const mode = ['both', 'send', 'receive', 'off'].includes(raw?.mode) ? raw.mode : 'both';
  return { mode, ...Object.fromEntries(kinds.map(k => [k, raw?.[k] !== false])) };
}

function textContent(data, prefs, plain) {
  const text = prefs.text ? (data.text || '') : '';
  const html = !plain && prefs.html ? cleanHTML(data.html) : '';
  if (bytes(text) > textLimit) throw Error(t('clip.limit'));
  if (html && bytes(html) + bytes(text) <= textLimit) return { text, html };
  if (text) return { text };
  throw Error(t('clip.empty'));
}

async function imageRequest(url, { signal, loginID }, blob) {
  if (blob && (blob.type !== 'image/png' || !blob.size || blob.size > pngLimit)) throw Error(t('clip.limit'));
  const response = await fetch(url, {
    method: blob ? 'POST' : 'GET', signal, cache: 'no-store',
    headers: { ...(blob && { 'Content-Type': 'image/png' }), ...(loginID && { 'X-Login-ID': loginID }) },
    body: blob,
  });
  if (!response.ok) throw Error(t(response.status === 413 ? 'clip.limit' : 'clip.failed'));
  if (blob) return response.json();
  const png = await response.blob();
  if (png.type !== 'image/png' || !png.size || png.size > pngLimit) throw Error(t('clip.limit'));
  return png;
}

export function installClipboard({
  getCurrent, getLoginID = () => undefined, getHost, showTransferToast, hideTransferToast,
  showClipboardSurface, restoreStageFocus, uploadFiles, onLocalPaste, cancelFileJobs, managedDownload, onFilePolicy,
}) {
  let stored;
  try { stored = JSON.parse(localStorage.getItem(prefKey)); } catch {}
  let prefs = settings(stored);
  const mac = () => !getHost?.()?.platform || getHost().platform === 'macos';
  const sending = () => prefs.mode === 'both' || prefs.mode === 'send';
  const receiving = () => prefs.mode === 'both' || prefs.mode === 'receive';
  const canSend = type => sending() && prefs[type];
  let key = null, login, handoff, epoch = 0, owner = null, notice = null, writing = 0;
  let remoteVersion = 0, clipboardToast = false, lastRevision;
  const operations = new Set();
  // Serialize writes that the browser cannot abort once handed to the OS.
  let localWrites = Promise.resolve();
  let hostWrites = Promise.resolve();

  function cancelNotice() {
    remoteVersion++;
    notice?.abort();
    notice = null;
    if (clipboardToast) hideTransferToast?.();
    clipboardToast = false;
  }

  function cancelPending() {
    epoch++;
    cancelNotice();
    for (const controller of operations) controller.abort();
    operations.clear();
    cancelFileJobs?.();
  }

  function resetSession({ displaySwitch = false } = {}) {
    // Only an intentional display switch may retain a confirmed copy hint.
    // Never carry a download token, pending write or authorization across.
    handoff = displaySwitch && owner?.confirmed && Number.isInteger(owner.revision)
      ? { login, copy: owner, expires: performance.now() + 15000 } : null;
    cancelPending();
    owner = null;
    key = null;
    login = lastRevision = undefined;
  }

  function activeSessionKey() {
    const current = getCurrent?.();
    const id = current?.id ?? null;
    const identity = getLoginID();
    if (id !== key || identity !== login) {
      const saved = !key && id && handoff?.login === identity && performance.now() < handoff?.expires ? handoff : null;
      resetSession();
      key = id;
      login = identity;
      if (saved) owner = { ...saved.copy, validate: true };
    }
    return key;
  }

  let onPreferences;
  window.addEventListener('storage', event => {
    if (event.key !== prefKey && event.key !== null) return;
    let value;
    try { value = JSON.parse(event.newValue); } catch { return; }
    resetSession();
    prefs = settings(value);
    onFilePolicy?.(canSend('files'), receiving() && prefs.files);
    onPreferences?.(prefs);
  });

  function configure(change) {
    resetSession();
    prefs = settings({ ...prefs, ...change });
    onFilePolicy?.(canSend('files'), receiving() && prefs.files);
    try { localStorage.setItem(prefKey, JSON.stringify(prefs)); } catch {}
  }

  function context(signal, timeout = 10000) {
    const id = activeSessionKey(), generation = epoch;
    if (!id || signal?.aborted) throw cancelled();
    const controller = new AbortController();
    operations.add(controller);
    const abort = () => controller.abort();
    signal?.addEventListener('abort', abort, { once: true });
    const timer = timeout && setTimeout(abort, timeout);
    return {
      signal: controller.signal, loginID: login, sessionKey: id,
      check() {
        if (controller.signal.aborted || id !== activeSessionKey() || epoch !== generation) throw cancelled();
      },
      url(suffix = '', args = {}) {
        if (!mac()) return '/api/clipboard';
        return '/api/clipboard' + suffix + '?' + new URLSearchParams({ session: id, ...args });
      },
      close() {
        clearTimeout(timer);
        operations.delete(controller);
        signal?.removeEventListener('abort', abort);
      },
    };
  }

  function hint(label, opts) {
    clipboardToast = true;
    showTransferToast?.(label, { autoHideMs: 4200, ...opts });
  }

  function noteRemoteClipboardAction() {
    if (!activeSessionKey() || !sending()) return;
    cancelNotice();
    const copy = owner = { left: false, requested: performance.now() };
    copy.changed = new Promise(resolve => { copy.confirm = resolve; });
    // A permission query never prompts. On browsers without permission use
    // the native paste event, without polling the controller's clipboard.
    copy.baseline = (async () => {
      const p = await navigator.permissions?.query?.({ name: 'clipboard-read' });
      if (p?.state !== 'granted' || owner !== copy || !visible()) return null;
      return clipboardSignature(await readLocalClipboard());
    })().catch(() => null);
  }

  function leave() {
    if (owner) owner.left = true;
    if (handoff) handoff.copy.left = true;
    cancelNotice();
  }
  window.addEventListener('blur', leave);
  document.addEventListener('visibilitychange', () => { if (document.hidden) leave(); });
  globalThis.navigator?.clipboard?.addEventListener?.('clipboardchange', () => {
    if (!visible() || writing || !sending()) return;
    // Compare on the next paste. This also handles delayed self-notifications.
    if (owner) owner.left = true;
    if (handoff) handoff.copy.left = true;
    if (notice) cancelNotice();
  });

  async function commit(ctx, data, image) {
    const run = hostWrites.then(async () => {
      ctx.check();
      const res = image ? await imageRequest(ctx.url('/png'), ctx, image)
        : await api(ctx.url(), 'POST', data, ctx);
      ctx.check();
      if (mac() && (res?.ok !== true || !Number.isInteger(res.revision))) throw Error(t('clip.failed'));
      if (newer(lastRevision, res?.revision)) throw Error(t('clip.changed'));
      lastRevision = res?.revision;
      owner = null;
      return res;
    });
    hostWrites = run.catch(() => {});
    return run;
  }

  async function commitDroppedFiles(files, autoPaste, stageInteractionSeq, { signal, sessionKey, loginID = getLoginID(), scopedPaste = false } = {}) {
    const payload = scopedPaste ? { files, scopedPaste } : { files };
    const commitSess = activeSessionKey();
    const sameSession = Boolean(
      commitSess && autoPaste?.sessionKey && commitSess === autoPaste.sessionKey,
    );
    if (!commitSess || signal?.aborted || (sessionKey && commitSess !== sessionKey) ||
        (autoPaste && !sameSession) || loginID !== getLoginID()) {
      throw Object.assign(new Error(t('transfer.cancelled')), { aborted: true });
    }
    const interacted = Boolean(
      autoPaste && stageInteractionSeq !== autoPaste.interactionSeq,
    );
    const windowTrack = autoPaste?.windowTrack || null;
    if (autoPaste && sameSession && (!interacted || windowTrack)) {
      payload.paste = true;
      payload.x = autoPaste.x;
      payload.y = autoPaste.y;
      if (autoPaste.display) payload.display = autoPaste.display;
      if (windowTrack) {
        payload.windowId = windowTrack.windowId;
        payload.relX = windowTrack.relX;
        payload.relY = windowTrack.relY;
        payload.winW = windowTrack.winW;
        payload.winH = windowTrack.winH;
        payload.interacted = interacted;
      }
    }
    if (!canSend('files')) throw cancelled();
    cancelNotice();
    const ctx = context(signal);
    try {
      const res = await commit(ctx, payload);
      return res.pending ? 'pending' : Boolean(res.pasted || res.dropped);
    } finally { ctx.close(); }
  }

  // The system picker can outlive a lock, a screen switch or a new login.
  function chooseFiles(folder = false, sendOnly = false) {
    const id = activeSessionKey(), generation = epoch;
    if (!id || !canSend('files')) return;
    const picker = document.createElement('input');
    picker.type = 'file';
    picker.multiple = true;
    if (folder) picker.webkitdirectory = true;
    picker.onchange = () => {
      if (activeSessionKey() !== id || epoch !== generation || !canSend('files')) return;
      const files = Array.from(picker.files || []);
      if (!files.length) return;
      hideTransferToast?.();
      restoreStageFocus?.();
      const payload = { kind: 'files', files };
      if (sendOnly) void syncClipboardBeforePaste(payload, { force: true, sendOnly });
      else onLocalPaste?.(payload);
    };
    picker.click();
  }

  function fileFallback(ctx, sendOnly) {
    if (!canSend('files')) throw Error(t('clip.disabled'));
    const generation = epoch;
    hint(t('clip.needFiles'), {
      actionLabel: t('clip.pickFiles'), autoHideMs: 12000,
      onAction() {
        if (activeSessionKey() === ctx.sessionKey && generation === epoch) chooseFiles(false, sendOnly);
      },
    });
    return false;
  }

  function pasteFallback(ctx, plain, sendOnly) {
    const id = ctx.sessionKey, generation = epoch;
    hint(t('clip.read'), {
      actionLabel: t('transfer.paste'), autoHideMs: 8000,
      onAction() {
        if (activeSessionKey() !== id || generation !== epoch) return;
        showClipboardSurface?.({
          mode: 'paste', label: t('clip.send'),
          async onPaste(dt) {
            if (activeSessionKey() !== id || generation !== epoch) return;
            hideTransferToast?.();
            const data = extractClipboardData(dt);
            if (!sendOnly && onLocalPaste) onLocalPaste(data, plain);
            else await syncClipboardBeforePaste(data, { force: true, plain, sendOnly });
            restoreStageFocus?.();
          },
        });
      },
    });
  }

  async function syncClipboardBeforePaste(payload, { force = false, plain = false, sendOnly = false, signal, keepAlive, releaseInput, interaction } = {}) {
    if (!activeSessionKey() || signal?.aborted) return false;
    const ctx = context(signal, 0);
    try {
      let data = await payload;
      ctx.check();
      if (data?.cancelled) return false;
      // Disabling sync still permits a normal paste entirely inside the host.
      if (!sending()) return !force;
      let copy = !force && owner;
      // An intercepted Copy is only an intent. The host may have no selection.
      if (copy?.changed && !copy.confirmed) {
        const wait = 250 - (performance.now() - copy.requested);
        if (wait > 0) await Promise.race([copy.changed, new Promise(done => setTimeout(done, wait))]);
        ctx.check();
      }
      if (copy?.validate && owner === copy) {
        let snapshot;
        try { snapshot = await api(ctx.url('', { types: '', revision: copy.revision }), 'GET', undefined, ctx); }
        catch (error) { if (copy === owner) owner = null; throw error; }
        ctx.check();
        if (snapshot.revision !== copy.revision || ['private','empty'].includes(snapshot.kind)) {
          owner = null;
          throw Error(t('clip.failed'));
        }
        if (owner !== copy || newer(lastRevision, copy.revision)) throw Error(t('clip.changed'));
        lastRevision = copy.revision;
        copy.validate = false;
      }
      if (copy?.changed && !copy.confirmed && owner === copy) owner = null;
      if (!copy?.confirmed || owner !== copy) copy = null;
      if (copy && !plain && !copy.left && (!data || data.kind === 'empty')) return true;
      if (!data) {
        try { data = await readLocalClipboard(); }
        catch {
          ctx.check();
          if (copy && copy === owner && !copy.left && !plain) return true;
          pasteFallback(ctx, plain, sendOnly);
          return false;
        }
      }
      ctx.check();
      if (!data || data.kind === 'empty' || data.kind === 'unsupported') throw Error(t('clip.empty'));
      // A Finder copy offers a download without replacing the browser's
      // system clipboard. A subsequent native event can still expose old files.
      if (copy && !plain && !copy.left && (data.kind === 'files' || data.kind === 'unavailable-files')) return true;
      if (data.kind === 'unavailable-files') return fileFallback(ctx, sendOnly);
      if (copy && !plain && data.kind !== 'files') {
        const sig = await clipboardSignature(data);
        const previous = await copy.baseline;
        ctx.check();
        if (owner !== copy) throw Error(t('clip.changed'));
        if (owner === copy) {
          if (sig && (sig === copy.sig || sig === previous)) return true;
          if (!copy.left && !copy.sig && !previous) {
            copy.sig = sig;
            return true;
          }
        }
      }
      cancelNotice();
      if (!plain && looksLikeFileList(data.text) && canSend('files')) return fileFallback(ctx, sendOnly);
      if (data.kind === 'files' || data.kind === 'image' && !mac()) {
        if (plain || !canSend('files')) throw Error(t('clip.disabled'));
        if (data.kind === 'image') data = { kind: 'files', files: [new File([data.blob], 'clipboard.png', { type: 'image/png' })] };
        owner = null;
        const result = await uploadFiles(data, { ...ctx, keepAlive, sendOnly, releaseInput, interaction, mac: mac() });
        ctx.check();
        return result || false;
      } else if (data.kind === 'image') {
        if (plain || !canSend('image')) throw Error(t('clip.disabled'));
        if (!data.blob) throw Error(t('clip.empty'));
        await commit(ctx, null, data.blob);
      } else {
        if (!canSend('text') && !(canSend('html') && data.html && !plain)) throw Error(t('clip.disabled'));
        await commit(ctx, textContent(data, prefs, plain));
      }
      ctx.check();
      if (force) hint(t('transfer.copiedToClipboard'));
      return true;
    } catch (err) {
      if (!signal?.aborted && !ctx.signal.aborted && !err.aborted) hint(err.message || t('clip.failed'));
      return false;
    } finally { ctx.close(); }
  }

  function offerFiles(files, ctx, valid) {
    const list = (files || []).filter(f => f?.token && f?.name).slice(0, 32);
    if (!list.length) return;
    const label = list.length === 1 ? (list[0].folder ? list[0].name :
      t('transfer.downloadLabel', { name: list[0].name, size: formatBytes(list[0].size) }))
      : t('transfer.fileCount', { count: list.length });
    hint(label, {
      actionLabel: t('transfer.download'), autoHideMs: 12000,
      save: list.length === 1 && managedDownload?.available() ? () => {
        if (!valid()) return;
        hideTransferToast?.();
        void managedDownload.save(list[0], ctx.sessionKey, ctx.loginID);
      } : null,
      onAction() {
        hideTransferToast?.();
        if (!valid()) return;
        for (const file of list) {
          const a = document.createElement('a');
          a.href = mac() ? ctx.url('/download', { token: file.token }) :
            '/api/files/download?token=' + encodeURIComponent(file.token);
          a.download = file.name;
          document.body.append(a);
          a.click();
          a.remove();
        }
      },
    });
  }

  async function writeLocal(data, valid) {
    if (!valid()) return false;
    const cb = navigator.clipboard;
    writing++;
    try {
      if (data.kind === 'image') {
        await cb.write([new ClipboardItem({ 'image/png': data.blob })]);
      } else if (data.html && cb?.write && typeof ClipboardItem !== 'undefined') {
        const content = { 'text/html': new Blob([data.html], { type: 'text/html' }) };
        if (data.text) content['text/plain'] = new Blob([data.text], { type: 'text/plain' });
        await cb.write([new ClipboardItem(content)]);
      } else if (data.text) await cb.writeText(data.text);
      else throw Error(t('clip.empty'));
      return valid();
    } finally { writing--; }
  }

  async function pull(message, manual = false) {
    if (!activeSessionKey() || !receiving() || !visible()) return false;
    cancelNotice();
    const version = remoteVersion;
    const abort = notice = new AbortController();
    const ctx = context(abort.signal);
    const valid = () => visible() && !ctx.signal.aborted && ctx.sessionKey === activeSessionKey() && version === remoteVersion;
    let data;
    try {
      if (message?.type === 'clipboard-file') data = { kind: 'files', files: message.files || [message] };
      else if (typeof message?.text === 'string') data = { kind: 'text', text: message.text };
      else {
        const types = kinds.filter(k => prefs[k]).join(',');
        if (!types) throw Error(t('clip.disabled'));
        const args = { types };
        if (message?.revision != null) args.revision = message.revision;
        data = await api(ctx.url('', args), 'GET', undefined, ctx);
        if (!data.kind && data.text) data.kind = 'text';
      }
      if (!valid()) return false;
      if (message?.revision != null && data.revision !== message.revision) return false;
      if (data.kind === 'empty' || data.kind === 'private') owner = null;
      else {
        if (!owner || owner.revision !== data.revision) owner = { left: false };
        Object.assign(owner, { confirmed: true, revision: data.revision });
      }
      if (data.kind === 'files' && prefs.files) {
        offerFiles(data.files, ctx, valid);
        return true;
      }
      if (data.kind === 'image' && prefs.image) {
        data.blob = await imageRequest(ctx.url('/png', { revision: data.revision }), ctx);
      } else if (data.kind === 'text' || data.kind === 'html') {
        data = { kind: 'text', ...textContent(data, prefs, false) };
      } else {
        if (manual) hint(t('clip.empty'));
        return false;
      }
      const sig = await clipboardSignature(data);
      if (!valid()) return false;
      const run = localWrites.then(() => writeLocal(data, valid));
      localWrites = run.catch(() => {});
      if (!await run || !valid()) return false;
      if (owner) {
        owner.sig = sig;
        owner.baseline = null;
        owner.changed = owner.confirm = null;
      }
      if (Number.isInteger(message?.revision)) lastRevision = message.revision;
      if (manual) hint(t('clip.received'));
      return true;
    } catch (err) {
      if (valid()) {
        if (manual && data?.kind === 'text' && data.text && prefs.text && bytes(data.text) <= textLimit) {
          clipboardToast = true;
          showClipboardSurface?.({ mode: 'copy', label: t('clip.copy'), text: data.text,
            onCopied: () => { hideTransferToast?.(); restoreStageFocus?.(); } });
        } else {
          hint(manual ? (err.message || t('clip.failed')) : t('clip.retry'), {
            actionLabel: t('clip.pull'), onAction: () => { if (valid()) void pull(null, true); },
          });
        }
      }
      return false;
    } finally {
      if (notice === abort) notice = null;
      ctx.close();
    }
  }

  async function handleRemoteMessage(msg) {
    if (!msg?.type?.startsWith('clipboard-') || !activeSessionKey()) return;
    if (msg.type === 'clipboard-rich') {
      if (visible() && sending()) {
        noteRemoteClipboardAction();
        owner.confirmed = true;
        owner.confirm();
      }
      return;
    }
    if (msg.type === 'clipboard-change') {
      if (!Number.isInteger(msg.revision) || msg.revision === lastRevision || newer(lastRevision, msg.revision)) return;
      lastRevision = msg.revision;
      if (!visible()) { owner = null; return; }
    }
    if (!visible()) return;
    if (msg.type === 'clipboard-change' && Number.isInteger(msg.revision)) {
      if (owner?.changed && !owner.confirmed && performance.now() - owner.requested < 1500) {
        owner.confirmed = true;
        owner.revision = msg.revision;
        owner.confirm();
      } else if (receiving()) {
        owner = { confirmed: true, revision: msg.revision, left: false };
      } else owner = null;
    }
    if (receiving()) return pull(msg);
  }

  return {
    activeSessionKey, resetSession, cancelPending, commitDroppedFiles, syncClipboardBeforePaste, chooseFiles,
    noteRemoteClipboardAction, handleRemoteMessage, configure, canSend, receiving,
    preferences: () => ({ ...prefs }),
    set onPreferences(fn) { onPreferences = fn; },
    pull: () => pull(null, true),
    send: (plain = false) => syncClipboardBeforePaste(undefined, { force: true, plain, sendOnly: true }),
  };
}
