import { localizeError, t } from './i18n.js';

const $ = (id) => document.getElementById(id);

const MAX_CONCURRENT_UPLOADS = 2;
const SMALL_FILE_THRESHOLD = 5 * 1024 * 1024;
const TINY_JOB_MAX_BYTES = 10 * 1024 * 1024;
const TINY_JOB_MAX_FILES = 5;
const QUEUE_PROMOTE_MS = 500;
const DONE_AUTO_DISMISS_MS = 4000;

export function formatBytes(bytes) {
  const n = Number(bytes) || 0;
  if (n < 1024) return n + ' B';
  if (n < 1024 * 1024) return (n / 1024).toFixed(1) + ' KB';
  if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + ' MB';
  return (n / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
}

function formatSpeed(bps) {
  if (!Number.isFinite(bps) || bps <= 0) return '';
  return formatBytes(bps) + '/s';
}

function formatEta(sec) {
  if (!Number.isFinite(sec) || sec <= 0) return '';
  const s = Math.max(1, Math.round(sec));
  if (s < 60) return t('transfer.etaSeconds', { s });
  return t('transfer.etaMinutes', { m: Math.floor(s / 60), s: s % 60 });
}

function makeTransferId() {
  return `tr-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
}

function sendUploadXhr({ loginID, uploadURL, file, isDir = false, name = '', relPath, destination, destPath = '', transferId, onProgress, onRegister, signal, timeoutMs = 0, onActivity }) {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(Object.assign(new Error(t('transfer.cancelled')), { aborted: true }));
      return;
    }
    const xhr = new XMLHttpRequest();
    if (onRegister) onRegister(xhr);
    let timedOut = false;
    let stallTimer = null;
    let lastLoaded = -1;
    const cleanup = () => {
      if (stallTimer) {
        clearTimeout(stallTimer);
        stallTimer = null;
      }
      if (signal && onAbort) signal.removeEventListener('abort', onAbort);
    };
    const armStall = () => {
      if (timeoutMs <= 0) return;
      if (stallTimer) clearTimeout(stallTimer);
      stallTimer = setTimeout(() => {
        timedOut = true;
        xhr.abort();
      }, timeoutMs);
    };
    const onAbort = () => xhr.abort();
    if (signal) signal.addEventListener('abort', onAbort, { once: true });
    xhr.open('POST', uploadURL || '/api/files/upload');
    if (loginID) xhr.setRequestHeader('X-Login-ID', loginID);
    const leafName = isDir ? (name || 'folder') : (file?.name || name || 'file');
    xhr.setRequestHeader('X-Filename', encodeURIComponent(leafName));
    if (isDir) xhr.setRequestHeader('X-Entry-Type', 'directory');
    if (relPath) xhr.setRequestHeader('X-Relative-Path', encodeURIComponent(relPath));
    if (transferId) xhr.setRequestHeader('X-Transfer-Id', transferId);
    xhr.setRequestHeader('X-Destination', destination);
    if (destination === 'folder' && destPath) {
      xhr.setRequestHeader('X-Destination-Path', encodeURIComponent(destPath));
    }
    xhr.upload.onprogress = (e) => {
      if (e.loaded !== lastLoaded) {
        lastLoaded = e.loaded;
        armStall();
        onActivity?.();
      }
      if (onProgress && e.lengthComputable) onProgress(e.loaded, e.total);
    };
    xhr.onload = () => {
      cleanup();
      if (xhr.status >= 200 && xhr.status < 300) {
        try {
          const result = JSON.parse(xhr.responseText);
          if (uploadURL && (result?.destination !== destination || typeof result.path !== 'string' ||
              !result.path || result.size !== (isDir ? 0 : file.size))) throw Error();
          resolve(result);
        } catch {
          if (uploadURL) reject(Object.assign(Error(t('clip.unconfirmed')), { unknown: true }));
          else if (destination === 'clipboard') reject(new Error(t('transfer.uploadFailed')));
          else resolve({ name: leafName, path: relPath || leafName });
        }
      } else {
        let message = t('transfer.uploadFailed');
        try {
          const parsed = JSON.parse(xhr.responseText);
          if (parsed?.error) message = localizeError(parsed.error, parsed.code, xhr.status);
        } catch {}
        reject(Object.assign(Error(message), { retryable: [429, 500, 503, 507].includes(xhr.status) }));
      }
    };
    xhr.onerror = () => {
      cleanup();
      reject(Object.assign(Error(t('transfer.networkError')), { unknown: true }));
    };
    xhr.onabort = () => {
      cleanup();
      reject(Object.assign(new Error(timedOut ? t('transfer.networkError') : t('transfer.cancelled')), { aborted: !timedOut, timedOut }));
    };
    armStall();
    xhr.send(isDir ? null : file);
  });
}

export function createTransferQueue(showTransferToast, commitDroppedFiles, getHost) {
  const jobs = [];
  let tasks = [];
  const rowNodes = new Map();
  let nextJobId = 0;
  let activeUploads = 0;
  let queueCollapsed = false;
  let renderScheduled = false;

  const queueEl = $('transferQueue');
  const queueTitleEl = $('transferQueueTitle');
  const queueListEl = $('transferQueueList');
  const queueToggleEl = $('transferQueueToggle');

  if (queueEl && queueToggleEl) {
    queueEl.addEventListener('showtasks', () => {
      queueCollapsed = false;
      queueEl.classList.remove('collapsed');
      queueToggleEl.setAttribute('aria-expanded','true');
      queueToggleEl.setAttribute('aria-label', t('transfer.collapse'));
      queueToggleEl.focus({preventScroll:true});
    });
    queueToggleEl.onclick = () => {
      queueCollapsed = !queueCollapsed;
      queueEl.classList.toggle('collapsed', queueCollapsed);
      queueToggleEl.setAttribute('aria-expanded', String(!queueCollapsed));
      queueToggleEl.setAttribute('aria-label', queueCollapsed ? t('transfer.expand') : t('transfer.collapse'));
    };
  }

  function destinationBadgeLabel(job) {
    if (job.download) return t('transfer.download');
    if (job.destination === 'folder' && job.targetLabel) return job.targetLabel;
    if (job.destination === 'desktop') return t('drop.desktop.title');
    if (job.destination === 'clipboard') return job.autoPaste?.appLabel || t('drop.clipboard.title');
    return t('drop.downloads.title');
  }

  function destinationDoneLabel(job) {
    if (job.pasted === 'pending') return t('clip.pending');
    if (job.destination === 'folder' && job.targetLabel) return t('transfer.savedToFolder', { name: job.targetLabel });
    if (job.destination === 'desktop') return t('transfer.savedToDesktop');
    if (job.destination === 'clipboard') return t('transfer.copiedToClipboard');
    return t('transfer.savedToDownloads');
  }

  function jobSummaryName(job) {
    const roots = job.topLevelNames;
    if (roots.length === 1) {
      return roots[0].isDir ? `${roots[0].name}/` : roots[0].name;
    }
    return t('transfer.fileCount', { count: job.items.length });
  }

  function jobTitle(job) {
    const roots = job.topLevelNames;
    if (roots.length === 1 && !roots[0].isDir && job.items.length === 1) {
      return roots[0].name;
    }
    if (roots.length === 1 && roots[0].isDir) {
      return t('transfer.folderProgress', {
        name: roots[0].name,
        done: job.completedFiles,
        total: job.items.length,
      });
    }
    return t('transfer.multiProgress', {
      count: roots.length,
      done: job.completedFiles,
      total: job.items.length,
    });
  }

  function toastDoneMessage(job) {
    if (job.pasted === 'pending') return t('clip.pending');
    const summary = jobSummaryName(job);
    if (job.destination === 'folder' && job.targetLabel) {
      return t('transfer.toastSavedFolder', { name: job.targetLabel, summary });
    }
    if (job.destination === 'desktop') return t('transfer.toastSavedDesktop', { summary });
    if (job.destination === 'clipboard') {
      if (job.autoPaste) {
        if (job.pasted) return t('transfer.toastPastedInto', { name: job.autoPaste.appLabel, summary });
        return t('transfer.toastPasteManual', { shortcut: job.autoPaste.pasteShortcut || 'Ctrl+V' });
      }
      return t('transfer.toastCopiedClipboard', { summary });
    }
    return t('transfer.toastSavedDownloads', { summary });
  }

  function removeJob(job) {
    clearTimeout(job.queueTimer);
    clearTimeout(job.dismissTimer);
    const idx = jobs.indexOf(job);
    if (idx !== -1) jobs.splice(idx, 1);
    scheduleRenderQueue();
  }

  function cancelJob(job) {
    if (job.status !== 'committing' && job.status !== 'queued' && job.status !== 'running') {
      removeJob(job);
      return;
    }
    clearTimeout(job.queueTimer);
    clearTimeout(job.dismissTimer);
    if (job.status === 'committing') {
      job.commitUnconfirmed = true;
      job.showInQueue = true;
    }
    job.status = 'cancelled';
    job.finish(false);
    job.controller.abort();
    if (!job.showInQueue) removeJob(job);
    for (const item of job.items) {
      if (item.status === 'pending') item.status = 'cancelled';
    }
    for (const xhr of Array.from(job.xhrs)) {
      try { xhr.abort(); } catch {}
    }
    job.xhrs.clear();
    scheduleRenderQueue();
    pumpScheduler();
  }

  // A failed paste releases the keyboard immediately. Retrying must never
  // inject a delayed V into a different app or re-upload confirmed siblings.
  function canRetry(job) {
    return job.pasteJob && job.status === 'error' && job.failedFiles > 0 &&
      job.items.filter(item => item.status === 'error' && item.retryable).length === job.failedFiles;
  }

  function retryJob(job) {
    if (!jobs.includes(job) || !canRetry(job)) return;
    try { job.check?.(); } catch { removeJob(job); return; }
    for (const item of job.items) {
      if (item.status !== 'error') continue;
      item.status = 'pending';
      item.uploadedBytes = 0;
      item.retryable = false;
    }
    job.failedFiles = 0;
    job.errorMessage = '';
    job.status = 'running';
    job.keepAlive = null;
    job.lastSampleAt = performance.now();
    job.speedBps = 0;
    updateJobProgress(job);
    job.lastSampleBytes = job.uploadedBytes;
    pumpScheduler();
  }

  function scheduleRenderQueue() {
    if (renderScheduled) return;
    renderScheduled = true;
    requestAnimationFrame(() => {
      renderScheduled = false;
      renderQueue();
    });
  }

  function createJobRow(job) {
    const row = document.createElement('div');
    const top = document.createElement('div');
    top.className = 'tqTop';

    const badge = document.createElement('span');
    const title = document.createElement('span');
    title.className = 'tqTitle';

    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'tqCancel';
    btn.textContent = '×';
    btn.onclick = () => job.manager ? job.manager.cancel(job) : cancelJob(job);

    const retry = document.createElement('button');
    retry.type = 'button';
    retry.className = 'tqRetry';
    retry.textContent = t('clip.retryFiles');
    retry.onclick = () => job.manager ? job.manager.action(job) : retryJob(job);
    top.append(badge, title, retry, btn);

    const track = document.createElement('div');
    track.className = 'tqTrack';
    const fill = document.createElement('div');
    fill.className = 'tqFill';
    track.append(fill);

    const meta = document.createElement('div');
    meta.className = 'tqMeta';
    const metaLeft = document.createElement('span');
    const metaRight = document.createElement('span');
    metaRight.className = 'tqMetaRight';
    meta.append(metaLeft, metaRight);

    row.append(top, track, meta);
    return { row, badge, title, retry, btn, fill, metaLeft, metaRight };
  }

  function updateTaskRow(entry, job) {
    const state = job.state;
    const finished = ['done','invalid','expired'].includes(state);
    const running = ['preparing','running','checking'].includes(state);
    entry.row.className = 'tqRow status-' + (finished && state !== 'done' ? 'error' : state);
    entry.badge.className = 'tqBadge dest-' + job.destination;
    entry.badge.textContent = destinationBadgeLabel(job);
    entry.title.textContent = entry.title.title = jobTitle(job);
    entry.btn.disabled = !!job.closing;
    entry.btn.setAttribute('aria-label', t(finished ? 'toast.dismiss' : 'transfer.cancel'));
    entry.retry.hidden = finished || state === 'unlock' || !!job.closing;
    const action = state === 'ready' ? (job.sendOnly ? 'send' : 'paste') :
      state === 'source' || state === 'save' ? 'choose' : running ? 'pause' : 'resume';
    entry.retry.textContent = t('task.' + action);
    const ratio = job.totalBytes ? job.uploadedBytes / job.totalBytes : job.completedFiles / job.items.length;
    entry.fill.style.transform = 'scaleX(' + Math.min(1, ratio) + ')';
    const pct = Math.floor(100 * ratio);
    const progress = pct + '% · ' + formatBytes(job.uploadedBytes) + ' / ' + formatBytes(job.totalBytes);
    let label = t('task.' + state);
    if (state === 'ready' && job.sendOnly) label = t('task.sendReady');
    if (state === 'running') label = job.closing ? t('task.saving') : progress;
    if (state === 'done' && !job.download) label = job.pasted === true ? t('task.sent') : destinationDoneLabel(job);
    entry.metaLeft.textContent = label;
    entry.metaRight.textContent = state === 'running' ? formatSpeed(job.speedBps) :
      finished ? formatBytes(job.uploadedBytes) : pct + '%';
  }

  function updateJobRow(entry, job) {
    if (job.manager) return updateTaskRow(entry, job);
    const rowClass = `tqRow status-${job.status}`;
    if (entry.row.className !== rowClass) entry.row.className = rowClass;

    const badgeClass = `tqBadge dest-${job.destination}`;
    if (entry.badge.className !== badgeClass) entry.badge.className = badgeClass;
    const badgeText = destinationBadgeLabel(job);
    if (entry.badge.textContent !== badgeText) entry.badge.textContent = badgeText;

    entry.retry.hidden = !canRetry(job);
    const titleText = jobTitle(job);
    if (entry.title.textContent !== titleText) {
      entry.title.textContent = titleText;
      entry.title.title = titleText;
    }

    {
      entry.btn.disabled = false;
      entry.btn.hidden = false;
      const ariaLabel = ['running','committing'].includes(job.status) ? t('transfer.cancel') : t('toast.dismiss');
      if (entry.btn.getAttribute('aria-label') !== ariaLabel) {
        entry.btn.setAttribute('aria-label', ariaLabel);
      }
    }

    const pct = job.totalBytes > 0
      ? Math.min(100, Math.round((job.uploadedBytes / job.totalBytes) * 100))
      : (job.status === 'done' || job.status === 'committing'
        ? 100
        : Math.round((job.completedFiles / Math.max(1, job.items.length)) * 100));

    const fillTransform = `scaleX(${(job.status === 'done' || job.status === 'committing' ? 100 : pct) / 100})`;
    if (entry.fill.style.transform !== fillTransform) entry.fill.style.transform = fillTransform;

    let leftText = '';
    let rightText = '';
    if (job.status === 'running' || job.status === 'committing') {
      const sizeStr = job.totalBytes > 0
        ? `${formatBytes(job.uploadedBytes)} / ${formatBytes(job.totalBytes)}`
        : `${job.completedFiles}/${job.items.length}`;
      leftText = `${pct}% · ${sizeStr}`;
      const parts = [];
      const spd = formatSpeed(job.speedBps);
      const eta = formatEta(job.etaSec);
      if (spd) parts.push(spd);
      if (eta) parts.push(eta);
      rightText = parts.join(' · ');
    } else if (job.status === 'done') {
      leftText = destinationDoneLabel(job);
      rightText = formatBytes(job.totalBytes);
    } else if (job.status === 'cancelled') {
      leftText = job.commitUnconfirmed ? t('transfer.unknown') : t('transfer.cancelled');
    } else {
      leftText = job.errorMessage || t('transfer.uploadFailed');
    }
    if (entry.metaLeft.textContent !== leftText) entry.metaLeft.textContent = leftText;
    if (entry.metaRight.textContent !== rightText) entry.metaRight.textContent = rightText;
  }

  function renderQueue() {
    if (!queueEl || !queueListEl) return;
    const visible = [...tasks, ...jobs.filter((j) => j.showInQueue)];
    const count = visible.filter(j => j.manager ? !['done','expired','invalid','cancelled'].includes(j.state)
      : j.status === 'running' || j.status === 'committing').length;
    const button = $('clipboardButton');
    if (button?.dataset) {
      if (count) button.dataset.tasks = count > 99 ? '99+' : String(count);
      else delete button.dataset.tasks;
      button.setAttribute('aria-label', t('clip.title') + (count ? ' · ' + t('ui.tasks') + ' ' + count : ''));
    }
    if (visible.length === 0) {
      queueEl.hidden = true;
      if (rowNodes.size > 0) {
        rowNodes.clear();
        queueListEl.textContent = '';
      }
      return;
    }
    queueEl.hidden = false;
    const activeCount = count;
    const headerText = activeCount > 0
      ? t('transfer.queueTitle', { active: activeCount })
      : t('transfer.queueDone');
    if (queueTitleEl.textContent !== headerText) queueTitleEl.textContent = headerText;

    const visibleIds = new Set(visible.map((j) => j.id));
    for (const [id, entry] of rowNodes) {
      if (!visibleIds.has(id)) {
        entry.row.remove();
        rowNodes.delete(id);
      }
    }

    for (let i = 0; i < visible.length; i++) {
      const job = visible[i];
      let entry = rowNodes.get(job.id);
      if (!entry) {
        entry = createJobRow(job);
        rowNodes.set(job.id, entry);
      }
      updateJobRow(entry, job);
      if (queueListEl.children[i] !== entry.row) {
        queueListEl.insertBefore(entry.row, queueListEl.children[i] || null);
      }
    }
  }

  function updateJobProgress(job) {
    let uploaded = 0;
    for (const item of job.items) uploaded += item.uploadedBytes;
    job.uploadedBytes = Math.min(job.totalBytes, uploaded);

    const now = performance.now();
    const dtMs = now - job.lastSampleAt;
    if (dtMs >= 250) {
      const deltaBytes = Math.max(0, job.uploadedBytes - job.lastSampleBytes);
      const instBps = (deltaBytes * 1000) / dtMs;
      job.speedBps = job.speedBps === 0 ? instBps : (job.speedBps * 0.7 + instBps * 0.3);
      job.lastSampleAt = now;
      job.lastSampleBytes = job.uploadedBytes;
      const remaining = Math.max(0, job.totalBytes - job.uploadedBytes);
      job.etaSec = job.speedBps > 0 ? remaining / job.speedBps : null;
    }
    if (job.showInQueue) scheduleRenderQueue();
  }

  async function finalizeJob(job) {
    if (job.status !== 'running') return;
    clearTimeout(job.queueTimer);

    if (job.destination === 'clipboard' && job.failedFiles === 0) {
      job.status = 'committing';
      if (job.showInQueue) scheduleRenderQueue();
      try {
        const paths = [...new Set(job.items.map(item => item.clipboardPath))];
        if (!paths.length || paths.some(p => !p)) throw new Error(t('transfer.uploadFailed'));
        job.keepAlive?.();
        job.pasted = await commitDroppedFiles(paths, job.autoPaste, {
          signal: job.controller.signal, sessionKey: job.sessionKey, loginID: job.loginID,
          scopedPaste: Boolean(job.uploadURL),
        });
      } catch (err) {
        job.failedFiles++;
        job.errorMessage = err.status || err.aborted ? err.message : t('transfer.unknown');
      }
    }

    if (job.status !== 'running' && job.status !== 'committing') return;

    if (job.failedFiles > 0) {
      job.status = 'error';
      if (job.pasteJob && job.items.some(item => item.unknown)) job.errorMessage = t('clip.unconfirmed');
      job.finish(false);
      job.showInQueue = true;
      scheduleRenderQueue();
      return;
    }

    job.status = 'done';
    job.finish(true);
    job.uploadedBytes = job.totalBytes;
    job.etaSec = 0;

    if (!job.showInQueue) {
      removeJob(job);
      if (!job.silent) showTransferToast(toastDoneMessage(job), { autoHideMs: 2500 });
    } else {
      scheduleRenderQueue();
      job.dismissTimer = setTimeout(() => removeJob(job), DONE_AUTO_DISMISS_MS);
    }
  }

  function pickNextPendingItem() {
    let best = null;
    for (const job of jobs) {
      if (job.status !== 'running') continue;
      for (const item of job.items) {
        if (item.status !== 'pending') continue;
        if (!best) {
          best = { job, item };
          continue;
        }
        const candSmall = item.size < SMALL_FILE_THRESHOLD;
        const bestSmall = best.item.size < SMALL_FILE_THRESHOLD;
        if (candSmall !== bestSmall) {
          if (candSmall) best = { job, item };
          continue;
        }
        if (item.size < best.item.size) {
          best = { job, item };
        }
      }
    }
    return best;
  }

  let cancelling = false;
  function pumpScheduler() {
    if (cancelling) return;
    while (activeUploads < MAX_CONCURRENT_UPLOADS) {
      const next = pickNextPendingItem();
      if (!next) break;
      const { job, item } = next;
      item.status = 'uploading';
      activeUploads++;

      let xhrRef = null;
      sendUploadXhr({
        loginID: job.loginID,
        uploadURL: job.uploadURL,
        timeoutMs: job.pasteJob || job.silent ? 10000 : 0, onActivity: job.keepAlive,
        file: item.file,
        isDir: Boolean(item.isDir),
        name: item.name,
        relPath: item.relPath,
        destination: job.destination,
        destPath: job.destPath,
        transferId: job.transferId,
        onRegister: (xhr) => {
          xhrRef = xhr;
          job.xhrs.add(xhr);
        },
        onProgress: (loaded) => {
          if (job.status !== 'running') return;
          item.uploadedBytes = item.size > 0 ? Math.min(item.size, loaded) : loaded;
          updateJobProgress(job);
        },
      })
        .then((res) => {
          if (job.status !== 'running') return;
          job.keepAlive?.();
          item.status = 'done';
          item.uploadedBytes = item.size;
          job.completedFiles++;
          if (job.destination === 'clipboard') {
            const stored = res?.path || (res?.name && `${job.transferId}/${res.name}`);
            if (item.isTopDir && getHost?.()?.platform === 'linux') {
              // Linux returns the leaf path even for nested uploads.
              item.clipboardPath = job.transferId + '/' + item.topLevel;
            } else if (item.isTopDir && stored) {
              const segments = stored.split('/');
              item.clipboardPath = segments.length >= 2 ? segments.slice(0, 2).join('/') : null;
            } else {
              item.clipboardPath = stored;
            }
          }
          updateJobProgress(job);
        })
        .catch((err) => {
          if (job.status !== 'running') return;
          item.status = 'error';
          item.retryable = !!err.retryable;
          item.unknown = err.unknown || err.timedOut;
          job.failedFiles++;
          if (!job.errorMessage) job.errorMessage = err.message;
          updateJobProgress(job);
        })
        .finally(() => {
          if (xhrRef) job.xhrs.delete(xhrRef);
          activeUploads = Math.max(0, activeUploads - 1);
          if (job.status === 'running' && job.completedFiles + job.failedFiles >= job.items.length) {
            void finalizeJob(job);
          }
          pumpScheduler();
        });
    }
  }

  function enqueueDropJob(items, topLevelNames, destination, { loginID, sessionKey, destPath = '', targetLabel = '', autoPaste = null,
    signal, keepAlive, silent = false, pasteJob = false, uploadURL, check } = {}) {
    if (!items.length || signal?.aborted) return Promise.resolve(false);
    let finish;
    const done = new Promise(resolve => { finish = resolve; });
    const totalBytes = items.reduce((sum, it) => sum + it.size, 0);
    const now = performance.now();
    const isLargeOrMany = totalBytes >= TINY_JOB_MAX_BYTES || items.length >= TINY_JOB_MAX_FILES;

    const job = {
      id: ++nextJobId,
      loginID, sessionKey, controller: new AbortController(),
      transferId: makeTransferId(),
      destination,
      destPath,
      targetLabel,
      autoPaste,
      pasted: false,
      items,
      topLevelNames,
      totalBytes,
      uploadedBytes: 0,
      completedFiles: 0,
      failedFiles: 0,
      status: 'running',
      errorMessage: '',
      startedAt: now,
      lastSampleAt: now,
      lastSampleBytes: 0,
      speedBps: 0,
      etaSec: null,
      xhrs: new Set(),
      finish, keepAlive, silent, pasteJob, uploadURL, check,
      showInQueue: isLargeOrMany,
      queueTimer: null,
      dismissTimer: null,
    };

    const cancel = () => cancelJob(job);
    signal?.addEventListener('abort', cancel, { once: true });
    jobs.push(job);
    if (isLargeOrMany) {
      scheduleRenderQueue();
    } else {
      job.queueTimer = setTimeout(() => {
        if (job.status === 'running') {
          job.showInQueue = true;
          scheduleRenderQueue();
        }
      }, QUEUE_PROMOTE_MS);
    }
    pumpScheduler();
    return done.finally(() => signal?.removeEventListener('abort', cancel));
  }

  enqueueDropJob.renderTasks = (rows, locked) => {
    const active = rows.filter(job => !['done', 'expired', 'invalid', 'cancelled'].includes(job.state));
    const total = active.reduce((sum, job) => sum + job.totalBytes, 0);
    const bytes = active.reduce((sum, job) => sum + job.uploadedBytes, 0);
    const summary = $('lockTransfers');
    if (summary) {
      summary.hidden = !locked || !active.length;
      summary.textContent = summary.hidden ? '' : t('task.summary', {
        count: active.length, progress: total ? Math.floor(100 * bytes / total) : 0,
      });
    }
    const pause = $('lockPause');
    if (pause) pause.hidden = locked || !active.length || !getHost()?.directLock;
    tasks = locked ? [] : rows;
    scheduleRenderQueue();
  };
  enqueueDropJob.cancelPastes = () => {
    cancelling = true;
    try {
      for (const job of [...jobs]) {
        if (!job.pasteJob) continue;
        cancelJob(job);
        if (jobs.includes(job)) removeJob(job);
      }
    } finally { cancelling = false; }
    pumpScheduler();
  };
  enqueueDropJob.cancelAll = () => {
    cancelling = true;
    try {
      for (const job of [...jobs].reverse()) {
        if (['queued', 'running', 'committing'].includes(job.status)) cancelJob(job);
      }
    }
    finally { cancelling = false; }
  };
  return enqueueDropJob;
}
