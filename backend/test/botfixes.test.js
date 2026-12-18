'use strict';

/** Bot platform deep check (Dec 18): each test fails on the code before the fix. WARNING: wipes the test DB. */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';

const db = require('../src/db');
const config = require('../src/config');
const rateLimit = require('../src/utils/rateLimit');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const settings = require('../src/services/settings.service');
const bots = require('../src/services/bot.service');
const classic = require('../src/services/botclassic.service');
const native = require('../src/services/botv2.service');
const guard = require('../src/http/botGuard');

let ip = 0;
async function signup(phone, firstName) {
  const addr = `10.61.0.${(ip += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  await db.query(`UPDATE users SET created_at = now() - interval '3 days' WHERE id = $1`, [s.user.id]);
  return { id: s.user.id };
}

let OWNER;
let U;
let TOKEN;
let BOT_ID;
let CHAT;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  OWNER = await signup('+923291100001', 'Owner');
  U = await signup('+923291100002', 'Usman');
  const r = await bots.createBot(OWNER.id, { name: 'Fixes', username: 'deep_fixes_bot' });
  TOKEN = r.token;
  BOT_ID = r.bot.id;
  CHAT = await chats.getOrCreatePrivate(U.id, BOT_ID);
});
test.beforeEach(async () => {
  rateLimit.reset();
  await db.query('DELETE FROM bot_api_limits');
});
test.after(async () => {
  await db.close();
});

test('bot names can’t carry a look-alike verified check mark', async () => {
  await assert.rejects(bots.createBot(OWNER.id, { name: 'Hushavia Support ✅', username: 'fake_support_bot' }), { code: 'fake_badge' });
  await assert.rejects(bots.updateBot(OWNER.id, BOT_ID, { name: 'Official ✔' }), { code: 'fake_badge' });
  await assert.rejects(bots.callMethod(TOKEN, 'me.set', { name: 'Bank ☑', description: 'should not be saved' }), { code: 'fake_badge' });
  await assert.rejects(classic.call(classic.toClassicToken(TOKEN), 'setMyName', { name: 'Real ✓' }), { code: 'fake_badge' });
  const row = await db.one('SELECT u.first_name, b.about AS description FROM users u JOIN bots b ON b.user_id = u.id WHERE u.id = $1', [BOT_ID]);
  assert.equal(row.first_name, 'Fixes');
  assert.notEqual(row.description, 'should not be saved'); // nothing of the refused change was kept
});

test('a bot can’t rewrite a dice result or put text into a poll, place or contact', async () => {
  const dice = await bots.callMethod(TOKEN, 'dice.send', { chat_id: CHAT.id, emoji: '🎲' });
  await assert.rejects(bots.callMethod(TOKEN, 'messages.edit', { chat_id: CHAT.id, message_id: dice.message_id, text: '🎲 6' }), { code: 'no_text' });
  const place = await bots.callMethod(TOKEN, 'locations.send', { chat_id: CHAT.id, latitude: 31.5, longitude: 74.3 });
  await assert.rejects(bots.callMethod(TOKEN, 'messages.edit', { chat_id: CHAT.id, message_id: place.message_id, text: 'moved' }), { code: 'no_text' });
  const row = await db.one('SELECT text, meta FROM messages WHERE id = $1', [dice.message_id]);
  assert.equal(row.text, `🎲 ${dice.dice.value}`);
  // an ordinary text message still edits; a reply keyboard can't replace its buttons
  const sent = await bots.callMethod(TOKEN, 'messages.send', { chat_id: CHAT.id, text: 'first' });
  const edited = await bots.callMethod(TOKEN, 'messages.edit', { chat_id: CHAT.id, message_id: sent.message_id, text: 'second' });
  assert.equal(edited.text, 'second');
  await assert.rejects(bots.callMethod(TOKEN, 'messages.edit-buttons', { chat_id: CHAT.id, message_id: sent.message_id, reply_markup: { keyboard: [['Yes']] } }), { code: 'invalid_markup' });
  // a message sent with a reply keyboard keeps it when only its text changes
  const kb = await bots.callMethod(TOKEN, 'messages.send', { chat_id: CHAT.id, text: 'pick', reply_markup: { keyboard: [['A', 'B']] } });
  const kbEdited = await bots.callMethod(TOKEN, 'messages.edit', { chat_id: CHAT.id, message_id: kb.message_id, text: 'pick one' });
  assert.equal(kbEdited.text, 'pick one');
});

test('JSON that doesn’t parse is a 400 for the bot, not a server error', async () => {
  const err = await bots.callMethod(TOKEN, 'commands.set', { commands: '[{"command": "start"' }).catch((e) => e);
  assert.equal(guard.statusOf(err), 400);
  assert.equal(classic.errorBody(err).status, 400);
  const multer = Object.assign(new Error('Unexpected field'), { name: 'MulterError', code: 'LIMIT_UNEXPECTED_FILE', field: 'file' });
  assert.equal(guard.statusOf(multer), 400);
  assert.match(guard.messageOf(multer, 400), /field "file"/);
  assert.equal(guard.statusOf(new Error('boom')), 500);
});

test('an upload the method kept is never deleted; one it didn’t use is', async () => {
  const dir = path.join(config.uploadDir, 'botfixes');
  fs.mkdirSync(dir, { recursive: true });
  const kept = path.join(dir, 'kept.bin');
  const unused = path.join(dir, 'unused.bin');
  fs.writeFileSync(kept, 'a');
  fs.writeFileSync(unused, 'b');
  guard.dropFiles([{ path: kept, registered: true }, { path: unused }]);
  await new Promise((r) => setTimeout(r, 100));
  assert.equal(fs.existsSync(kept), true);
  assert.equal(fs.existsSync(unused), false);
  fs.rmSync(dir, { recursive: true, force: true });
});

test('Login with Hushavia: the site may write its address without the trailing slash', async () => {
  const login = require('../src/services/login.service');
  await bots.updateBot(OWNER.id, BOT_ID, { login_origins: ['https://shop.example.com'] });
  const { redirect } = await login.authorize(U.id, { bot: 'deep_fixes_bot', redirect_uri: 'https://shop.example.com', state: 's1' });
  const code = new URL(redirect).searchParams.get('code');
  const r = await native.call(TOKEN, 'login.exchange', { code, redirect_uri: 'https://shop.example.com' });
  assert.equal(r.user.id, U.id);
  // still bound to that address
  const again = await login.authorize(U.id, { bot: 'deep_fixes_bot', redirect_uri: 'https://shop.example.com/cb' });
  const code2 = new URL(again.redirect).searchParams.get('code');
  await assert.rejects(native.call(TOKEN, 'login.exchange', { code: code2, redirect_uri: 'https://shop.example.com/other' }), { status: 400 });
});

test('Classic HTML: a spoiler written as <span class="tg-spoiler"> closes', () => {
  assert.equal(classic.formatText('TP <span class="tg-spoiler">2380</span> now', 'HTML'), 'TP ||2380|| now');
  assert.equal(classic.formatText('<tg-spoiler>x</tg-spoiler>', 'HTML'), '||x||');
});

test('ButtonBot: someone who runs more than 20 channels can post to all of them', async () => {
  const buttonbot = require('../src/services/buttonbot.service');
  const sysbots = require('../src/services/sysbots.service');
  const made = [];
  for (let i = 0; i < 22; i++) {
    made.push(await chats.createChannel(OWNER.id, { title: `A${String(i).padStart(2, '0')} channel` }));
    rateLimit.reset();
  }
  const last = made[made.length - 1]; // sorts after the first 20
  const said = [];
  const say = sysbots.say;
  sysbots.say = async (...args) => { said.push(String(args[2])); return null; };
  try {
    await db.query(`INSERT INTO buttonbot_state (user_id, data, updated_at) VALUES ($1, $2, now())
      ON CONFLICT (user_id) DO UPDATE SET data = excluded.data, updated_at = now()`,
    [OWNER.id, JSON.stringify({ step: 'ready', post: { type: 'text', text: 'hello' }, markup: { inline_keyboard: [[{ text: 'Site', url: 'https://example.com/' }]] } })]);
    await buttonbot.onCallback(OWNER.id, 1, `bb:to:${last.id}`);
  } finally {
    sysbots.say = say;
  }
  assert.ok(said.some((t) => t.startsWith('✅ Published')), said.join(' | '));
  assert.ok(await db.one('SELECT id FROM messages WHERE chat_id = $1 AND text = $2', [last.id, 'hello']));
});

test('invoice amounts sent as form text are read as whole coins', async () => {
  await settings.update({ feature_coins: true });
  await db.query('UPDATE users SET is_verified = TRUE WHERE id = $1', [BOT_ID]);
  await db.query('UPDATE bots SET accept_coins = TRUE WHERE user_id = $1', [BOT_ID]);
  const r = await native.call(TOKEN, 'invoice.create', { reference: 'order-1', title: 'VIP week', amount: '500', to: String(CHAT.id) });
  assert.equal(r.amount, 500);
  await assert.rejects(native.call(TOKEN, 'invoice.create', { reference: 'order-2', title: 'x', amount: '5.5', to: String(CHAT.id) }), { code: 'invalid_amount' });
});
