'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { inviteCode } = require('../src/utils/crypto');

test('invite codes are short, readable and random', () => {
  const seen = new Set();
  for (let i = 0; i < 500; i++) {
    const c = inviteCode();
    assert.match(c, /^[a-hjkmnp-z]{3}-[a-hjkmnp-z]{4}-[a-hjkmnp-z]{3}$/);
    seen.add(c);
  }
  assert.equal(seen.size, 500);
});

test('short links open the app; the older forms still work', async (t) => {
  const server = require('../src/app').createApp().listen(0, '127.0.0.1');
  await require('node:events').once(server, 'listening');
  t.after(() => { server.close(); server.closeAllConnections(); });
  const base = `http://127.0.0.1:${server.address().port}`;
  const page = async (p) => { const r = await fetch(base + p); assert.equal(r.status, 200, p); return r.text(); };
  assert.ok((await page('/i/kmx-pqrt-wzn')).includes('hushavia://join/kmx-pqrt-wzn'));
  assert.ok((await page('/join/kmx-pqrt-wzn')).includes('hushavia://join/kmx-pqrt-wzn'));
  assert.ok((await page('/@outlookfx')).includes('hushavia://c/outlookfx'));
  assert.ok((await page('/@outlookfx/12')).includes('hushavia://c/outlookfx'));
  assert.ok((await page('/c/outlookfx')).includes('hushavia://c/outlookfx'));
  assert.ok(!(await page('/i/<script>')).includes('<script>'));
});
