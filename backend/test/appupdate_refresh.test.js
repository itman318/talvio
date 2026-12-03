'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

const worker = fs.readFileSync(path.join(__dirname, '../src/services/appupdate.service.js'), 'utf8');
const apk = { name: 'hushavia.apk', browser_download_url: 'https://example.test/a', size: 120 };
function service(fetch, disk = () => { throw new Error('no manifest'); }) {
  let time = 1_000_000;
  const mod = { exports: {} };
  vm.runInNewContext(worker, {
    module: mod, fetch, AbortSignal, Date: { now: () => time },
    process: { env: { APP_UPDATE_MIN_BUILD: '0', APP_UPDATE_MAX_BUILD: '0' } },
    require: (id) => ({ fs: { readFileSync: disk, existsSync: () => true }, path,
      '../config': { downloadDir: '/not-real' },
      './settings.service': { get: async () => '' } })[id],
  });
  return { ...mod.exports, advance: (ms) => {time += ms;} };
}
const response = (num, assets = [apk]) => ({ ok: true, json: async () => ({ name: '#' + num, assets }) });

test('simultaneous update checks share one release lookup', async () => {
  let calls = 0;
  let finish;
  const pending = new Promise((r) => { finish = r; });
  const s = service(async () => { calls++; return pending; });
  const batch = [s.latest(), s.latest({ fresh: true }), s.latest()];
  finish(response(409));
  assert.deepEqual((await Promise.all(batch)).map((r) => r.build), [409, 409, 409]);
  assert.equal(calls, 1);
});

test('fresh checks cannot hammer a failed release lookup, then retry after cooldown', async () => {
  let calls = 0;
  const s = service(async () => {
    calls++;
    if (calls === 1) throw new Error('temporary outage');
    return response(409);
  });
  assert.equal(await s.latest({ fresh: true }), null);
  assert.equal(await s.latest({ fresh: true }), null);
  s.advance(59_999);
  assert.equal(await s.latest({ fresh: true }), null);
  assert.equal(calls, 1);
  s.advance(1);
  assert.equal((await s.latest({ fresh: true })).build, 409);
  assert.equal(calls, 2);
});

test('temporary fetch failure retains last known result; a later success refreshes it', async () => {
  let calls = 0;
  const s = service(async () => {
    calls++;
    if (calls === 2) return { ok: false, status: 503 };
    return response(calls === 1 ? 409 : 410);
  });
  assert.equal((await s.latest()).build, 409);
  s.advance(20_000);
  assert.equal((await s.latest({ fresh: true })).build, 409);
  s.advance(60_000);
  assert.equal((await s.latest()).build, 410);
});

test('an explicitly unsupported CPU is never offered the default ARM package', async () => {
  const s = service(async () => response(409));
  assert.equal((await s.check({ build: 408, abi: 'arm64-v8a' })).update, true);
  assert.equal((await s.check({ build: 408 })).update, true, 'legacy unspecified ABI');
  assert.equal((await s.check({ build: 408, abi: 'armeabi-v7a' })).update, false);
  assert.equal((await s.check({ build: 408, abi: 'riscv64' })).update, false);
});

test('a maintained server manifest has precedence and skips external lookup', async () => {
  const s = service(async () => { throw new Error('not used'); },
    () => JSON.stringify({ build: 407, files: { 'hushavia.apk': { file: 'hushavia-407.apk', size: 10 } } }));
  assert.equal((await s.latest({ fresh: true })).build, 407);
});

test('an incomplete release keeps the last usable update and retries after cooldown', async () => {
  let calls = 0;
  const s = service(async () => {
    calls++;
    if (calls === 2) return response(410, [{ name: 'hushavia.apk' }]);
    return response(calls === 1 ? 409 : 410);
  });
  assert.equal((await s.latest()).build, 409);
  s.advance(20_000);
  const update = await s.check({ build: 408, abi: 'arm64-v8a', fresh: true });
  assert.equal(update.latest_build, 409);
  assert.equal(update.url, apk.browser_download_url);
  s.advance(60_000);
  assert.equal((await s.latest()).build, 410);
});
