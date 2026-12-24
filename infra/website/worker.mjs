// The old Pages origin remains the update server for installed Beta 1 clients.
// Only public files are mirrored. Never relay incoming headers or arbitrary paths.
const host = 'silkdesk.doufei.eu.org';
const origin = 'https://git.doufei.eu.org/silkdesk';
const files = new Map([
  ['/', 'text/html'],
  ['/icon.svg', 'image/svg+xml'],
  ['/updates/beta.json', 'application/json'],
  ['/updates/stable.json', 'application/json'],
]);

function error(status, more = {}) {
  return new Response(null, {status, headers: {'Cache-Control': 'no-store', ...more}});
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (url.host !== host) return error(404);
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return error(405, {Allow: 'GET, HEAD'});
    }
    const path = url.pathname === '/index.html' ? '/' : url.pathname;
    const type = files.get(path);
    if (!type) return error(404);
    if (url.protocol !== 'https:' || path !== url.pathname) {
      return Response.redirect('https://' + host + path, 308);
    }
    try {
      const response = await fetch(origin + path, {
        method: request.method, redirect: 'manual', cache: 'no-store',
        headers: {Accept: type},
      });
      const mime = (response.headers.get('Content-Type') || '').split(';')[0].trim().toLowerCase();
      if (response.status !== 200 || mime !== type) {
        await response.body?.cancel();
        console.warn(JSON.stringify({path, status: response.status, reason: 'unexpected origin response'}));
        return error(502);
      }
      return new Response(request.method === 'HEAD' ? null : response.body, {
        headers: {
          'Content-Type': type + '; charset=utf-8',
          'Cache-Control': type === 'application/json' ? 'no-store, no-transform' : 'no-cache, no-transform',
          'Content-Security-Policy': "frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'",
          'Referrer-Policy': 'no-referrer',
          'X-Content-Type-Options': 'nosniff',
          'Permissions-Policy': 'camera=(), microphone=(), geolocation=(), display-capture=()',
          'Strict-Transport-Security': 'max-age=86400',
        },
      });
    } catch {
      console.warn(JSON.stringify({path, reason: 'origin unavailable'}));
      return error(502);
    }
  },
};
