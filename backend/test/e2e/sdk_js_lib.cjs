'use strict';
/**
 * The official Node.js library (backend/developers/sdk/js) against the disposable local server:
 * a person writes to the bot and taps its buttons through the app's own API; the handlers answer.
 * Env: BOT_TOKEN (classic → native key), TEST_USER_ID, TEST_CHAT_ID.
 */
const assert = require('assert/strict');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

process.env.HUSHAVIA_API_BASE = 'http://localhost:4000';
const hushavia = require(path.join(__dirname, '../../developers/sdk/js'));

const [botId, secret] = process.env.BOT_TOKEN.split(':');
const KEY = `hsv_${botId}_${secret}`;
const CHAT = Number(process.env.TEST_CHAT_ID);
const USER = process.env.TEST_USER_ID;
const userToken = JSON.parse(fs.readFileSync('drive-state.json', 'utf8')).tokens[USER];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function app(method, url, body) {
  const r = await fetch(`http://127.0.0.1:4000/api${url}`, { method, headers: { authorization: `Bearer ${userToken}`, 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(`${url}: ${r.status} ${JSON.stringify(j)}`);
  return j;
}
const botMessages = async () => (await app('GET', `/chats/${CHAT}/messages?limit=40`)).messages.filter((m) => String(m.sender_id) === botId);
async function waitFor(check, what, ms = 12000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { const got = await check(); if (got) return got; await sleep(400); }
  throw new Error('timed out waiting for ' + what);
}

(async () => {
  assert.throws(() => new hushavia.Bot('nope'));
  const bot = new hushavia.Bot(KEY);
  let errors = 0, recovered = false;
  bot.command('start', (msg) => { assert.equal(msg.args, 'from-js'); return msg.reply('Hello from Node', { buttons: [[['Signals', 'js:signals'], ['Item 3', 'js-item:3']]] }); });
  bot.button('js:signals', async (p) => { await p.answer('Loading'); await p.edit('Node edit: Gold Sell 3711'); });
  bot.button({ prefix: 'js-item:' }, (p) => p.send('Node picked ' + p.data.split(':')[1]));
  bot.message(/\bmarco\b/i, async (m) => { await bot.typing(m.chatId); await m.answer('polo'); });
  bot.message(() => { if (!errors) throw new Error('retry a temporary handler failure'); recovered = true; });
  bot.catch(() => { errors += 1; });

  const me = await bot.getMe();
  assert.ok(me.username);
  await bot.setCommands({ start: 'Begin', help: 'How it works' });
  assert.deepEqual((await bot.call('commands.get')).map((c) => c.name), ['start', 'help']);

  const polling = bot.startPolling({ wait: 2 });
  await sleep(500);
  await app('POST', `/chats/${CHAT}/messages`, { text: '/start from-js' });
  const hello = await waitFor(async () => (await botMessages()).find((m) => m.text === 'Hello from Node'), 'the welcome');
  await app('POST', `/messages/${hello.id}/callback`, { data: 'js:signals' });
  await waitFor(async () => (await botMessages()).some((m) => m.id === hello.id && m.text === 'Node edit: Gold Sell 3711'), 'the edit');
  await app('POST', `/messages/${hello.id}/callback`, { data: 'js-item:3' });
  await waitFor(async () => (await botMessages()).some((m) => m.text === 'Node picked 3'), 'the prefix button');
  await app('POST', `/chats/${CHAT}/messages`, { text: 'Marco?' });
  await waitFor(async () => (await botMessages()).some((m) => m.text === 'polo'), 'polo');
  await app('POST', `/chats/${CHAT}/messages`, { text: 'anything' });
  await waitFor(async () => recovered && errors === 1, 'the error handler');

  const png = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da63f8ffff3f0005fe02fea7d6a4c40000000049454e44ae426082', 'hex');
  const sent = await bot.sendPhoto(CHAT, png, 'A photo from Node', { filename: 'dot.png' });
  assert.equal(sent.attachment.kind, 'photo');
  assert.ok((await bot.download(sent.attachment.file_id)).length > 0);
  const album = await bot.sendAlbum(CHAT, [{ type: "photo", file: png, filename: "dot.png" },
    { type: "photo", media: sent.attachment.file_id }]);
  assert.ok(album[0].album && album[0].album === album[1].album);
  const live = await bot.sendPlace(CHAT, 24.86, 67.0, 'Office', { liveMinutes: 15 });
  assert.ok(live.place.live_until);
  assert.equal((await bot.updatePlace(CHAT, live.id, 24.9, 67.1)).place.lat, 24.9);
  await bot.stopPlace(CHAT, live.id);
  const dice = await bot.sendDice(CHAT, '🎯');
  assert.ok(dice.dice.emoji === '🎯' && dice.dice.value >= 1 && dice.dice.value <= 6);
  assert.equal((await bot.call('conversation.size', { to: CHAT })).members, 2);
  await assert.rejects(bot.call('message.send', { to: CHAT }), (e) => e instanceof hushavia.APIError && e.status === 400);

  const body = Buffer.from('{"event_id":1,"kind":"unknown"}');
  const sig = 'sha256=' + crypto.createHmac('sha256', 's3cret').update(body).digest('hex');
  assert.ok(hushavia.verifyHook(body, sig, 's3cret'));
  assert.ok(!hushavia.verifyHook(body, sig, 'other'));
  assert.equal(await bot.handleWebhook(body, sig, 's3cret'), true);
  assert.equal(await bot.handleWebhook(body, 'sha256=00', 's3cret'), false);

  bot.stop();
  await Promise.race([polling, sleep(15000)]);
  console.log('PASS hushavia (node library)', hushavia.version); // eslint-disable-line no-console
})().catch((e) => { console.error(e); process.exit(1); }); // eslint-disable-line no-console
