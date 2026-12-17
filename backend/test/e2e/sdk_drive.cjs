'use strict';
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const { Bot, miniLogin } = require('../../developers/sdk/hushavia.cjs');

module.exports = async function run(data) {
  if (!['localhost', '127.0.0.1'].includes(new URL(data.base).hostname)) return;
  const original = global.fetch;
  try {
    global.fetch = (url, args) => {
      assert.equal(new URL(url).origin, 'https://hushavia.com');
      return original(data.base + new URL(url).pathname, args);
    };
    const bot = new Bot(data.limited);
    assert.equal((await bot.call('profile.get')).username, 'web_console_check_bot');
    await assert.rejects(bot.call('events.poll'), { status: 403, code: 'insufficient_scope' });
  } finally { global.fetch = original; }
  const seen = new Set();
  const login = raw => miniLogin(raw, data.key, async id => !seen.has(id) && !!seen.add(id));
  assert.equal(await login(data.raw + '&chat_id=10'), null);
  assert.equal(await login(data.raw + '&user=other'), null);
  assert.equal(String((await login(data.raw)).id), String(data.user));
  assert.equal(await login(data.raw), null);
  execFileSync('python3', [require('node:path').join(__dirname, 'sdk_drive.py')], {
    input: JSON.stringify(data), timeout: 20000,
  });
  console.log('PASS Python and Node SDKs: scoped API calls and single-use Mini App login');
};
