// One registry per viewer page. Media sessions own gestures and clipboard
// tickets. Registered tasks keep only their own in-memory reference and key.
export const BLOCK = 4 * 1024 * 1024;
const encoder = new TextEncoder();
const hex = data => Array.from(data, byte => byte.toString(16).padStart(2, '0')).join('');
const newKey = () => hex(crypto.getRandomValues(new Uint8Array(32)));
const failure = (status, retry = 0) => Object.assign(Error('Transfer ' + status), { status, retry });
const check = value => { if (!value) throw failure(422); };
export const hash = async bytes => hex(new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)));
const extend = (chain, digest) => hash(encoder.encode(chain + digest));
const terminal = new Set(['done', 'expired', 'cancelled', 'invalid']);
const waiting = new Set(['paused', 'unlock', 'network', 'target', 'space', 'source', 'save', 'ready']);

export const supportsTasks = host => host?.platform === 'macos' && host.transferProtocol === 1 &&
  !!globalThis.crypto?.subtle && !!globalThis.crypto?.randomUUID && !!globalThis.AbortSignal?.timeout;

async function request(job, op, { query = {}, headers = {}, data, signal = job.controller.signal, keepalive = false } = {}) {
  const url = '/api/transfers/v1/' + op + '?' + new URLSearchParams({ task: job.id, ...query });
  const scope = new AbortController();
  const abort = () => scope.abort();
  signal.throwIfAborted();
  signal.addEventListener('abort', abort, { once: true });
  const timer = setTimeout(abort, ['chunk', 'range', 'create', 'seal'].includes(op) ? 240000 : 30000);
  try {
    const response = await fetch(url, {
      method: op === 'status' || op === 'range' ? 'GET' : 'POST',
      headers: { 'X-Transfer-Key': job.key, ...(job.login ? { 'X-Login-ID': job.login } : {}), ...headers },
      cache: 'no-store', credentials: 'same-origin', redirect: 'error', keepalive, signal: scope.signal,
      body: data == null ? undefined : op === 'chunk' ? data : JSON.stringify(data),
    });
    if (!response.ok) throw failure(response.status, Number(response.headers.get('Retry-After')) || 0);
    if (op !== 'range') return await response.json();
    check(response.status === 206 && response.headers.get('etag') === job.tag &&
      response.headers.get('content-range') === 'bytes ' + headers.Range.slice(6) + '/' + job.totalBytes);
    const bytes = await response.arrayBuffer();
    check(bytes.byteLength === Math.min(BLOCK, job.totalBytes - job.uploadedBytes) &&
      await hash(bytes) === response.headers.get('x-transfer-sha256'));
    return bytes;
  } finally {
    signal.removeEventListener('abort', abort);
    clearTimeout(timer);
  }
}

async function read(item, start, file = item.file) {
  try {
    const bytes = await file.slice(start, start + BLOCK).arrayBuffer();
    if (bytes.byteLength !== Math.min(BLOCK, item.size - start)) throw Error();
    return bytes;
  } catch { throw failure('source'); }
}

export async function verifyReplacement(item, file) {
  if (!file || file.size !== item.size || file.name !== item.file.name ||
      file.lastModified !== item.file.lastModified) return false;
  let chain = '';
  for (let pos = 0; pos < item.offset; pos += BLOCK) {
    chain = await extend(chain, await hash(await read(item, pos, file)));
  }
  if (chain !== item.chain) return false;
  if (item.pending && item.offset < item.size) {
    const next = await extend(chain, await hash(await read(item, item.offset, file)));
    if (next !== item.pending.chain) return false;
  }
  return true;
}

// An acknowledged offset is trusted only if it represents either our known
// prefix or the single outstanding block whose acknowledgement may be lost.
export function reconcile(item, receipt) {
  const next = !!item.pending && receipt.offset === item.pending?.offset && receipt.chain === item.pending?.chain;
  check(next || (receipt.offset === item.offset && receipt.chain === item.chain));
  check(typeof receipt.done === 'boolean' && (!receipt.done || receipt.offset === item.size));
  item.offset = receipt.offset;
  item.chain = receipt.chain;
  item.pending = null;
  item.done = receipt.done;
  item.probe = false;
}

