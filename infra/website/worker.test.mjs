import {test} from 'node:test';
import {strict as assert} from 'node:assert';
import {readFileSync} from 'node:fs';
import worker from './worker.mjs';

const site = 'https://silkdesk.doufei.eu.org';
const origin = 'https://git.doufei.eu.org/silkdesk';
const run = (path, options) => worker.fetch(new Request(site + path, options));
test('allow only the public site paths on the canonical host', async t => {
  const f = t.mock.method(globalThis, 'fetch', () => assert.fail('unexpected origin request'));
  for (const path of ['/api/status','/silkdesk/','//other.test/','/updates/beta.json/','/%2f..%2f']) {
    assert.equal((await run(path)).status, 404);
  }
  assert.equal((await worker.fetch(new Request('https://other.test/'))).status, 404);
  assert.equal((await run('/', {method: 'POST'})).status, 405);
  assert.equal((await run('/index.html')).headers.get('location'), site + '/');
  assert.equal((await worker.fetch(new Request('http://silkdesk.doufei.eu.org/'))).status, 308);
  assert.equal(f.mock.callCount(), 0);
});
test('only fetch static Pages files and preserve signed bytes', async t => {
  for (const [path, mime] of [['/', 'text/html'], ['/icon.svg', 'image/svg+xml'],
    ['/updates/beta.json','application/json'], ['/updates/stable.json','application/json']]) {
    const bytes = readFileSync(new URL('../../site' + (path === '/' ? '/index.html' : path), import.meta.url));
    const f = t.mock.method(globalThis, 'fetch', async (url, init) => {
      assert.equal(url, origin + path);
      assert.deepEqual(init.headers, {Accept:mime});
      assert.equal(init.redirect, 'manual');
      return new Response(init.method === 'HEAD' ? null : bytes, {
        headers: {'Content-Type': mime + '; charset=utf-8', 'Set-Cookie':'unused=1'},
      });
    });
    const got = await run(path + '?ignored=true', {headers: {Cookie:'ignored=1', Authorization:'ignored'}});
    assert.equal(got.status, 200);
    assert.equal(got.headers.get('set-cookie'), null);
    assert.deepEqual(Buffer.from(await got.arrayBuffer()), bytes);
    const head = await run(path, {method:'HEAD'});
    assert.equal(head.status, 200);
    assert.equal(head.body, null);
    f.mock.restore();
  }
});
test('do not publish redirects or error pages in place of signed metadata', async t => {
  t.mock.method(console, 'warn', () => {});
  for (const reply of [Response.redirect(site), new Response('HTML', {headers:{'Content-Type':'text/html'}})]) {
    const f = t.mock.method(globalThis, 'fetch', async () => reply);
    assert.equal((await run('/updates/beta.json')).status, 502);
    f.mock.restore();
  }
});
