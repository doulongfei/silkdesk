export const textLimit = 2 * 1024 * 1024;
export const pngLimit = 20 * 1024 * 1024;
export const bytes = s => new TextEncoder().encode(s || '').length;

export function mimeToExt(type) {
  const sub = String(type || '').toLowerCase().split('/')[1]?.split(';')[0]?.split('+')[0] || '';
  if (sub === 'jpeg') return 'jpg';
  if (/^[a-z0-9]+$/.test(sub)) return sub;
  return 'png';
}

export function extractClipboardData(dt) {
  if (!dt) return { kind: 'empty' };
  // Clipboard event handles are valid only during dispatch.
  const items = Array.from(dt.items || []).filter(item => item.kind === 'file');
  const entries = items.map(item => item.webkitGetAsEntry?.()).filter(Boolean);
  const rawFiles = Array.from(dt.files || []);
  if (!rawFiles.length) {
    for (const item of items) {
      const f = item.getAsFile?.();
      if (f) rawFiles.push(f);
    }
  }
  if (entries.length && entries.length !== items.length && entries.some(e => e.isDirectory)) return { kind: 'unsupported' };
  if (entries.some(e => e.isDirectory)) return { kind: 'files', entries, files: rawFiles };
  const first = rawFiles[0];
  if (rawFiles.length === 1 && first.type === 'image/png' &&
      (!first.name || (first.name === 'image.png' && !entries.length))) {
    return { kind: 'image', blob: first };
  }
  if (rawFiles.length) {
    const ts = Date.now();
    const files = rawFiles.map((file, i) => {
      if (file.name && file.name.trim()) return file;
      const ext = mimeToExt(file.type);
      const suffix = rawFiles.length > 1 ? `-${i + 1}` : '';
      return new File([file], `clipboard-${ts}${suffix}.${ext}`, {
        type: file.type,
        lastModified: file.lastModified,
      });
    });
    return { kind: 'files', files };
  }
  const html = dt.getData('text/html');
  const text = dt.getData('text/plain');
  if (html) return { kind: 'html', html, text };
  if (text) return { kind: 'text', text };
  return { kind: 'empty' };
}

// Parse into inert template contents and rebuild only supported structure.
// No scripts, styling, embedded content, event attributes or external images.
export function cleanHTML(source) {
  if (!source || bytes(source) > textLimit || !globalThis.document?.createElement) return '';
  const template = document.createElement('template');
  template.innerHTML = source;
  const safe = document.createElement('div');
  const allowed = new Set('a b strong i em u s sub sup p span div br pre code blockquote ol ul li h1 h2 h3 h4 h5 h6 table thead tbody tr th td hr'.split(' '));
  function append(node, parent, depth) {
    if (depth > 48) throw Error('HTML nesting limit');
    if (node.nodeType === 3) { parent.append(document.createTextNode(node.data)); return; }
    if (node.nodeType !== 1) return;
    const tag = node.localName;
    if (/^(script|style|object|iframe|template|noscript|svg|math|head)$/i.test(tag)) return;
    const container = allowed.has(tag) ? document.createElement(tag) : parent;
    if (container !== parent) {
      const href = node.getAttribute('href');
      if (tag === 'a' && /^https?:\/\//i.test(href)) container.setAttribute('href', href);
      parent.append(container);
    }
    for (const child of node.childNodes) append(child, container, depth + 1);
  }
  try {
    for (const child of template.content.childNodes) append(child, safe, 0);
    return safe.textContent && bytes(safe.innerHTML) <= textLimit ? safe.innerHTML : '';
  } catch { return ''; }
}

export async function readLocalClipboard() {
  const cb = navigator.clipboard;
  if (!cb?.read && !cb?.readText) throw Error('Clipboard unavailable');
  if (cb?.read) {
    const items = await cb.read();
    for (const item of items) {
      if (item.types.includes('image/png')) return { kind: 'image', blob: await item.getType('image/png') };
      const readText = async type => item.types.includes(type) ? (await item.getType(type)).text() : '';
      const text = await readText('text/plain');
      const html = await readText('text/html');
      if (html || text) return { kind: html ? 'html' : 'text', text, html };
    }
  }
  const text = await cb?.readText?.();
  return text ? { kind: 'text', text } : { kind: 'empty' };
}

// Keep only a fingerprint in memory. Compare the plain representation even
// if the browser rewrote rich markup when saving to its native clipboard.
export async function clipboardSignature(data) {
  let input;
  if (data?.kind === 'image' && data.blob?.size <= pngLimit) {
    input = await data.blob.arrayBuffer();
  } else if (data?.kind === 'files') {
    input = new TextEncoder().encode(JSON.stringify(data.files.map(f => [f.name, f.size, f.lastModified])));
  } else if (data?.text || data?.html) {
    input = new TextEncoder().encode((data.text || data.html).replace(/\r\n/g, '\n'));
    if (input.length > textLimit) return null;
  } else return null;
  if (!globalThis.crypto?.subtle) return null;
  const digest = await crypto.subtle.digest('SHA-256', input);
  return (data.kind === 'html' ? 'text' : data.kind) + ':' + Array.from(new Uint8Array(digest)).join('.');
}

export function copyTextViaExecCommand(text) {
  if (typeof document === 'undefined' || typeof document.execCommand !== 'function' || typeof document.createElement !== 'function') {
    return false;
  }
  const ta = document.createElement('textarea');
  ta.value = text;
  ta.setAttribute?.('readonly', '');
  ta.style.cssText = 'position:fixed;left:-9999px;top:0;width:1px;height:1px;opacity:0;pointer-events:none;font-size:16px';
  document.body.append(ta);
  ta.focus?.({ preventScroll: true });
  ta.select?.();
  ta.setSelectionRange?.(0, text.length);
  let ok = false;
  try {
    ok = Boolean(document.execCommand('copy'));
  } catch {}
  ta.value = '';
  ta.remove?.();
  return ok;
}

export async function copyTextToClipboard(text) {
  if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch {}
  }
  return copyTextViaExecCommand(text);
}