export class TransferTasks {
  constructor({ current, login, interaction, canSend, render, notify, send = request, random = Math.random }) {
    Object.assign(this, { current, login, interaction, canSend, render, notify, send, random });
    this.jobs = new Map();
    this.locked = false;
    this.workers = 0;
  }

  add(items, topLevelNames, destination, options) {
    const now = performance.now();
    const job = {
      id: crypto.randomUUID(), key: newKey(), login: this.login(), session: options.sessionKey,
      interaction: options.interaction ?? this.interaction(), destination, topLevelNames, targetLabel: options.targetLabel,
      items: items.map((row, index) => ({ ...row, index, offset: 0, chain: '', done: false })),
      totalBytes: items.reduce((sum, item) => sum + item.size, 0), uploadedBytes: 0, completedFiles: 0,
      clipboardOrigin: options.clipboardOrigin || destination === 'clipboard',
      download: destination === 'download', handle: options.handle, sendOnly: !!options.sendOnly,
      state: 'preparing', controller: new AbortController(), retry: 0, registering: false,
      active: 0, nextItem: 0, lastSample: now, sampleBytes: 0, speedBps: 0, since: Date.now(),
      safe: true, sealed: false, created: false, manager: this, showInQueue: true,
    };
    const drop = options.autoPaste;
    job.spec = { destination, count: items.length, total: job.totalBytes, ticket: options.ticket,
      path: options.destPath, focus: options.focus, sendOnly: job.sendOnly, token: options.token,
      drop: drop ? { x: drop.x, y: drop.y } : undefined };
    this.jobs.set(job.id, job);
    this.publish();
    this.pump();
    return job;
  }

  publish() { this.render(Array.from(this.jobs.values()), this.locked); }

  setLocked(on, suspend = false) {
    this.locked = on;
    for (const job of this.jobs.values()) {
      job.safe = job.confirm = false;
      if (terminal.has(job.state)) continue;
      if (on && suspend && !waiting.has(job.state)) this.wait(job, 'unlock');
      if (on && job.state === 'network') this.wait(job, 'unlock');
      if (!on && job.login !== this.login()) {
        job.rotate = true;
        if (!waiting.has(job.state) || job.state === 'unlock' || job.state === 'network') this.retryNow(job);
      } else if (!on && job.state === 'unlock') this.retryNow(job);
    }
    this.publish();
  }

  policy(send, receive) {
    this.invalidateGesture();
    for (const job of this.jobs.values()) {
      if ((!send && job.clipboardOrigin) || (!receive && job.download)) this.cancel(job);
    }
  }

  invalidateGesture() {
    for (const job of this.jobs.values()) job.safe = job.confirm = false;
  }

  wake() {
    if (this.locked) return;
    for (const job of this.jobs.values()) {
      if (job.state === 'network') this.retryNow(job);
    }
  }

  wait(job, state) {
    clearTimeout(job.timer);
    job.safe = job.confirm = false;
    job.state = state;
    job.controller.abort();
    this.publish();
  }

  pause(job) {
    if (terminal.has(job.state) || this.locked || job.closing) return;
    this.wait(job, 'paused');
    if (job.created) {
      job.pauseRequest = this.send(job, 'pause', { signal: AbortSignal.timeout(5000) }).catch(() => {});
      job.needResume = true;
    }
  }

  retryNow(job) {
    if (this.locked || terminal.has(job.state)) return;
    clearTimeout(job.timer);
    job.controller.abort();
    job.controller = new AbortController();
    job.state = 'checking';
    job.checking = true;
    for (const item of job.items) if (!item.done && item.started) item.probe = true;
    this.publish();
    this.pump();
  }

