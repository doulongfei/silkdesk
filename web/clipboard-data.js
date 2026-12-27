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
  // Snapshot all native handles synchronously. ClipboardEvent's data store
  // cannot be revisited after awaiting network requests or previous input.
  const items = Array.from(dt.items || []).filter(item => item.kind === 'file');
  const listed = Array.from(dt.files || []);
  const entries = [], rawFiles = [];
  const unavailable = { kind: 'unavailable-files' };
  const read = fn => { try { return fn(); } catch { return null; } };
  const get = type => read(() => dt.getData?.(type)) || '';
  for (let i = 0; i < Math.max(items.length, listed.length); i++) {
    const item = items[i];
    const entry = read(() => item?.webkitGetAsEntry?.());
    const file = read(() => item?.getAsFile?.()) || (listed.length >= items.length && listed[i]);
    if (!entry?.isDirectory && !entry?.isFile && !file) return unavailable;
    if (file && !entry?.isDirectory) rawFiles.push(file);
    entries.push(entry || null);
  }
  if (entries.some(e => e?.isDirectory) || entries.length > rawFiles.length) {
    // A directory placeholder File is often empty. Only traverse real entries.
    if (entries.some(e => !e)) return unavailable;
    return { kind: 'files', entries, files: rawFiles };
  }
  const first = rawFiles[0];
  if (rawFiles.length === 1 && first.type === 'image/png' &&
      (!first.name || (first.name === 'image.png' && !entries.some(Boolean)))) {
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
  if (Array.from(dt.types || []).some(isFileType) || /^file:\/\//im.test(get('text/uri-list'))) return unavailable;
  const html = get('text/html');
  const text = get('text/plain');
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

const isFileType = type => /^(?:files|application\/(?:x-moz-file|octet-stream)|public\.file-url|text\/x-moz-url-data-file)$/i.test(type);

// Plain names are ambiguous (a browser may have stripped the file bytes).
// Keep plain text paste available. Never try to read paths from the host.
export function looksLikeFileList(text) {
  if (!text || text.length > 8192) return false;
  const lines = text.trim().split(/\r?\n/);
  return lines.every(line => /^(?:file:\/\/|[a-z]:[\\/]|\\\\|\/(?:Users|home|Volumes)\/)/i.test(line) ||
    /^[^\\/:*?"<>|\r\n]{1,245}\.(?:docx?|xlsx?|pptx?|pdf|zip|7z|rar|tar|gz|dmg|pkg|exe|msi|apk|iso|png|jpe?g|webp|gif|heic|svg|tiff?|bmp|mp[34]|mkv|mov|wav|csv|txt|md|rtf|json|xml|html?|bin|psd|ai|pages|key|numbers|js|ts|py|swift|rs|cpp|java|css|yaml|yml|sh|go|log|sql|c|h|mjs)$/i.test(line));
}

export async function readLocalClipboard() {
  const cb = navigator.clipboard;
  if (!cb?.read && !cb?.readText) throw Error('Clipboard unavailable');
  if (cb?.read) {
    const items = await cb.read();
    if (items.some(item => item.types.some(isFileType))) return { kind: 'unavailable-files' };
    for (const item of items) {
      if (item.types.includes('text/uri-list') &&
          /^file:\/\//im.test(await (await item.getType('text/uri-list')).text())) return { kind: 'unavailable-files' };
    }
    // Safari may put the plain representation in a separate item. Check all
    // file URLs first, and keep an image or a complete rich item intact.
    let html = '';
    for (const item of items) {
      if (!html && item.types.includes('image/png')) return { kind: 'image', blob: await item.getType('image/png') };
      const readText = async type => item.types.includes(type) ? (await item.getType(type)).text() : '';
      const text = await readText('text/plain').catch(() => '');
      if (text) {
        const rich = await readText('text/html').catch(() => '');
        return { kind: rich ? 'html' : 'text', text, html: rich };
      }
      if (!html) html = await readText('text/html').catch(() => '');
    }
    if (html) return { kind: 'html', text: '', html };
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
    input = new TextEncoder().encode(JSON.stringify((data.entries || data.files).map(f => [f.name, f.size, f.lastModified, f.isDirectory])));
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
