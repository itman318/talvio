'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');

const host = 'https://example.test';
const source = fs.readFileSync(path.join(__dirname, '../web-client/sw.js'), 'utf8');

function worker({ keys = [], network } = {}) {
  const callbacks = {};
  const removed = [];
  const saved = [];
  const items = new Map();
  const key = (req) => typeof req === 'string' ? new URL(req, host + '/web/').href : req.url;
  const cache = {
    match: async (req) => items.get(key(req))?.clone(),
    put: async (req, value) => { saved.push(key(req)); items.set(key(req), value); },
  };
  vm.runInNewContext(source, {
    URL, Response,
    location: { origin: host },
    self: { registration: { scope: host + '/web/' }, addEventListener: (name, fn) => { callbacks[name] = fn; }, clients: { claim: () => {} } },
    caches: { keys: async () => keys, delete: async (k) => removed.push(k), open: async () => cache, match: cache.match },
    fetch: network || (async () => { throw new Error('offline'); }),
  });
  return {
    items, removed, saved,
    fetch(p, mode = 'same-origin') {
      let response;
      callbacks.fetch({ request: { url: new URL(p, host).href, method: 'GET', mode }, respondWith(promise) { response = promise; } });
      return response;
    },
    async activate() { let work; callbacks.activate({ waitUntil(p) { work = p; } }); await work; },
  };
}

test('a failed shell request does not poison a working offline copy', async () => {
  let online = true;
  const w = worker({ network: async () => {
    if (online) return new Response('maintenance', { status: 503 });
    throw new Error('offline');
  } });
  w.items.set(host + '/web/app.js', new Response('working app'));
  assert.equal((await w.fetch('/web/app.js')).status, 503);
  online = false;
  assert.equal(await (await w.fetch('/web/app.js')).text(), 'working app');
  assert.deepEqual(w.saved, []);
});

test('an unavailable JavaScript file gets a network error, not homepage HTML', async () => {
  const w = worker();
  w.items.set(host + '/web/index.html', new Response('offline shell'));
  assert.equal((await w.fetch('/web/app.js')).type, 'error');
  assert.equal(await (await w.fetch('/web/', 'navigate')).text(), 'offline shell');
});

test('only the known app shell participates; other files and API traffic pass through', async () => {
  const w = worker();
  assert.equal(w.fetch('/web/user-data'), undefined);
  assert.equal(w.fetch('/web/app.js?arbitrary=user-data'), undefined);
  assert.equal(w.fetch('/api/chats'), undefined);
  assert.equal(w.fetch('https://elsewhere.test/web/app.js'), undefined);
});

test('activating a new shell keeps other apps’ caches on the same origin', async () => {
  // the current shell cache (whatever version sw.js is on) stays; older versions go
  const current = /const CACHE = '([^']+)'/.exec(require('fs').readFileSync(require('path').join(__dirname, '..', 'web-client', 'sw.js'), 'utf8'))[1];
  const w = worker({ keys: ['hushavia-web-v1', current, 'another-app', 'hushavia-uploads'] });
  await w.activate();
  assert.deepEqual(w.removed, ['hushavia-web-v1']);
});

test('a successful shell fetch is available subsequently offline', async () => {
  let online = true;
  const w = worker({ network: async () => {
    if (online) return new Response('fresh CSS');
    throw new Error('offline');
  } });
  assert.equal(await (await w.fetch('/web/web.css')).text(), 'fresh CSS');
  online = false;
  assert.equal(await (await w.fetch('/web/web.css')).text(), 'fresh CSS');
});