  async action(job) {
    if (this.locked) return;
    if (job.state === 'ready') {
      if (!this.canSend() || !this.current()) return this.notify('ready');
      job.confirm = true;
      job.confirmSession = this.current();
      job.confirmInteraction = this.interaction();
    } else if (job.state === 'source') {
      const item = job.missing;
      const picker = document.createElement('input');
      picker.type = 'file';
      picker.onchange = async () => {
        try {
          if (job.state !== 'source' || this.locked) return;
          const file = picker.files[0];
          if (!await verifyReplacement(item, file)) return this.notify('mismatch');
          if (job.state !== 'source' || this.locked || !window.confirm(this.sourcePrompt)) return;
          item.file = file;
          this.retryNow(job);
        } catch { this.notify('mismatch'); }
      };
      picker.click();
      return;
    } else if (job.state === 'save') {
      try {
        const handle = await window.showSaveFilePicker({ suggestedName: job.topLevelNames[0].name });
        if (job.state !== 'save' || this.locked) return;
        void job.writer?.abort().catch(() => {});
        job.handle = handle;
        job.uploadedBytes = job.sampleBytes = 0;
        job.writer = null;
      } catch { return; }
    } else if (!waiting.has(job.state)) return this.pause(job);
    this.retryNow(job);
  }

  cancel(job, exiting = false) {
    clearTimeout(job.dismiss);
    if (!terminal.has(job.state)) {
      this.wait(job, 'cancelled');
      void job.writer?.abort().catch(() => {});
      if (job.key) {
        job.login = this.login() || job.login;
        void this.send(job, 'cancel', { keepalive: exiting, signal: AbortSignal.timeout(5000) }).catch(() => {});
      }
    }
    this.jobs.delete(job.id);
    this.publish();
  }

  cancelAll() { for (const job of this.jobs.values()) this.cancel(job, true); }

  fail(job, error) {
    const status = error.status;
    job.confirm = false;
    if ([400, 403, 404, 410, 412, 413, 416, 422].includes(status) || Date.now() - job.since > 1800000) {
      this.wait(job, [400, 412, 413, 416, 422].includes(status) ? 'invalid' : 'expired');
      void job.writer?.abort().catch(() => {});
      if (status !== 403 && status !== 410) void this.send(job, 'cancel', { signal: AbortSignal.timeout(5000) }).catch(() => {});
      this.release(job);
      return;
    }
    if (status === 'manual') return this.wait(job, 'ready');
    if (status === 'save' || status === 'source') return this.wait(job, status);
    if (status === 507 || status === 424) return this.wait(job, status === 507 ? 'space' : 'target');
    if (this.locked || status === 423) return this.wait(job, 'unlock');
    if (status === 401 && job.login === this.login() && job.retry > 2) {
      this.wait(job, 'expired');
      void job.writer?.abort().catch(() => {});
      this.release(job);
      return;
    }
    this.wait(job, 'network');
    const seconds = Math.max(error.retry || 0, Math.min(15, 2 ** Math.min(4, job.retry++)) * (0.9 + this.random() * 0.2));
    job.timer = setTimeout(() => this.retryNow(job), seconds * 1000);
  }

  release(job) {
    for (const item of job.items) item.file = null;
    job.key = job.nextKey = job.spec = job.handle = job.writer = null;
  }

  // Registration is independent of the two data slots. Every accepted batch
  // includes its queued siblings. No UI reset is able to abort sealed bytes.
  pump() {
    const rows = Array.from(this.jobs.values());
    const runnable = job => !waiting.has(job.state) && !terminal.has(job.state) && !job.registering;
    for (const job of rows) {
      if (runnable(job) && !job.active && (!job.sealed || job.checking)) this.run(job, null);
    }
    // Round-robin across batches at block boundaries. A large file must
    // never let later sealed batches expire while occupying both slots.
    let idle = 0;
    while (this.workers < 2 && idle < rows.length) {
      const index = (this.cursor || 0) % rows.length;
      const job = rows[index];
      this.cursor = index + 1;
      idle++;
      if (!runnable(job) || !job.sealed || job.checking || job.active >= 2) continue;
      if (job.completedFiles === job.items.length) {
        if (!job.active) this.run(job, 'finish');
        continue;
      }
      while (job.nextItem < job.items.length && job.items[job.nextItem].done) job.nextItem++;
      let indexInBatch = job.nextItem;
      while (indexInBatch < job.items.length && (job.items[indexInBatch].busy || job.items[indexInBatch].done)) indexInBatch++;
      const item = job.items[indexInBatch];
      if (!item) continue;
      item.busy = true;
      this.run(job, item);
      idle = 0;
    }
  }

  run(job, item) {
    const control = job.controller;
    const registration = !item;
    if (registration) job.registering = true;
    else { job.active++; this.workers++; }
    const doWork = async () => {
      if (registration) return this.prepare(job, control.signal);
      if (item === 'finish') return this.finish(job, control.signal);
      if (job.download) return this.download(job, item, control.signal);
      return this.upload(job, item, control.signal);
    };
    doWork().catch(error => {
      if (control.signal.aborted) return;
      if (error.status === 'source') job.missing = item;
      this.fail(job, error);
    }).finally(() => {
      if (registration) job.registering = false;
      else {
        if (item !== 'finish') item.busy = false;
        job.active--;
        this.workers--;
      }
      this.pump();
    });
  }

  created(job, state) {
    job.created = true;
    if (job.download) {
      check(state.sealed && Number.isSafeInteger(state.size) && state.size >= 0 && state.tag);
      job.sealed = true;
      job.tag = state.tag;
      job.totalBytes = job.items[0].size = state.size;
    }
  }

  async prepare(job, signal) {
    const query = { session: job.session };
    await job.pauseRequest;
    signal.throwIfAborted();
    if (job.rotate && job.createSent) {
      job.login = this.login();
      job.nextKey ||= newKey();
      const state = await this.send(job, 'resume', { headers: { 'X-Transfer-Next': job.nextKey }, signal });
      signal.throwIfAborted();
      job.key = job.nextKey;
      job.nextKey = null;
      job.rotate = job.needResume = false;
      if (!job.created) this.created(job, state);
      job.delivered ||= state.delivered;
    } else if (job.needResume) {
      await this.send(job, 'resume', { signal });
      job.needResume = false;
    }
    signal.throwIfAborted();
    if (!job.created) {
      job.login = this.login();
      job.rotate = false;
      job.createSent = true;
      const state = await this.send(job, 'create', { query, data: job.spec, signal });
      signal.throwIfAborted();
      this.created(job, state);
    }
    if (!job.sealed) {
      for (let i = 0; i < job.items.length; i += 128) {
        signal.throwIfAborted();
        const page = job.items.slice(i, i + 128).map(row => ({ path: row.relPath, directory: !!row.isDir, size: row.size }));
        const reply = await this.send(job, 'manifest', { query: { ...query, start: i }, data: page, signal });
        check(reply.sealed || reply.count >= i + page.length);
        if (reply.sealed) break;
      }
      signal.throwIfAborted();
      const reply = await this.send(job, 'seal', { query, signal });
      check(reply.sealed && reply.count === job.items.length);
      job.sealed = true;
    } else if (job.checking) {
      const state = await this.send(job, 'status', { signal });
      check(state.sealed);
      job.delivered ||= state.delivered;
      if (job.download && !state.finished) check(state.tag === job.tag && state.size === job.totalBytes);
      if (state.paused) await this.send(job, 'resume', { signal });
    }
    signal.throwIfAborted();
    job.nextItem = 0;
    job.checking = false;
    job.state = 'running';
    this.publish();
  }

  progress(job, bytes, completed) {
    job.uploadedBytes += bytes;
    if (completed) job.completedFiles++;
    const now = performance.now();
    if (now - job.lastSample > 500) {
      job.speedBps = (job.uploadedBytes - job.sampleBytes) * 1000 / (now - job.lastSample);
      job.lastSample = now;
      job.sampleBytes = job.uploadedBytes;
    }
    if (bytes || completed) {
      job.since = Date.now();
      job.retry = 0;
    }
    this.publish();
  }

  async upload(job, item, signal) {
    const query = { item: item.index };
    item.started = true;
    const accept = receipt => {
      const before = item.offset;
      reconcile(item, receipt);
      this.progress(job, item.offset - before, item.done);
    };
    if (item.probe) {
      const state = await this.send(job, 'status', { query, signal });
      signal.throwIfAborted();
      accept(state);
    }
    if (item.offset < item.size) {
      signal.throwIfAborted();
      const bytes = await read(item, item.offset);
      const digest = await hash(bytes);
      const chain = await extend(item.chain, digest);
      signal.throwIfAborted();
      item.pending = { offset: item.offset + bytes.byteLength, chain };
      const receipt = await this.send(job, 'chunk', { query, data: bytes, signal, headers: {
        'X-Transfer-Offset': String(item.offset), 'X-Transfer-SHA256': digest, 'X-Transfer-Chain': chain,
      } });
      signal.throwIfAborted();
      check(receipt.offset === item.pending.offset);
      accept(receipt);
      if (item.offset < item.size) return;
    }
    if (item.done) return;
    signal.throwIfAborted();
    const receipt = await this.send(job, 'complete', { query, signal, headers: {
      'X-Transfer-Offset': String(item.offset), 'X-Transfer-Chain': item.chain,
    } });
    signal.throwIfAborted();
    check(receipt.done);
    accept(receipt);
  }

  async download(job, item, signal) {
    if (!job.writer) {
      try { job.writer = await job.handle.createWritable(); }
      catch { throw failure('save'); }
      if (job.state === 'cancelled') await job.writer.abort();
    }
    if (job.uploadedBytes < job.totalBytes) {
      signal.throwIfAborted();
      const start = job.uploadedBytes, end = Math.min(start + BLOCK, job.totalBytes) - 1;
      const data = await this.send(job, 'range', { signal, headers: { Range: 'bytes=' + start + '-' + end, 'If-Range': job.tag } });
      signal.throwIfAborted();
      try { await job.writer.write({ type: 'write', position: start, data }); }
      catch { throw failure('save'); }
      this.progress(job, data.byteLength, false);
      if (job.uploadedBytes < job.totalBytes) return;
    }
    signal.throwIfAborted();
    job.closing = true;
    try { await job.writer.close(); }
    catch { throw failure('save'); }
    finally { job.closing = false; }
    job.writer = null;
    item.done = true;
    this.progress(job, 0, true);
  }

  async finish(job, signal) {
    if (job.destination === 'clipboard' && !job.delivered) {
      const session = this.current(), manual = job.confirm;
      const matches = manual ? session === job.confirmSession && this.interaction() === job.confirmInteraction
        : job.safe && job.session === session && this.interaction() === job.interaction;
      job.confirm = false;
      if (!matches || !session || this.locked || !this.canSend()) throw failure('manual');
      // Never replay a paste after an ambiguous response. A status read can
      // acknowledge delivery, otherwise a fresh click and session are required.
      job.safe = false;
      try {
        const result = await this.send(job, 'deliver', { query: { session, confirm: manual ? 1 : 0 }, signal });
        check(result.delivered);
        job.delivered = true;
        job.pasted = result.pending ? 'pending' : result.dropped || result.pasted;
      } catch (error) {
        if (error.status === 409) throw failure('manual');
        throw error;
      }
    }
    signal.throwIfAborted();
    // Per-file receipts, confirmed delivery or local close already committed
    // all user-visible effects. Losing the cleanup reply cannot undo them.
    void this.send(job, 'finish', { signal: AbortSignal.timeout(10000) }).catch(() => {});
    job.state = 'done';
    this.release(job);
    this.publish();
    job.dismiss = setTimeout(() => this.cancel(job), 5000);
  }
}
