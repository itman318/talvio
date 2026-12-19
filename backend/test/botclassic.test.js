'use strict';

/** Hushavia Bot API — Classic: classic-library-shaped requests and responses. WARNING: wipes the test DB. */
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
const messages = require('../src/services/message.service');
const settings = require('../src/services/settings.service');
const bots = require('../src/services/bot.service');
const classic = require('../src/services/botclassic.service');

// the fields classic libraries insist on (checked against a popular Python library's models)
const REQUIRED = {
  message: ['message_id', 'date', 'chat'],
  user: ['id', 'is_bot', 'first_name'],
  chat: ['id', 'type'],
  callback_query: ['id', 'chat_instance', 'from'],
  photo: ['file_id', 'file_unique_id', 'width', 'height'],
  document: ['file_id', 'file_unique_id'],
};
function has(obj, keys, what) {
  for (const k of keys) assert.ok(obj[k] !== undefined && obj[k] !== null, `${what}.${k} is missing`);
}
function checkMessage(m) {
  has(m, REQUIRED.message, 'message');
  has(m.chat, REQUIRED.chat, 'message.chat');
  if (m.from) has(m.from, REQUIRED.user, 'message.from');
  if (m.photo) {
    assert.ok(Array.isArray(m.photo), 'photo must be a list of sizes');
    has(m.photo[0], REQUIRED.photo, 'photo[0]');
  }
  if (m.document) has(m.document, REQUIRED.document, 'document');
  if (m.reply_to_message) checkMessage(m.reply_to_message);
}

let ip = 0;
async function signup(phone, firstName) {
  const addr = `10.50.0.${(ip += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  await db.query(`UPDATE users SET created_at = now() - interval '3 days' WHERE id = $1`, [s.user.id]);
  return { id: s.user.id };
}
const flush = (ms = 250) => new Promise((r) => setTimeout(r, ms));

let OWNER;
let U;
let TOKEN; // "<id>:<secret>"
let BOT_ID;
let CHAT;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  OWNER = await signup('+923290000001', 'Owner');
  U = await signup('+923290000002', 'Usman');
  const r = await bots.createBot(OWNER.id, { name: 'Signals', username: 'xau_signals_bot' });
  TOKEN = r.classic_token;
  BOT_ID = r.bot.id;
  assert.match(TOKEN, /^\d+:[A-Za-z0-9]{20,}$/);
  CHAT = await chats.getOrCreatePrivate(U.id, BOT_ID);
});
test.beforeEach(async () => {
  rateLimit.reset();
  await db.query('DELETE FROM bot_api_limits'); // the shared bot's 120 calls per 10 seconds start fresh for each test
});
test.after(async () => {
  await db.close();
});

test('formatting: HTML, MarkdownV2 and Markdown become Hushavia marks', () => {
  assert.equal(classic.formatText('<b>Buy</b> <i>XAUUSD</i> &amp; <code>2350</code> <a href="https://t.co/x">chart</a><br>TP', 'HTML'), '**Buy** _XAUUSD_ & `2350` [chart](https://t.co/x)\nTP');
  assert.equal(classic.formatText('<blockquote>Entry 2350\nSL 2340</blockquote>Go <u>now</u>', 'HTML'), '> Entry 2350\n> SL 2340\nGo ++now++');
  assert.equal(classic.formatText('<a href="tg://user?id=1">him</a>', 'HTML'), 'him (tg://user?id=1)');
  assert.equal(classic.formatText('*Done* \\! SL\\: 2340 _now_', 'MarkdownV2'), '**Done** ! SL: 2340 _now_');
  assert.equal(classic.formatText('*bold* [site](https://a.b)', 'Markdown'), '**bold** [site](https://a.b)');
  assert.equal(classic.formatText('__under__ text', 'MarkdownV2'), '++under++ text');
  assert.equal(classic.formatText('plain *x*', undefined), 'plain *x*');
});

test('getMe, bad token, unknown method', async () => {
  const me = await classic.call(TOKEN, 'getMe', {});
  assert.equal(me.id, BOT_ID);
  assert.equal(me.is_bot, true);
  assert.equal(me.username, 'xau_signals_bot');
  // aiogram 3.34 requires every flag (a missing one stopped a hosted bot at start)
  for (const k of ['can_join_groups', 'can_read_all_group_messages', 'supports_inline_queries', 'can_connect_to_business',
    'has_main_web_app', 'supports_guest_queries', 'needs_inline_query_location', 'has_topics_enabled',
    'allows_users_to_create_topics', 'has_topic_sidebar', 'can_manage_bots', 'supports_join_request_queries']) {
    assert.equal(typeof me[k], 'boolean', k);
  }
  await assert.rejects(classic.call('123:abcdefghijklmnopqrstuvwxyz', 'getMe', {}), (e) => classic.errorBody(e).status === 401);
  await assert.rejects(classic.call(TOKEN, 'sendGame', {}), (e) => {
    const { status, body } = classic.errorBody(e);
    assert.equal(status, 404);
    assert.equal(body.ok, false);
    assert.match(body.description, /^Not Found/);
    return true;
  });
});

test('history distinguishes an exact last page and trims forward lookahead before reversing', async () => {
  const c = await chats.getOrCreatePrivate(U.id, OWNER.id);
  const sent = [];
  for (const text of ['one', 'two', 'three']) {
    sent.push((await messages.sendMessage(OWNER.id, c.id, { text })).id);
  }
  const forward = await messages.listMessages(U.id, c.id, { after: sent[0], limit: 1 });
  assert.deepEqual(forward.messages.map(m => m.id), [sent[1]]);
  assert.equal(forward.has_more, true);
  const exact = await messages.listMessages(U.id, c.id, { after: sent[0], limit: 2 });
  assert.deepEqual(exact.messages.map(m => m.id), [sent[2], sent[1]]);
  assert.equal(exact.has_more, false);
  const latest = await messages.listMessages(U.id, c.id, { limit: 2 });
  assert.deepEqual(latest.messages.map(m => m.id), [sent[2], sent[1]]);
  assert.equal(latest.has_more, true);
});

test('updates: a batch resolves a private peer once and keeps the classic shape', async (t) => {
  await messages.sendMessage(U.id, CHAT.id, { text: 'hello' });
  await flush();
  const one = db.one;
  let reads = 0;
  t.mock.method(db, 'one', (...args) => {
    if (args[0].includes('FROM chat_members m JOIN users u') && args[0].includes('u.first_name')) reads++;
    return one.apply(db, args);
  });
  await messages.sendMessage(U.id, CHAT.id, { text: '/start' });
  await flush();
  const ups = await classic.call(TOKEN, 'getUpdates', { offset: '0', timeout: '0' });
  assert.ok(ups.length >= 2);
  assert.equal(reads, 1);
  const m = ups[ups.length - 1].message;
  checkMessage(m);
  assert.equal(m.text, '/start');
  assert.deepEqual(m.entities, [{ type: 'bot_command', offset: 0, length: 6 }]);
  assert.equal(m.chat.id, U.id); // private chats are addressed by the user's ID
  assert.equal(m.chat.first_name, 'Usman');
  await classic.call(TOKEN, 'getUpdates', { offset: String(ups[ups.length - 1].update_id + 1) });
});

test('updates: a "share my phone number" card carries the number on the account', async () => {
  // the app claims a different number: the bot must still get the one on the account
  await messages.sendMessage(U.id, CHAT.id, { type: 'contact', contact: { name: 'Usman', phone: '+923000000099', user_id: U.id } });
  await flush();
  const ups = await classic.call(TOKEN, 'getUpdates', { offset: '0', timeout: '0' });
  const m = ups[ups.length - 1].message;
  checkMessage(m);
  assert.equal(m.contact.user_id, U.id);
  assert.equal(m.contact.phone_number, '+923290000002');
  assert.equal(m.contact.first_name, 'Usman');
  assert.equal(m.text, undefined);
  await classic.call(TOKEN, 'getUpdates', { offset: String(ups[ups.length - 1].update_id + 1) });
});

test('sendMessage: form-style params, HTML, inline keyboard, reply_parameters', async () => {
  const first = await db.one('SELECT id FROM messages WHERE chat_id = $1 ORDER BY id DESC LIMIT 1', [CHAT.id]);
  const res = await classic.call(TOKEN, 'sendMessage', {
    chat_id: String(U.id),
    text: '<b>Gold</b> signal: <i>BUY</i>',
    parse_mode: 'HTML',
    reply_markup: JSON.stringify({ inline_keyboard: [[{ text: 'Join VIP', callback_data: 'vip' }]] }),
    reply_parameters: JSON.stringify({ message_id: first.id }),
  });
  checkMessage(res);
  assert.equal(res.text, '**Gold** signal: _BUY_');
  assert.equal(res.reply_to_message.message_id, Number(first.id));
  const row = await db.one('SELECT text, reply_markup FROM messages WHERE id = $1', [res.message_id]);
  assert.equal(row.reply_markup.inline_keyboard[0][0].callback_data, 'vip');
});

test('buttons: callback_query has chat_instance; answer + edit with MarkdownV2', async () => {
  const msg = await db.one('SELECT id FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [CHAT.id, BOT_ID]);
  await bots.pressButton(U.id, msg.id, { data: 'vip' });
  const ups = await classic.call(TOKEN, 'getUpdates', {});
  const cq = ups.find((u) => u.callback_query).callback_query;
  has(cq, REQUIRED.callback_query, 'callback_query');
  checkMessage(cq.message);
  assert.equal(cq.data, 'vip');
  assert.equal(await classic.call(TOKEN, 'answerCallbackQuery', { callback_query_id: cq.id, text: 'Welcome!' }), true);
  const ed = await classic.call(TOKEN, 'editMessageText', { chat_id: U.id, message_id: msg.id, text: '*VIP* unlocked \\!', parse_mode: 'MarkdownV2' });
  assert.equal(ed.text, '**VIP** unlocked !');
  await classic.call(TOKEN, 'getUpdates', { offset: String(ups[ups.length - 1].update_id + 1) });
});

test('files: upload a document, getFile, then resend a photo by file_id', async () => {
  const dir = path.join(config.uploadDir, 'test');
  fs.mkdirSync(dir, { recursive: true });
  const f = path.join(dir, `chart-${Date.now()}.pdf`);
  fs.writeFileSync(f, '%PDF-1.4 test');
  const doc = await classic.call(TOKEN, 'sendDocument', { chat_id: U.id, caption: '<b>Report</b>', parse_mode: 'HTML' }, {
    document: { path: f, size: 13, mimetype: 'application/pdf', originalname: 'report.pdf' },
  });
  checkMessage(doc);
  assert.equal(doc.caption, '**Report**');
  const info = await classic.call(TOKEN, 'getFile', { file_id: doc.document.file_id });
  assert.match(info.file_path, /^media\/\d+\//);
  const m = await classic.fileFor(TOKEN, info.file_path);
  assert.equal(String(m.id), doc.document.file_id);

  const png = path.join(dir, `p-${Date.now()}.png`);
  const pixel = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da6364f8ff1f0003030200ef9a4f1e0000000049454e44ae426082', 'hex');
  fs.writeFileSync(png, pixel);
  const ph = await classic.call(TOKEN, 'sendPhoto', { chat_id: U.id }, { photo: { path: png, size: 70, mimetype: 'image/png', originalname: 'p.png' } });
  checkMessage(ph);
  const again = await classic.call(TOKEN, 'sendPhoto', { chat_id: U.id, photo: ph.photo[0].file_id, caption: 'again' });
  checkMessage(again);
  assert.equal(again.photo[0].file_id, ph.photo[0].file_id);
  const cleared = await classic.call(TOKEN, 'editMessageCaption', { chat_id: U.id, message_id: again.message_id });
  assert.equal(cleared.caption, undefined);
  assert.equal(cleared.photo[0].file_id, ph.photo[0].file_id);
  await assert.rejects(classic.call(TOKEN, 'sendPhoto', { chat_id: U.id, photo: 'attach://missing' }), { status: 400 });
  const named = path.join(dir, 'named-' + Date.now() + '.png');
  fs.writeFileSync(named, pixel);
  const attached = await classic.call(TOKEN, 'sendPhoto', { chat_id: U.id, photo: 'attach://chart' }, {
    chart: { path: named, size: fs.statSync(named).size, mimetype: 'image/png', originalname: 'named.png' },
  });
  assert.ok(attached.photo[0].file_id);
});

test('Classic mixed albums, native video, audio, voice and media replacement', async () => {
  const dir = path.join(config.uploadDir, 'bot-media');
  fs.mkdirSync(dir, { recursive: true });
  function upload(name, mimetype) {
    const file = path.join(dir, name);
    fs.writeFileSync(file, 'test');
    return { path: file, originalname: name, mimetype, size: 4 };
  }
  const chat_id = U.id;
  const voice = await classic.call(TOKEN, 'sendVoice', { chat_id, duration: 7 }, { voice: upload('note.ogg','audio/ogg') });
  assert.equal(voice.voice.duration, 7);
  const song = await classic.call(TOKEN, 'sendAudio', { chat_id }, { audio: upload('song.mp3','audio/mpeg') });
  assert.ok(song.audio.file_id);
  const clip = await classic.call(TOKEN, 'sendVideo', { chat_id }, { video: upload('clip.mp4','video/mp4') });
  assert.ok(clip.video.file_id);
  const v2 = require('../src/services/botv2.service');
  const key = classic.toHushaviaToken(TOKEN);
  const inline = await v2.call(key, 'message.send', { to: CHAT.id, text: 'Search',
    buttons: [[{ label: 'Choose', inline: 'tea' }, { label: 'Here', inline: '', current_chat: true }]] });
  const buttons = (await db.one('SELECT reply_markup FROM messages WHERE id=$1', [inline.id])).reply_markup.inline_keyboard[0];
  assert.equal(buttons[0].bot_username, 'xau_signals_bot');
  assert.equal(buttons[0].switch_inline_query, 'tea');
  assert.equal(buttons[0].current_chat, false);
  assert.equal(buttons[1].current_chat, true);
  const track = { type: 'audio', media: song.audio.file_id };
  const playlist = await v2.call(key, 'message.album', { to: CHAT.id, media: [track, track] });
  assert.ok(playlist[0].album && playlist[0].album === playlist[1].album);
  assert.equal(playlist[1].attachment.kind, 'audio');
  await assert.rejects(v2.call(key, 'message.album', { to: CHAT.id, media: [track, { type: 'video', media: clip.video.file_id }] }), { status: 400 });
  const v2Voice = await v2.call(key, 'message.voice', { to: CHAT.id, file_id: voice.voice.file_id });
  assert.equal(v2Voice.attachment.kind, 'voice');
  const pair = await v2.call(key, 'message.album', { to: CHAT.id, media: [
    { type: 'video', media: clip.video.file_id }, { type: 'video', media: clip.video.file_id },
  ] });
  assert.ok(pair[0].album && pair[0].album === pair[1].album);
  const edited = await v2.call(key, 'message.replace', { to: CHAT.id, message: pair[0].id,
    media: { type: 'video', media: clip.video.file_id, caption: 'New clip' } });
  assert.equal(edited.text, 'New clip');
  const album = await classic.call(TOKEN, 'sendMediaGroup', { chat_id, media: JSON.stringify([
    { type: 'photo', media: 'attach://poster', caption: 'Cover' },
    { type: 'video', media: clip.video.file_id },
  ]) }, { poster: upload('poster.png','image/png') });
  assert.equal(album.length, 2);
  assert.ok(album[0].media_group_id);
  assert.equal(album[1].media_group_id, album[0].media_group_id);
  assert.equal(album[0].caption, 'Cover');
  const changed = await classic.call(TOKEN, 'editMessageMedia', { chat_id, message_id: album[0].message_id,
    media: { type: 'video', media: clip.video.file_id, caption: 'Updated' } });
  assert.equal(changed.message_id, album[0].message_id);
  assert.equal(changed.video.file_id, clip.video.file_id);
  assert.equal(changed.media_group_id, album[0].media_group_id);
  assert.equal(changed.caption, 'Updated');
  const count = async () => (await db.one('SELECT count(*) AS n FROM messages WHERE sender_id=$1', [BOT_ID])).n;
  const n = await count();
  await assert.rejects(classic.call(TOKEN, 'sendMediaGroup', { chat_id, media: [
    { type: 'video', media: clip.video.file_id }, { type: 'photo', media: clip.video.file_id },
  ] }), { status: 400 });
  assert.equal(await count(), n);
  await assert.rejects(classic.call(TOKEN, 'editMessageMedia', { chat_id, message_id: album[0].message_id,
    media: { type: 'audio', media: song.audio.file_id } }), { status: 400 });
});

test('allowed_updates persists across polls and hooks without removing old updates', async () => {
  const r = await bots.createBot(U.id, { name: 'Filter', username: 'event_filter_bot' });
  const t = r.classic_token;
  const put = key => bots.enqueue(r.bot.id, { [key]: { id: 'example' } });
  await put('inline_query');
  await classic.call(t, 'getUpdates', { allowed_updates: '["callback_query"]' });
  assert.equal(await put('message'), null);
  await put('callback_query');
  const pending = await classic.call(t, 'getUpdates');
  assert.ok(pending[0].inline_query && pending[1].callback_query);
  await assert.rejects(classic.call(t, 'getUpdates', { allowed_updates: 'invalid' }), { status: 400 });
  await classic.call(t, 'setWebhook', { url: 'https://example.invalid/hook', drop_pending_updates: true, allowed_updates: ['message'] });
  assert.equal(await put('inline_query'), null);
  assert.deepEqual((await classic.call(t, 'getWebhookInfo')).allowed_updates, ['message']);
  await classic.call(t, 'deleteWebhook');
  await classic.call(t, 'getUpdates', { allowed_updates: [] });
  assert.ok(await put('inline_query'));
  await bots.deleteBot(U.id, r.bot.id);
});

test('commands, chat info, members, webhook info', async () => {
  assert.equal(await classic.call(TOKEN, 'setMyCommands', { commands: JSON.stringify([{ command: 'start', description: 'Start the bot' }, { command: 'vip', description: 'VIP signals' }]) }), true);
  const cmds = await classic.call(TOKEN, 'getMyCommands', {});
  assert.equal(cmds.length, 2);
  const chat = await classic.call(TOKEN, 'getChat', { chat_id: U.id });
  for (const k of ['id', 'type', 'accent_color_id', 'max_reaction_count', 'accepted_gift_types']) assert.ok(chat[k] !== undefined, k);
  assert.equal(chat.id, U.id);
  const mem = await classic.call(TOKEN, 'getChatMember', { chat_id: U.id, user_id: U.id });
  assert.equal(mem.status, 'member');
  assert.equal(mem.user.id, U.id);
  const wh = await classic.call(TOKEN, 'getWebhookInfo', {});
  for (const k of ['url', 'has_custom_certificate', 'pending_update_count']) assert.ok(wh[k] !== undefined, k);
  assert.equal(await classic.call(TOKEN, 'sendChatAction', { chat_id: U.id, action: 'typing' }), true);
});

test('groups use negative IDs; an unknown user is "chat not found"', async () => {
  const g = (await chats.createGroup(OWNER.id, { title: 'VIP Gold', member_ids: [U.id, BOT_ID] })).chat;
  await messages.sendMessage(U.id, g.id, { text: '/signal@another_bot' });
  await messages.sendMessage(U.id, g.id, { text: '/signal' });
  await flush();
  const ups = await classic.call(TOKEN, 'getUpdates', {});
  assert.equal(ups.some(x => x.message?.text === '/signal@another_bot'), false);
  const m = ups.map((u) => u.message).filter(Boolean).find((x) => x.text === '/signal');
  assert.equal(m.chat.id, classic.toGroupId(g.id));
  assert.match(String(m.chat.id), /^-100\d{10}$/);
  const sent = await classic.call(TOKEN, 'sendMessage', { chat_id: String(classic.toGroupId(g.id)), text: 'Gold BUY 2350' });
  assert.equal(sent.chat.id, classic.toGroupId(g.id));
  await assert.rejects(classic.call(TOKEN, 'sendMessage', { chat_id: '999999', text: 'x' }), /chat not found/);
});

test('ID bot: your ID, a forwarded sender, @username', async () => {
  const idbot = require('../src/services/idbot.service');
  const id = await idbot.ensure();
  const c = await chats.getOrCreatePrivate(U.id, id);
  const last = async () => (await db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [c.id, id]));
  await messages.sendMessage(U.id, c.id, { text: 'hi' });
  await flush(400);
  let r = await last();
  assert.match(r.text, new RegExp(`ID: \`${U.id}\``));
  assert.equal(r.reply_markup.inline_keyboard[0][0].copy_text.text, String(U.id));
  await messages.sendMessage(U.id, c.id, { text: '@xau_signals_bot' });
  await flush(400);
  r = await last();
  assert.match(r.text, new RegExp(`ID: \`${BOT_ID}\``));
  const own = await chats.getOrCreatePrivate(U.id, OWNER.id);
  const src = await messages.sendMessage(OWNER.id, own.id, { text: 'forward me' });
  await messages.forwardMessages(U.id, { from_chat_id: own.id, message_ids: [src.id], to_chat_ids: [c.id] });
  await flush(400);
  r = await last();
  assert.match(r.text, /Forwarded from/);
});

test('helper bots: support requests in a chat, team replies come back; account status and review', async () => {
  const sysbots = require('../src/services/sysbots.service');
  const bus = require('../src/bus');
  const ids = await sysbots.ensure();
  const last = async (chatId, botId) => db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chatId, botId]);

  // support: first message opens a request, the next one is added to it
  const s = await chats.getOrCreatePrivate(U.id, ids.support);
  await messages.sendMessage(U.id, s.id, { text: '/start' });
  await flush(400);
  const welcome = await last(s.id, ids.support);
  assert.match(welcome.text, /Hushavia Support/);
  const accountLink = welcome.reply_markup.inline_keyboard.flat().find((b) => b.text === 'Check Account Status');
  assert.equal(new URL(accountLink.url).pathname, '/@HushaviaSpamBot');
  assert.equal(new URL(accountLink.url).searchParams.get('start'), 'status');
  await messages.sendMessage(U.id, s.id, { text: 'Mera account limited hai' });
  let suggestion;
  for (let i = 0; i < 40; i += 1) {
    await flush(100);
    suggestion = await last(s.id, ids.support);
    if (suggestion.text.includes('messaging limits')) break;
  }
  assert.match(suggestion.text, /messaging limits/);
  const actions = suggestion.reply_markup.inline_keyboard.flat();
  assert.ok(actions.some((b) => b.url === accountLink.url));
  assert.ok(actions.some((b) => b.callback_data === 'faq:send'));
  await messages.sendMessage(U.id, s.id, { text: 'My voice messages do not play' });
  let t = null;
  for (let i = 0; i < 40 && !t; i += 1) {
    await flush(100);
    t = await db.one('SELECT * FROM support_tickets WHERE user_id = $1 AND device = $2 ORDER BY id DESC LIMIT 1', [U.id, sysbots.TAG]);
  }
  assert.ok(t);
  let first = '';
  for (let i = 0; i < 40 && !new RegExp(`Request #${t.number} received`).test(first); i += 1) {
    await flush(100);
    first = (await last(s.id, ids.support)).text;
  }
  assert.match(first, new RegExp(`Request #${t.number} received`));
  await messages.sendMessage(U.id, s.id, { text: 'It happens on Wi-Fi only' });
  // the bot answers in the background: wait for its reply (a fixed pause was flaky on slow runners)
  let reply = '';
  for (let i = 0; i < 40 && !new RegExp(`Added to request #${t.number}`).test(reply); i += 1) {
    await flush(100);
    reply = (await last(s.id, ids.support)).text;
  }
  assert.match(reply, new RegExp(`Added to request #${t.number}`));
  const n = await db.one('SELECT count(*)::int AS n FROM support_messages WHERE ticket_id = $1', [t.id]);
  assert.equal(n.n, 2);
  // the team answers in the admin panel → delivered in the bot chat
  bus.emit('support:reply', { userId: U.id, ticketId: t.id, subject: t.subject, text: 'Please update the app.' });
  await flush(400);
  assert.match((await last(s.id, ids.support)).text, /Please update the app\./);
  await messages.sendMessage(U.id, s.id, { text: '/close' });
  await flush(400);
  assert.equal((await db.one('SELECT status FROM support_tickets WHERE id = $1', [t.id])).status, 'closed');

  // account status: no limits, then limited → review request
  const a = await chats.getOrCreatePrivate(U.id, ids.spam);
  await messages.sendMessage(U.id, a.id, { text: 'hi' });
  await flush(400);
  assert.match((await last(a.id, ids.spam)).text, /no limits/);
  await messages.sendMessage(U.id, a.id, { text: '/appeal I only messaged my friends' });
  await flush(400);
  assert.match((await last(a.id, ids.spam)).text, /nothing to review/);
  // limited: can't message people, but can still reach the helper bot, see the limit and ask for a review
  await db.query(`UPDATE users SET restricted_until = now() + interval '1 hour', restrict_reason = 'spam reports' WHERE id = $1`, [U.id]);
  const other = await chats.getOrCreatePrivate(U.id, OWNER.id);
  await assert.rejects(messages.sendMessage(U.id, other.id, { text: 'hello' }), /restricted/);
  await messages.sendMessage(U.id, a.id, { text: 'status?' });
  await flush(400);
  const st = await last(a.id, ids.spam);
  assert.match(st.text, /limited/);
  assert.match(st.text, /spam reports/);
  assert.equal(st.reply_markup.inline_keyboard[0][0].callback_data, 'appeal');
  await messages.sendMessage(U.id, a.id, { text: '/appeal I only messaged my friends' });
  await flush(400);
  assert.match((await last(a.id, ids.spam)).text, /sent.*answer here/i);
  const r = await db.one('SELECT * FROM support_tickets WHERE user_id = $1 ORDER BY id DESC LIMIT 1', [U.id]);
  assert.equal(r.category, 'account');
  assert.equal(r.device, 'spam-bot');
  await db.query('UPDATE users SET restricted_until = NULL, restrict_reason = NULL WHERE id = $1', [U.id]);
});

test('official bots have their profile pictures (and keep them on restart)', async () => {
  const forge = await require('../src/services/botforge.service').ensure();
  const sysbots = await require('../src/services/sysbots.service').ensure();
  for (const id of [forge, sysbots.support, sysbots.spam]) {
    const r = await db.one('SELECT m.original_name, m.is_public FROM users u JOIN media m ON m.id = u.avatar_media_id WHERE u.id = $1', [id]);
    assert.ok(r, `bot ${id} has a picture`);
    assert.match(r.original_name, /^sysbot-.+-v\d+\.png$/);
    assert.equal(r.is_public, true);
  }
  const before = (await db.one('SELECT avatar_media_id FROM users WHERE id = $1', [forge])).avatar_media_id;
  await require('../src/services/botavatar').ensureAvatar(forge, 'BotForge');
  assert.equal((await db.one('SELECT avatar_media_id FROM users WHERE id = $1', [forge])).avatar_media_id, before);
});

test('a forwarded channel post shows (and adds to) the original post’s views', async () => {
  const V = await signup('+923279990011', 'Viewer');
  const ch = await chats.createChannel(OWNER.id, { title: 'Signals' });
  await chats.joinPublic(V.id, ch.id).catch(async () => {
    await db.query(`INSERT INTO chat_members (chat_id, user_id, role) VALUES ($1, $2, 'member') ON CONFLICT DO NOTHING`, [ch.id, V.id]);
  });
  const post = await messages.sendMessage(OWNER.id, ch.id, { text: 'GOLD SELL' });
  await messages.recordViews(V.id, ch.id, [post.id]);
  assert.equal((await db.one('SELECT views_count FROM messages WHERE id = $1', [post.id])).views_count, 1);
  // forwarded into a private chat with U
  const pc = await chats.getOrCreatePrivate(OWNER.id, U.id);
  await messages.forwardMessages(OWNER.id, { from_chat_id: ch.id, message_ids: [post.id], to_chat_ids: [pc.id] });
  const fwd = await db.one('SELECT id FROM messages WHERE chat_id = $1 AND forward_source_id = $2', [pc.id, post.id]);
  let list = await messages.listMessages(U.id, pc.id, {});
  assert.equal(list.messages.find((m) => m.id === fwd.id).views, 1, 'the forward shows the post’s views');
  // U sees the forward → the original gets U's view too (once)
  const r = await messages.recordViews(U.id, pc.id, [fwd.id]);
  assert.equal(r.views[fwd.id], 2);
  await messages.recordViews(U.id, pc.id, [fwd.id]);
  assert.equal((await db.one('SELECT views_count FROM messages WHERE id = $1', [post.id])).views_count, 2);
  list = await messages.listMessages(U.id, pc.id, {});
  assert.equal(list.messages.find((m) => m.id === fwd.id).views, 2);
});

test('forwarding keeps link buttons and drops bot-only buttons', async () => {
  const src = await chats.getOrCreatePrivate(OWNER.id, U.id);
  const m = await messages.sendMessage(OWNER.id, src.id, { text: 'CHOOSE NEXT SIGNAL' }, {
    replyMarkup: { inline_keyboard: [[{ text: 'XAUUSD', url: 'https://example.com/x' }], [{ text: 'Vote', callback_data: 'v1' }], [{ text: 'Join VIP', url: 'https://example.com/vip' }]] },
  });
  const dst = src; // forwarded back into the same chat is enough to check the copy
  await messages.forwardMessages(U.id, { from_chat_id: src.id, message_ids: [m.id], to_chat_ids: [dst.id] });
  const f = await db.one('SELECT reply_markup FROM messages WHERE forward_source_id = $1 ORDER BY id DESC LIMIT 1', [m.id]);
  assert.deepEqual(f.reply_markup.inline_keyboard.map((r) => r[0].text), ['XAUUSD', 'Join VIP']);
});

test('Button Maker bot: post + "Text - link" buttons → preview → publish in my channel', async () => {
  const sysbots = require('../src/services/sysbots.service');
  const ids = await sysbots.ensure();
  const c = await chats.getOrCreatePrivate(U.id, ids.buttons);
  const bot = (sql) => db.one(`SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ${sql || ''} ORDER BY id DESC LIMIT 1`, [c.id, ids.buttons]);
  await messages.sendMessage(U.id, c.id, { text: '/new' });
  await flush(300);
  await messages.sendMessage(U.id, c.id, { text: 'CHOOSE NEXT SIGNAL' });
  await flush(300);
  assert.match((await bot()).text, /one row per line/);
  await messages.sendMessage(U.id, c.id, { text: 'no link here' });
  await flush(300);
  assert.match((await bot()).text, /couldn’t read/);
  await messages.sendMessage(U.id, c.id, { text: 'XAUUSD 😍 - https://a.com | BTCUSD - b.com\nJoin my vip free now - https://t.me/vip' });
  await flush(500);
  const prev = await bot(`AND text = 'CHOOSE NEXT SIGNAL'`);
  assert.deepEqual(prev.reply_markup.inline_keyboard.map((r) => r.map((b) => b.url)), [['https://a.com', 'https://b.com'], ['https://t.me/vip']]);
  // publish in a channel U runs
  const ch = await chats.createChannel(U.id, { title: 'U signals' });
  await sysbots.onCallback(ids.buttons, U.id, c.id, 'bb:pub');
  const pick = await bot();
  const target = pick.reply_markup.inline_keyboard.flat().find((b) => b.callback_data === `bb:to:${ch.id}`);
  assert.ok(target, 'my channel is offered');
  await sysbots.onCallback(ids.buttons, U.id, c.id, target.callback_data);
  const posted = await db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 ORDER BY id DESC LIMIT 1', [ch.id]);
  assert.equal(posted.text, 'CHOOSE NEXT SIGNAL');
  assert.equal(posted.reply_markup.inline_keyboard[1][0].text, 'Join my vip free now');
  assert.match((await bot()).text, /Published in “U signals”/);
});

test('Button Maker: copy and @name buttons, change buttons on a published post, schedule, steps survive in the database', async () => {
  const sysbots = require('../src/services/sysbots.service');
  const ids = await sysbots.ensure();
  const c = await chats.getOrCreatePrivate(U.id, ids.buttons);
  const bot = () => db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [c.id, ids.buttons]);
  const ch = await db.one(`SELECT c.id FROM chats c JOIN chat_members cm ON cm.chat_id = c.id WHERE cm.user_id = $1 AND c.type = 'channel' AND cm.role = 'owner' LIMIT 1`, [U.id]);

  await messages.sendMessage(U.id, c.id, { text: '/new' });
  await flush(300);
  await messages.sendMessage(U.id, c.id, { text: 'GOLD BUY 4020' });
  await flush(300);
  assert.ok((await bot()).reply_markup.inline_keyboard[0][0].callback_data === 'bb:last', 'offers the last buttons');
  await messages.sendMessage(U.id, c.id, { text: 'Promo - copy:GOLD50 | My channel - @signals_pk' });
  await flush(500);
  const st = (await db.one('SELECT data FROM buttonbot_state WHERE user_id = $1', [U.id])).data;
  assert.equal(st.step, 'ready');
  assert.equal(st.markup.inline_keyboard[0][0].copy_text.text, 'GOLD50');
  assert.match(st.markup.inline_keyboard[0][1].url, /\/@signals_pk$/);

  // publish, then change its buttons from /myposts
  await sysbots.onCallback(ids.buttons, U.id, c.id, `bb:to:${ch.id}`);
  const post = await db.one('SELECT id, message_id FROM buttonbot_posts WHERE user_id = $1 AND message_id IS NOT NULL ORDER BY id DESC LIMIT 1', [U.id]);
  await sysbots.onCallback(ids.buttons, U.id, c.id, `bb:pe:${post.id}`);
  await messages.sendMessage(U.id, c.id, { text: 'New link - https://example.com/new' });
  await flush(400);
  const live = await db.one('SELECT reply_markup FROM messages WHERE id = $1', [post.message_id]);
  assert.equal(live.reply_markup.inline_keyboard[0][0].url, 'https://example.com/new');
  assert.match((await bot()).text, /Buttons changed/);

  // schedule: the scheduled post keeps its buttons
  await sysbots.onCallback(ids.buttons, U.id, c.id, 'bb:sch');
  const later = Date.now() + 2 * 3600e3;
  await sysbots.onCallback(ids.buttons, U.id, c.id, `bb:at:${later}`);
  await sysbots.onCallback(ids.buttons, U.id, c.id, `bb:to:${ch.id}`);
  const sch = await db.one('SELECT payload FROM scheduled_messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [ch.id, U.id]);
  assert.equal(sch.payload.reply_markup.inline_keyboard[0][0].text, 'Promo');
  assert.match((await bot()).text, /Scheduled for/);
});

test('Classic method names ignore case and only dispatch declared methods', async () => {
  assert.equal((await classic.call(TOKEN, 'GETME')).id, BOT_ID);
  assert.deepEqual(await classic.call(TOKEN, 'gEtChAt', { chat_id: U.id }), await classic.call(TOKEN, 'getChat', { chat_id: U.id }));
  await assert.rejects(classic.call(TOKEN, 'constructor'), { status: 404 });
});

test('negative offsets retain the requested tail and invalid offsets cannot acknowledge it', async () => {
  const r = await bots.createBot(U.id, { name: 'Queue', username: 'tail_queue_bot' });
  const token = r.classic_token;
  const seed = async () => (await db.one("INSERT INTO bot_updates(bot_id,payload) VALUES ($1,'{}') RETURNING id", [r.bot.id])).id;
  await seed();
  const second = await seed();
  const third = await seed();
  await assert.rejects(classic.call(token, 'getUpdates', { offset: '999x' }), { status: 400 });
  assert.equal((await classic.call(token, 'getUpdates', { offset: -100 })).length, 3);
  assert.deepEqual((await classic.call(token, 'getUpdates', { offset: '-2', limit: 1 })).map(u => u.update_id), [second]);
  assert.deepEqual((await classic.call(token, 'getUpdates')).map(u => u.update_id), [second, third]);
  await classic.call(token, 'setWebhook', { url: 'https://example.invalid/hook', drop_pending_updates: 'true' });
  assert.equal((await classic.call(token, 'getWebhookInfo')).pending_update_count, 0);
  await assert.rejects(classic.call(token, 'getUpdates'), { status: 409 });
  await classic.call(token, 'deleteWebhook');
  assert.deepEqual(await classic.call(token, 'getUpdates'), []);
  await bots.deleteBot(U.id, r.bot.id);
});

test('Classic profiles and native v2 agree on the bot identity', async () => {
  const native = require('../src/services/botv2.service');
  const profile = await native.call(classic.toHushaviaToken(TOKEN), 'profile.get');
  assert.equal(profile.id, BOT_ID);
  assert.equal((await classic.call(TOKEN, 'getMyName')).name, profile.name);
  assert.equal((await classic.call(TOKEN, 'getChatMenuButton')).type, 'default');
  const before = await classic.call(TOKEN, 'getMyDescription');
  await classic.call(TOKEN, 'setMyShortDescription', { short_description: 'Market news' });
  assert.equal((await classic.call(TOKEN, 'getMyShortDescription')).short_description, 'Market news');
  assert.deepEqual(await classic.call(TOKEN, 'getMyDescription'), before);
});

test('Bots manage invite links, group photo and member permissions (native and Classic)', async () => {
  const native = require('../src/services/botv2.service');
  const key = classic.toHushaviaToken(TOKEN);
  const g = (await chats.createGroup(OWNER.id, { title: 'Links', member_ids: [U.id, BOT_ID] })).chat;
  const call = (method, args = {}, file = null) => native.call(key, method, { to: g.id, ...args }, file);
  // not an admin yet: refused
  await assert.rejects(call('invite.create', { name: 'promo' }), { status: 403 });
  await assert.rejects(call('conversation.permissions', { permissions: { links: false } }), { status: 403 });
  await chats.setMemberRole(OWNER.id, g.id, BOT_ID, 'admin', { rights: { invite_users: true, change_info: true } });

  const link = await call('invite.create', { name: 'promo', expire_hours: 24, limit: 2 });
  assert.match(link.link, /\/i\/[A-Za-z0-9_-]{8,32}$/);
  assert.equal(link.name, 'promo');
  assert.equal(link.limit, 2);
  assert.equal(link.joined, 0);
  assert.ok(new Date(link.expires_at) > new Date());
  const list = await call('invite.list');
  assert.ok(list.links.some((l) => l.link === link.link));
  // someone joins with it
  const C = await signup('+923290000071', 'Linker');
  await chats.joinByInvite(C.id, link.link.split('/').pop());
  assert.equal((await call('invite.list')).links.find((l) => l.link === link.link).joined, 1);
  const revoked = await call('invite.revoke', { link: link.link });
  assert.equal(revoked.revoked, true);
  await assert.rejects(chats.joinByInvite((await signup('+923290000072', 'Late')).id, link.link.split('/').pop()), /invalid or expired/);
  await assert.rejects(call('invite.revoke', { link: 'nope' }), { status: 400 });
  const primary = await call('invite.primary');
  assert.equal((await call('conversation.get')).invite_link, primary.link);

  // what members may send
  const perms = await call('conversation.permissions', { permissions: { links: false, media: false } });
  assert.deepEqual(perms, { media: false, links: false, polls: true, stickers: true, voice: true });
  await assert.rejects(call('conversation.permissions', { permissions: { dance: false } }), { status: 400 });
  await assert.rejects(messages.sendMessage(C.id, g.id, { type: 'text', text: 'see https://example.com' }), /links/i);
  assert.equal((await call('conversation.get')).permissions.links, false);

  // title, description, photo
  await call('conversation.title', { title: 'Links HQ' });
  await call('conversation.description', { description: 'Daily levels' });
  const dir = path.join(config.uploadDir, 'test');
  fs.mkdirSync(dir, { recursive: true });
  const png = path.join(dir, `gp-${Date.now()}.png`);
  fs.writeFileSync(png, Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da6364f8ff1f0003030200ef9a4f1e0000000049454e44ae426082', 'hex'));
  await call('conversation.photo', {}, { path: png, size: 70, mimetype: 'image/png', originalname: 'g.png' });
  let row = await db.one('SELECT title, description, avatar_media_id FROM chats WHERE id = $1', [g.id]);
  assert.equal(row.title, 'Links HQ');
  assert.equal(row.description, 'Daily levels');
  assert.ok(row.avatar_media_id);
  const txt = path.join(dir, `gp-${Date.now()}.txt`);
  fs.writeFileSync(txt, 'hello');
  await assert.rejects(call('conversation.photo', {}, { path: txt, size: 5, mimetype: 'text/plain', originalname: 'g.txt' }), { status: 400 });
  await call('conversation.photo', { remove: true });
  row = await db.one('SELECT avatar_media_id FROM chats WHERE id = $1', [g.id]);
  assert.equal(row.avatar_media_id, null);

  // Classic names for the same things
  const chat_id = classic.toGroupId(g.id);
  const created = await classic.call(TOKEN, 'createChatInviteLink', { chat_id, name: 'tg', member_limit: 5, expire_date: Math.floor(Date.now() / 1000) + 7200 });
  assert.equal(created.member_limit, 5);
  assert.equal(created.creator.id, BOT_ID);
  assert.ok(created.expire_date > Date.now() / 1000);
  assert.equal((await classic.call(TOKEN, 'revokeChatInviteLink', { chat_id, invite_link: created.invite_link })).is_revoked, true);
  assert.match(await classic.call(TOKEN, 'exportChatInviteLink', { chat_id }), /\/i\//);
  await classic.call(TOKEN, 'setChatPermissions', { chat_id, permissions: JSON.stringify({ can_send_polls: false, can_add_web_page_previews: true }) });
  assert.deepEqual((await call('conversation.get')).permissions, { media: false, links: true, polls: false, stickers: true, voice: true });
  await classic.call(TOKEN, 'deleteChatPhoto', { chat_id });
});

test('Bots limit one member, make sticker packs and read profile photos', async () => {
  const native = require('../src/services/botv2.service');
  const key = classic.toHushaviaToken(TOKEN);
  const M = await signup('+923290000081', 'Mira');
  const g = (await chats.createGroup(OWNER.id, { title: 'Limits', member_ids: [U.id, M.id, BOT_ID] })).chat;
  const call = (method, args = {}, file = null) => native.call(key, method, { to: g.id, ...args }, file);
  await assert.rejects(call('member.limit', { person: M.id, links: false }), { status: 403 }); // not an admin yet
  await chats.setMemberRole(OWNER.id, g.id, BOT_ID, 'admin', { rights: { ban_users: true } });
  const lim = await call('member.limit', { person: M.id, links: false, media: false, minutes: 60 });
  assert.equal(lim.links, false);
  assert.equal(lim.media, false);
  assert.equal(lim.polls, true);
  assert.ok(new Date(lim.until) > new Date());
  // only Mira is limited
  await assert.rejects(messages.sendMessage(M.id, g.id, { type: 'text', text: 'buy at https://example.com' }), /stopped you from sending links/);
  await messages.sendMessage(M.id, g.id, { type: 'text', text: 'plain words are fine' });
  await messages.sendMessage(U.id, g.id, { type: 'text', text: 'my link https://example.com' });
  const info = await call('conversation.member', { person: M.id });
  assert.equal(info.limits.links, false);
  await assert.rejects(call('member.limit', { person: OWNER.id, links: false }), { status: 403 }); // not an admin
  await assert.rejects(call('member.limit', { person: M.id, dance: false }), { status: 400 });
  // everything allowed lifts it
  const lifted = await call('member.limit', { person: M.id, links: true, media: true });
  assert.equal(lifted.links, true);
  assert.equal(lifted.until, null);
  await messages.sendMessage(M.id, g.id, { type: 'text', text: 'now https://example.com' });
  // Classic: restrictChatMember with can_send_* fields, then getChatMember says "restricted"
  const chat_id = classic.toGroupId(g.id);
  await classic.call(TOKEN, 'restrictChatMember', { chat_id, user_id: M.id, permissions: JSON.stringify({ can_send_polls: false, can_add_web_page_previews: false }) });
  const tg = await classic.call(TOKEN, 'getChatMember', { chat_id, user_id: M.id });
  assert.equal(tg.status, 'restricted');
  assert.equal(tg.can_send_messages, true);
  assert.equal(tg.can_send_polls, false);
  assert.equal(tg.can_add_web_page_previews, false);
  assert.equal(tg.until_date, 0);
  await classic.call(TOKEN, 'restrictChatMember', { chat_id, user_id: M.id, permissions: JSON.stringify({ can_send_messages: true }) });
  assert.equal((await classic.call(TOKEN, 'getChatMember', { chat_id, user_id: M.id })).status, 'member');

  // sticker packs
  const dir = path.join(config.uploadDir, 'test');
  fs.mkdirSync(dir, { recursive: true });
  const pixel = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da6364f8ff1f0003030200ef9a4f1e0000000049454e44ae426082', 'hex');
  const png = () => { const f = path.join(dir, `st-${Date.now()}-${Math.random()}.png`); fs.writeFileSync(f, pixel); return { path: f, size: pixel.length, mimetype: 'image/png', originalname: 's.png' }; };
  const pack = await native.call(key, 'sticker.pack.create', { title: 'Gold moods', name: 'gold_moods' });
  assert.equal(pack.name, 'gold_moods');
  await assert.rejects(native.call(key, 'sticker.pack.create', { title: 'Again', name: 'gold_moods' }), { status: 400 });
  const st = await native.call(key, 'sticker.add', { pack: 'gold_moods', emoji: '🔥' }, png());
  assert.match(st.sticker, /^sticker:\d+$/);
  await assert.rejects(native.call(key, 'sticker.add', { pack: pack.pack }, { ...png(), mimetype: 'text/plain' }), { status: 400 });
  const sent = await native.call(key, 'sticker.send', { to: CHAT.id, sticker: st.sticker });
  assert.equal(sent.sticker.sticker, st.sticker);
  assert.equal(sent.sticker.pack, pack.pack);
  assert.equal((await native.call(key, 'sticker.pack.get', { pack: pack.pack })).stickers.length, 1);
  // someone else's pack can't be changed
  const other = await require('../src/services/sticker.service').createPack(U.id, { title: 'Mine' });
  await assert.rejects(native.call(key, 'sticker.add', { pack: other.id }, png()), { status: 400 });
  // Classic names
  await classic.call(TOKEN, 'createNewStickerSet', { user_id: U.id, name: 'tg_set_by_xau_signals_bot', title: 'TG set', stickers: JSON.stringify([{ sticker: 'attach://a', emoji_list: ['😀'] }]) }, { a: png() });
  const set = await classic.call(TOKEN, 'getStickerSet', { name: 'tg_set_by_xau_signals_bot' });
  assert.equal(set.stickers.length, 1);
  assert.equal(set.stickers[0].emoji, '😀');
  const tgSent = await classic.call(TOKEN, 'sendSticker', { chat_id: U.id, sticker: set.stickers[0].file_id });
  assert.equal(tgSent.sticker.file_id, set.stickers[0].file_id);
  await classic.call(TOKEN, 'deleteStickerFromSet', { sticker: set.stickers[0].file_id });
  assert.equal((await classic.call(TOKEN, 'getStickerSet', { name: 'tg_set_by_xau_signals_bot' })).stickers.length, 0);
  await classic.call(TOKEN, 'deleteStickerSet', { name: 'tg_set_by_xau_signals_bot' });
  await native.call(key, 'sticker.pack.delete', { pack: pack.pack });

  // profile photos: only of people the bot knows, as they let others see them
  const avatar = await require('../src/services/media.service').registerUpload(U.id, png(), { kind: 'avatar' });
  await db.query('UPDATE users SET avatar_media_id = $2 WHERE id = $1', [U.id, avatar.id]);
  const photos = await native.call(key, 'person.photos', { person: U.id });
  assert.equal(photos.total, 1);
  assert.equal(photos.photos[0].file_id, String(avatar.id));
  await db.query("UPDATE users SET privacy_avatar = 'nobody' WHERE id = $1", [U.id]);
  assert.equal((await native.call(key, 'person.photos', { person: U.id })).total, 0);
  await db.query("UPDATE users SET privacy_avatar = 'everyone' WHERE id = $1", [U.id]);
  const stranger = await signup('+923290000082', 'Stranger');
  await assert.rejects(native.call(key, 'person.photos', { person: stranger.id }), { status: 400 });
  const tgPhotos = await classic.call(TOKEN, 'getUserProfilePhotos', { user_id: U.id });
  assert.equal(tgPhotos.total_count, 1);
  assert.equal(tgPhotos.photos[0][0].file_id, String(avatar.id));
});

test('Bots share and move a live location, roll a dice and send a round video', async () => {
  const native = require('../src/services/botv2.service');
  const key = classic.toHushaviaToken(TOKEN);
  const live = await native.call(key, 'place.send', { to: CHAT.id, lat: 24.86, lng: 67.0, live_minutes: 20 });
  assert.ok(live.place.live_until);
  assert.ok(new Date(live.place.live_until) - Date.now() > 59 * 60 * 1000, 'rounded up to an hour');
  const moved = await native.call(key, 'place.update', { to: CHAT.id, message: live.id, lat: 24.9, lng: 67.1, heading: 90 });
  assert.equal(moved.place.lat, 24.9);
  const stopped = await native.call(key, 'place.stop', { to: CHAT.id, message: live.id });
  assert.ok(new Date(stopped.place.live_until) <= new Date(Date.now() + 1000));
  await assert.rejects(native.call(key, 'place.update', { to: CHAT.id, message: live.id, lat: 1, lng: 1 }), { status: 400 });
  // a place that isn't live can't be moved
  const still = await native.call(key, 'place.send', { to: CHAT.id, lat: 1, lng: 1 });
  await assert.rejects(native.call(key, 'place.update', { to: CHAT.id, message: still.id, lat: 2, lng: 2 }), { status: 404 });
  // Classic
  const tg = await classic.call(TOKEN, 'sendLocation', { chat_id: U.id, latitude: 1, longitude: 2, live_period: 900 });
  assert.equal(tg.location.live_period, 900);
  const tgMoved = await classic.call(TOKEN, 'editMessageLiveLocation', { chat_id: U.id, message_id: tg.message_id, latitude: 3, longitude: 4 });
  assert.equal(tgMoved.location.latitude, 3);
  await classic.call(TOKEN, 'stopMessageLiveLocation', { chat_id: U.id, message_id: tg.message_id });

  const seen = new Set();
  for (let i = 0; i < 12; i += 1) { // under the 30 a minute a bot may send in one chat
    const d = await native.call(key, 'dice.send', { to: CHAT.id });
    assert.equal(d.dice.emoji, '🎲');
    assert.ok(d.dice.value >= 1 && d.dice.value <= 6);
    assert.equal(d.text, `🎲 ${d.dice.value}`);
    seen.add(d.dice.value);
  }
  assert.ok(seen.size >= 2, 'values vary');
  const ball = await classic.call(TOKEN, 'sendDice', { chat_id: U.id, emoji: '⚽' });
  assert.ok(ball.dice.value >= 1 && ball.dice.value <= 5);
  await assert.rejects(native.call(key, 'dice.send', { to: CHAT.id, emoji: '🍕' }), { status: 400 });

  const dir = path.join(config.uploadDir, 'bot-media');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, `round-${Date.now()}.mp4`);
  fs.writeFileSync(file, 'test');
  const round = await native.call(key, 'message.round_video', { to: CHAT.id }, { path: file, originalname: 'r.mp4', mimetype: 'video/mp4', size: 4 });
  assert.equal(round.attachment.kind, 'round_video');
  assert.equal((await db.one('SELECT type FROM messages WHERE id = $1', [round.id])).type, 'video_note');
  const file2 = path.join(dir, `round2-${Date.now()}.mp4`);
  fs.writeFileSync(file2, 'test');
  const tgRound = await classic.call(TOKEN, 'sendVideoNote', { chat_id: U.id, length: 240 }, { video_note: { path: file2, originalname: 'r.mp4', mimetype: 'video/mp4', size: 4 } });
  assert.ok(tgRound.video_note.file_id);
});

test('Classic forum lifecycle, scoped promotion, admin flags and poll ownership', async () => {
  const g = (await chats.createGroup(OWNER.id, { title: 'Forum', member_ids: [U.id, BOT_ID] })).chat;
  await chats.updateGroup(OWNER.id, g.id, { is_forum: true });
  const chat_id = classic.toGroupId(g.id);
  const run = (name, args = {}) => classic.call(TOKEN, name, { chat_id, ...args });
  await assert.rejects(run('createForumTopic', { name: 'Help' }), { status: 403 });
  await chats.setMemberRole(OWNER.id, g.id, BOT_ID, 'admin', { rights: { add_admins: true, ban_users: false } });
  await assert.rejects(run('promoteChatMember', { user_id: U.id, can_restrict_members: true }), { status: 403 });
  await assert.rejects(run('promoteChatMember', { user_id: U.id }), { status: 400 });
  await run('promoteChatMember', { user_id: U.id, can_invite_users: 'true', can_delete_messages: 'false' });
  const member = await run('getChatMember', { user_id: U.id });
  assert.equal(member.status, 'administrator');
  assert.equal(member.can_invite_users, true);
  assert.equal(member.can_delete_messages, false);
  assert.equal(member.can_restrict_members, false);
  assert.deepEqual((await run('getChatAdministrators')).find(x => x.user.id === U.id), member);
  await run('promoteChatMember', { user_id: U.id, can_invite_users: false });
  assert.equal((await run('getChatMember', { user_id: U.id })).status, 'member');
  const native = (method, rights) => require('../src/services/botv2.service').call(
    classic.toHushaviaToken(TOKEN), method, { to: g.id, person: U.id, rights });
  await assert.rejects(native('member.promote', { ban_users: true }), { status: 403 });
  await assert.rejects(native('member.promote', { invite_users: 'true' }), { status: 400 });
  await native('member.promote', { invite_users: true });
  const promoted = await native('conversation.member');
  assert.equal(promoted.rights.invite_users, true);
  assert.equal(promoted.rights.delete_messages, false);
  await native('member.demote');
  assert.equal((await native('conversation.member')).role, 'member');
  await run('setChatTitle', { title: 'New forum' });
  await run('setChatDescription', { description: 'Questions' });
  assert.equal((await run('getChat')).is_forum, true);
  const topic = await run('createForumTopic', { name: 'Help', icon_color: '7322096' });
  assert.equal(topic.icon_color, 0x6FB9F0);
  const thread = { message_thread_id: topic.message_thread_id };
  await run('editForumTopic', { ...thread, name: 'Support' });
  const post = await run('sendMessage', { ...thread, text: 'Welcome' });
  assert.equal(post.message_thread_id, topic.message_thread_id);
  assert.equal(post.is_topic_message, true);
  await run('pinChatMessage', { message_id: post.message_id });
  await run('unpinAllGeneralForumTopicMessages');
  assert.equal((await messages.listPins(U.id, g.id)).length, 1);
  await run('unpinAllForumTopicMessages', thread);
  assert.equal((await messages.listPins(U.id, g.id)).length, 0);
  const poll = await run('sendPoll', { ...thread, question: 'Ready?', options: '[{"text":"Yes"},{"text":"No"}]' });
  assert.equal(poll.message_thread_id, topic.message_thread_id);
  assert.equal(poll.poll.is_closed, false);
  assert.equal(poll.poll.options[0].voter_count, 0);
  await assert.rejects(classic.call(TOKEN, 'stopPoll', { chat_id: U.id, message_id: poll.message_id }), { status: 400 });
  assert.equal((await run('stopPoll', { message_id: poll.message_id })).is_closed, true);
  await run('closeForumTopic', thread);
  assert.equal((await db.one('SELECT is_closed FROM chat_topics WHERE id=$1', [topic.message_thread_id])).is_closed, true);
  await run('reopenForumTopic', thread);
  await run('deleteForumTopic', thread);
  await assert.rejects(run('reopenForumTopic', thread), /not found/i);
});

test('batch copy omits attribution and returns the exact inserted IDs, forward retains attribution', async () => {
  const ids = [];
  for (const text of ['alpha', 'beta']) ids.push((await classic.call(TOKEN, 'sendMessage', { chat_id: U.id, text })).message_id);
  const p = { chat_id: U.id, from_chat_id: U.id, message_ids: JSON.stringify(ids) };
  const copied = await classic.call(TOKEN, 'copyMessages', p);
  const forwarded = await classic.call(TOKEN, 'forwardMessages', p);
  assert.equal(copied.length, 2);
  assert.equal(forwarded.length, 2);
  for (const [i, x] of copied.entries()) {
    const row = await db.one('SELECT * FROM messages WHERE id=$1', [x.message_id]);
    assert.equal(row.text, ['alpha', 'beta'][i]);
    assert.equal(row.forwarded_from_name, null);
    assert.equal(row.forward_source_id, null);
    assert.equal((await db.one('SELECT forward_source_id FROM messages WHERE id=$1', [forwarded[i].message_id])).forward_source_id, ids[i]);
  }
  await assert.rejects(classic.call(TOKEN, 'deleteMessages', { chat_id: U.id, message_ids: 'bad' }), { status: 400 });
  assert.equal(await classic.call(TOKEN, 'deleteMessages', { chat_id: U.id, message_ids: copied.map(x => x.message_id) }), true);
  await classic.call(TOKEN, 'pinChatMessage', { chat_id: U.id, message_id: ids[0] });
  assert.equal(await classic.call(TOKEN, 'unpinAllChatMessages', { chat_id: U.id }), true);
  assert.equal((await messages.listPins(U.id, CHAT.id)).length, 0);
});

test('inline article callback edits are scoped to the originating bot and stop on manual edits', async () => {
  await bots.updateBot(OWNER.id, BOT_ID, { inline_placeholder: 'Search' });
  const waiting = bots.inlineQuery(U.id, { username: 'xau_signals_bot', q: 'price', timeout_ms: 3000 });
  const updates = () => classic.call(TOKEN, 'getUpdates', {});
  let query;
  for (let i = 0; !query && i < 15; i++) {
    await flush(50);
    query = (await updates()).find(x => x.inline_query?.query === 'price')?.inline_query;
  }
  assert.ok(query);
  await classic.call(TOKEN, 'answerInlineQuery', { inline_query_id: query.id, results: JSON.stringify([{
    type: 'article', id: 'a1', title: 'Quote', input_message_content: { message_text: '<b>Quote</b>', parse_mode: 'HTML' },
    reply_markup: { inline_keyboard: [[{ text: 'Refresh', callback_data: 'refresh' }]] },
  }]) });
  const result = await waiting;
  assert.equal(result.results[0].text, '**Quote**');
  const own = await chats.getOrCreatePrivate(U.id, OWNER.id);
  const sent = await bots.sendInlineResult(U.id, { chat_id: own.id, query_id: query.id, result_id: 'a1' });
  await bots.pressButton(OWNER.id, sent.id, { data: 'refresh' });
  const callback = (await updates()).find(x => x.callback_query?.data === 'refresh').callback_query;
  assert.ok(callback.inline_message_id);
  assert.equal(callback.message, undefined);
  const v2 = require('../src/services/botv2.service');
  const event = v2.event({ update_id: 1, callback_query: callback });
  assert.equal(event.press.inline_message_id, callback.inline_message_id);
  assert.equal(event.press.conversation, null);
  const args = { inline_message_id: callback.inline_message_id, text: 'Updated' };
  await assert.rejects(classic.call(TOKEN, 'editMessageText', { ...args, inline_message_id: 'bad' }), { status: 400 });
  assert.equal(await classic.call(TOKEN, 'editMessageText', args), true);
  assert.equal((await db.one('SELECT text FROM messages WHERE id=$1', [sent.id])).text, args.text);
  assert.equal(await classic.call(TOKEN, 'editMessageReplyMarkup', { inline_message_id: args.inline_message_id }), true);
  await messages.editMessage(U.id, sent.id, { text: 'Personal edit' });
  await assert.rejects(classic.call(TOKEN, 'editMessageText', args), { status: 400 });
});

test('private bot polls preserve anonymity and expose votes only on public polls', async () => {
  for (const anonymous of [true, false]) {
    const sent = await classic.call(TOKEN, 'sendPoll', {
      chat_id: U.id, question: 'Choice?', options: ['A', 'B'], is_anonymous: anonymous,
    });
    await messages.vote(U.id, sent.message_id, [0]);
    let events = [];
    for (let i = 0; i < 15; i++) {
      await flush(50);
      events = await classic.call(TOKEN, 'getUpdates');
      if (events.some(u => u.poll?.id === sent.poll.id)) break;
    }
    const poll = events.find(u => u.poll?.id === sent.poll.id).poll;
    assert.equal(poll.total_voter_count, 1);
    const answer = events.find(u => u.poll_answer?.poll_id === sent.poll.id);
    if (anonymous) assert.equal(answer, undefined);
    else {
      assert.equal(answer.poll_answer.user.id, U.id);
      assert.deepEqual(answer.poll_answer.option_ids, [0]);
    }
  }
});

test('owner console limits access, omits payloads and requeues a failed event once', async () => {
  const created = await bots.createBot(U.id, { name: 'Console', username: 'console_check_bot' });
  const id = created.bot.id;
  const c = await chats.getOrCreatePrivate(OWNER.id, id);
  await bots.callMethod(created.token, 'messages.send', { chat_id: c.id, text: 'Dashboard check' });
  const event = await bots.enqueue(id, { message: { text: 'private content' } });
  await db.query(`WITH archived AS (DELETE FROM bot_updates WHERE id=$1 RETURNING *)
    INSERT INTO bot_failed_updates(id,bot_id,payload,attempts,created_at,reason)
    SELECT id,bot_id,payload,20,created_at,'delivery_failed' FROM archived`, [event]);
  await assert.rejects(bots.consoleStats(OWNER.id, id), { status: 404 });
  await assert.rejects(bots.consoleRetry(OWNER.id, id, event), { status: 404 });
  await assert.rejects(bots.consoleRetry(OWNER.id, BOT_ID, event), { status: 404 });
  const report = await bots.consoleStats(U.id, id);
  assert.equal(report.audience.direct, 1);
  assert.equal(report.daily.length, 7);
  assert.equal(report.daily.reduce((n,d) => n + d.sent, 0), 1);
  assert.equal(report.delivery.failed, 1);
  assert.equal(report.failures[0].attempts, 20);
  assert.ok(!JSON.stringify(report).includes('private content'));
  const results = await Promise.allSettled([bots.consoleRetry(U.id, id, event), bots.consoleRetry(U.id, id, event)]);
  assert.equal(results.filter(r => r.status === 'fulfilled').length, 1);
  assert.equal((await bots.consoleStats(U.id, id)).delivery.failed, 0);
  assert.equal((await bots.callMethod(created.token, 'updates')).filter(e => e.message?.text === 'private content').length, 1);
  await bots.deleteBot(U.id, id);
});

test('Console logs: counts per method and recent errors for the owner only, never contents', async () => {
  const botlog = require('../src/services/botlog.service');
  const created = await bots.createBot(U.id, { name: 'Logs', username: 'logs_check_bot' });
  const id = created.bot.id;
  const c = await chats.getOrCreatePrivate(OWNER.id, id);
  // what the API routes do around every call
  const call = (key, method, params) => botlog.track(async () => {
    try {
      await bots.callMethod(key, method, params);
      botlog.done('v2', method, 200);
    } catch (e) {
      botlog.done('v2', method, e.status || 500, e.code, e.message);
    }
  });
  await call(created.token, 'messages.send', { chat_id: c.id, text: 'secret words in a message' });
  await call(created.token, 'messages.send', { chat_id: c.id, text: 'secret words again' });
  await call(created.token, 'messages.send', { chat_id: c.id, text: '' });
  await call('hsv_' + id + '_wrongwrongwrongwrongwrong', 'messages.send', { chat_id: c.id, text: 'x' }); // a wrong key logs nothing
  await assert.rejects(bots.consoleLogs(OWNER.id, id), { status: 404 }); // only the owner
  const log = await bots.consoleLogs(U.id, id);
  const send = log.methods.find(m => m.method === 'messages.send');
  assert.equal(send.calls, 3);
  assert.equal(send.errors, 1);
  assert.equal(log.errors.length, 1);
  assert.equal(log.errors[0].status, 400);
  assert.ok(log.errors[0].code);
  assert.equal(log.days.at(-1).calls, 3);
  assert.ok(!JSON.stringify(log).includes('secret words'));
  // another bot's log is separate
  const other = await bots.consoleLogs(U.id, (await bots.createBot(U.id, { name: 'Quiet', username: 'quiet_logs_bot' })).bot.id);
  assert.equal(other.methods.length, 0);
  await botlog.sweep();
  assert.equal((await bots.consoleLogs(U.id, id)).methods[0].calls, 3); // recent rows stay
  await bots.deleteBot(U.id, id);
});

test('BotForge: stats, share links, about text, transfer to another person', async () => {
  const forge = require('../src/services/botforge.service');
  const fid = await forge.ensure();
  const c = await chats.getOrCreatePrivate(OWNER.id, fid);
  const last = () => db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [c.id, fid]);
  await forge.onCallback(OWNER.id, c.id, null, `stats:${BOT_ID}`);
  assert.match((await last()).text, /Users: \d+/);
  await forge.onCallback(OWNER.id, c.id, null, `share:${BOT_ID}`);
  assert.match((await last()).reply_markup.inline_keyboard[1][0].copy_text.text, /\?start=promo1$/);
  await forge.onCallback(OWNER.id, c.id, null, `ebio:${BOT_ID}`);
  await messages.sendMessage(OWNER.id, c.id, { text: 'Gold signals every morning' });
  await flush(400);
  assert.equal((await db.one('SELECT bio FROM users WHERE id = $1', [BOT_ID])).bio, 'Gold signals every morning');
  // transfer to U and back
  await db.query("UPDATE users SET username = 'usman_t' WHERE id = $1 AND username IS NULL", [U.id]);
  const uname = (await db.one('SELECT username FROM users WHERE id = $1', [U.id])).username;
  await forge.onCallback(OWNER.id, c.id, null, `xfer:${BOT_ID}`);
  await messages.sendMessage(OWNER.id, c.id, { text: `@${uname}` });
  await flush(400);
  assert.match((await last()).text, /Give @xau_signals_bot to/);
  await forge.onCallback(OWNER.id, c.id, null, `xferyes:${BOT_ID}`);
  assert.equal(Number((await db.one('SELECT owner_id FROM bots WHERE user_id = $1', [BOT_ID])).owner_id), Number(U.id));
  await db.query('UPDATE bots SET owner_id = $2 WHERE user_id = $1', [BOT_ID, OWNER.id]); // back, for the tests after this
});

test('Button Maker: buttons sent first are kept, then the post text', async () => {
  const sysbots = require('../src/services/sysbots.service');
  const ids = await sysbots.ensure();
  const c = await chats.getOrCreatePrivate(U.id, ids.buttons);
  const bot = () => db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [c.id, ids.buttons]);
  await messages.sendMessage(U.id, c.id, { text: '/new' });
  await flush(300);
  await messages.sendMessage(U.id, c.id, { text: 'GOLD SELL - https://example.com/a\n\nJOIN VIP CHANNEL - https://example.com/b' });
  await flush(300);
  assert.match((await bot()).text, /Got 2 buttons/);
  await messages.sendMessage(U.id, c.id, { text: '🔶 GOLD SELL NOW 🔶' });
  await flush(500);
  const prev = await db.one(`SELECT reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 AND text = '🔶 GOLD SELL NOW 🔶'`, [c.id, ids.buttons]);
  assert.deepEqual(prev.reply_markup.inline_keyboard.map((r) => r[0].text), ['GOLD SELL', 'JOIN VIP CHANNEL']);
});

test('limited keys bind owner, expiry, scope and the active master key', async () => {
  const native = require('../src/services/botv2.service');
  const { bot } = await bots.createBot(U.id, { name: 'Access', username: 'limited_access_bot' });
  const opts = { scope: 'inspect', minutes: 15 };
  await assert.rejects(bots.issueLimitedKey(OWNER.id, bot.id, opts), { status: 404 });
  await assert.rejects(bots.issueLimitedKey(U.id, bot.id, { ...opts, minutes: -1 }), { status: 400 });
  const { token } = await bots.issueLimitedKey(U.id, bot.id, opts);
  assert.equal((await native.call(token, 'profile.get')).username, bot.username);
  await assert.rejects(native.call(token.replace('_inspect_', '_send_'), 'profile.get'), { status: 401 });
  await assert.rejects(native.call(token, 'message.send'), { status: 403 });
  const send = await bots.issueLimitedKey(U.id, bot.id, { ...opts, scope: 'send' });
  const chat = await chats.getOrCreatePrivate(OWNER.id, bot.id);
  await native.call(send.token, 'message.send', { to: chat.id, text: 'Hello' });
  for (const name of ['events.poll', 'hook.remove', 'profile.update', 'file.get']) {
    await assert.rejects(native.call(send.token, name), { status: 403 });
  }
  const now = Date.now;
  try {
    Date.now = () => now() + 901000;
    await assert.rejects(native.call(token, 'profile.get'), { status: 401 });
  } finally { Date.now = now; }
  await bots.regenerateToken(U.id, bot.id);
  await assert.rejects(native.call(token, 'profile.get'), { status: 401 });
  await bots.deleteBot(U.id, bot.id);
});

test('bot review, opt-in discovery, coin checkout concurrency and transfer', async () => {
  const platform = require('../src/services/botplatform.service');
  const native = require('../src/services/botv2.service');
  const verify = require('../src/services/verifybot.service');
  const seller = (await signup('+923290007891','Merchant')).id;
  const buyer = (await signup('+923290007892','Buyer')).id;
  const { bot, token } = await bots.createBot(seller,{name:'Bookstore',username:'phase_book_bot'});
  const chat = await chats.getOrCreatePrivate(buyer, bot.id);
  const listing = { category:'Education', payments:true };
  const info = {details:'Books and classes for language learners.'};
  await assert.rejects(platform.review(seller,bot.id,info),{status:403});
  await assert.rejects(platform.publish(seller,bot.id,listing),{status:403});
  const admin = await db.one("INSERT INTO admins(email,password_hash,role) VALUES ('botcheck@example.test','test','super_admin') RETURNING id,role");
  const photo = await db.one("INSERT INTO media(kind,mime,size_bytes,storage_path) VALUES ('avatar','image/png',120,'test-bot-review') RETURNING id");
  await db.query("UPDATE users SET last_name='Example',password_hash='test',username='bookmerchant',avatar_media_id=$2,created_at=now()-interval '90 days' WHERE id=$1",[seller,photo.id]);
  const prev = await settings.get('verify_plus_months');
  await settings.update({verify_plus_months:0});
  try {
    const request = await platform.review(seller,bot.id,info);
    const review = await db.one('SELECT id FROM verify_requests WHERE code=$1',[request.code]);
    await verify.adminDecide(admin,review.id,{approve:true});
  } finally { await settings.update({verify_plus_months:prev}); }
  assert.equal((await db.one('SELECT is_verified FROM users WHERE id=$1',[seller])).is_verified,false);
  const search = () => platform.store(buyer,{q:'phase_book_bot'});
  assert.equal((await search()).items.length,0);
  await platform.publish(seller,bot.id,listing);
  assert.equal((await search()).items.length,1);
  const p = {to:chat.id,title:'Book',amount:20,reference:'book1'};
  const create = args => native.call(token,'invoice.create',args);
  const inv = await create(p);
  assert.equal((await create(p)).id, inv.id);
  await assert.rejects(create({...p,amount:21}),{status:409});
  const confirm = {amount:20,confirm:true};
  await assert.rejects(platform.checkout(seller,inv.id,confirm),{status:404});
  await assert.rejects(platform.checkout(buyer,inv.id,{amount:19,confirm:true}),{status:400});
  await assert.rejects(platform.checkout(buyer,inv.id,confirm),{code:'not_enough_coins'});
  assert.equal((await platform.checkout(buyer,inv.id)).status,'pending');
  await db.query('UPDATE users SET coins=100 WHERE id=$1',[buyer]);
  const paid = await Promise.all([1,2].map(()=>platform.checkout(buyer,inv.id,confirm)));
  assert.ok(paid.every(r=>r.status==='paid'));
  assert.equal((await native.call(token,'invoice.get',p)).status,'paid');
  assert.equal(Number((await db.one('SELECT coins FROM users WHERE id=$1',[buyer])).coins),80);
  // Hushavia's 10% fee stays out of the developer's coins
  assert.equal(Number((await db.one('SELECT coins FROM users WHERE id=$1',[seller])).coins),18);
  assert.equal((await native.call(token,'invoice.get',p)).fee,2);
  const next = await create({...p,reference:'book2'});
  await db.query("UPDATE bot_invoices SET expires_at=now()-interval '1 minute' WHERE id=$1",[next.id]);
  await assert.rejects(platform.checkout(buyer,next.id,confirm),{status:409});
  await bots.webAppInit(buyer,bot.id);
  const summary = await platform.dashboard(seller,bot.id);
  assert.equal(Number(summary.launches),1);
  assert.equal(Number(summary.earned),18);
  await assert.rejects(platform.dashboard(buyer,bot.id),{status:404});
  // refund: the buyer gets all 20 back, the developer gives back the 18 they got; once only
  await assert.rejects(native.call(token,'invoice.refund',{reference:'book2'}),{status:409});
  const back = await native.call(token,'invoice.refund',{reference:'book1'});
  assert.equal(back.status,'refunded');
  assert.equal((await native.call(token,'invoice.refund',{reference:'book1'})).status,'refunded');
  assert.equal(Number((await db.one('SELECT coins FROM users WHERE id=$1',[buyer])).coins),100);
  assert.equal(Number((await db.one('SELECT coins FROM users WHERE id=$1',[seller])).coins),0);
  assert.equal(Number((await platform.dashboard(seller,bot.id)).earned),0);
  await bots.transferBot(seller,bot.id,buyer);
  assert.equal((await search()).items.length,0);
  assert.equal((await platform.dashboard(buyer,bot.id)).is_verified,false);
  await assert.rejects(platform.checkout(buyer,next.id,confirm),{status:404});
});

test('a bot can put at most 30 messages a minute into one private chat (copies count each one)', async () => {
  rateLimit.reset();
  const made = await bots.createBot(OWNER.id, { name: 'Pace', username: 'phase_pace_bot' });
  const TOKEN = made.classic_token; // this test's own bot (earlier tests change the shared one)
  await chats.getOrCreatePrivate(U.id, made.bot.id);
  const one = await classic.call(TOKEN, 'sendMessage', { chat_id: U.id, text: 'pace 1' });
  for (let i = 2; i <= 28; i += 1) await classic.call(TOKEN, 'sendMessage', { chat_id: U.id, text: `pace ${i}` });
  // 28 sent: a copy of 3 doesn't fit, nothing of it is sent; a copy of 2 does
  await assert.rejects(classic.call(TOKEN, 'copyMessages', { chat_id: U.id, from_chat_id: U.id, message_ids: JSON.stringify([one.message_id, one.message_id + 1, one.message_id + 2]) }),
    (e) => classic.errorBody(e).status === 429);
  await classic.call(TOKEN, 'copyMessages', { chat_id: U.id, from_chat_id: U.id, message_ids: JSON.stringify([one.message_id, one.message_id + 1]) });
  await assert.rejects(classic.call(TOKEN, 'sendMessage', { chat_id: U.id, text: 'one too many' }), (e) => classic.errorBody(e).status === 429);
  rateLimit.reset();
});

test('Login with Hushavia: listed sites only, one-time code bound to the bot and the page', async () => {
  const native = require('../src/services/botv2.service');
  const login = require('../src/services/login.service');
  rateLimit.reset();
  const owner = (await signup('+923290007901', 'Site Owner')).id;
  const person = (await signup('+923290007902', 'Visitor')).id;
  const other = await bots.createBot(owner, { name: 'Other', username: 'phase_other_login_bot' });
  const { bot, token } = await bots.createBot(owner, { name: 'Shop Login', username: 'phase_shop_login_bot' });
  const page = 'https://shop.example.com/auth/done';
  // only https addresses (or localhost while developing), at most 5
  await assert.rejects(bots.updateBot(owner, bot.id, { login_origins: ['ftp://shop.example.com'] }), { status: 400 });
  await assert.rejects(bots.updateBot(owner, bot.id, { login_origins: ['http://shop.example.com'] }), { status: 400 });
  const saved = await bots.updateBot(owner, bot.id, { login_origins: ['https://shop.example.com/any/path', 'http://localhost:3000'] });
  assert.deepEqual(saved.login_origins, ['https://shop.example.com', 'http://localhost:3000']);
  // a site that isn't listed can't use the bot
  await assert.rejects(login.check(person, { bot: bot.username, redirect_uri: 'https://evil.example.com/cb' }), { status: 403 });
  const ask = await login.check(person, { bot: bot.username, redirect_uri: page });
  assert.equal(ask.site, 'https://shop.example.com');
  assert.equal(ask.bot.username, bot.username);
  const { redirect } = await login.authorize(person, { bot: bot.username, redirect_uri: page, state: 'xyz' });
  const back = new URL(redirect);
  assert.equal(back.origin + back.pathname, page);
  assert.equal(back.searchParams.get('state'), 'xyz');
  const code = back.searchParams.get('code');
  // another bot, another page, a limited key: no
  await assert.rejects(native.call(other.token, 'login.exchange', { code, redirect_uri: page }), { status: 400 });
  await assert.rejects(native.call(token, 'login.exchange', { code, redirect_uri: 'https://shop.example.com/other' }), { status: 400 });
  const lim = await bots.issueLimitedKey(owner, bot.id, { scope: 'send', minutes: 15 });
  await assert.rejects(native.call(lim.token, 'login.exchange', { code, redirect_uri: page }), { status: 403 });
  const got = await native.call(token, 'login.exchange', { code, redirect_uri: page });
  assert.equal(got.user.id, Number(person));
  assert.equal(got.user.first_name, 'Visitor');
  assert.equal(got.user.phone, undefined); // never the phone number
  // once only
  await assert.rejects(native.call(token, 'login.exchange', { code, redirect_uri: page }), { status: 400 });
  // and not after 2 minutes
  const late = new URL((await login.authorize(person, { bot: bot.username, redirect_uri: page })).redirect).searchParams.get('code');
  await db.query("UPDATE login_codes SET expires_at = now() - interval '1 second'");
  await assert.rejects(native.call(token, 'login.exchange', { code: late, redirect_uri: page }), { status: 400 });
  rateLimit.reset();
});

test('business bots: Plus only, owner’s private chats go to the bot, it answers as the owner within 24 hours, pause and disconnect', async () => {
  const native = require('../src/services/botv2.service');
  const business = require('../src/services/businessbot.service');
  rateLimit.reset();
  const shop = (await signup('+923290008101', 'Shop Owner')).id;
  const buyer = (await signup('+923290008102', 'Customer')).id;
  const dev = (await signup('+923290008103', 'Bot Maker')).id;
  const made = await bots.createBot(dev, { name: 'Assistant', username: 'phase_assist_bot' });
  const T = made.classic_token;
  const updates = async () => {
    const list = await classic.call(T, 'getUpdates', {});
    if (list.length) await classic.call(T, 'getUpdates', { offset: String(list[list.length - 1].update_id + 1) });
    return list;
  };
  // Plus only
  await assert.rejects(business.connect(shop, { username: 'phase_assist_bot' }), { status: 403 });
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [shop]);
  await assert.rejects(business.connect(shop, { username: 'no_such_bot' }), { status: 404 });
  const conn = await business.connect(shop, { username: '@Phase_Assist_Bot', chats: 'all' });
  assert.equal(conn.bot.username, 'phase_assist_bot');
  assert.equal(conn.can_reply, true);
  let ups = await updates();
  const bc = ups.find((u) => u.business_connection).business_connection;
  assert.equal(bc.user.id, Number(shop));
  assert.equal(bc.is_enabled, true);
  const id = bc.id;
  assert.equal((await classic.call(T, 'getBusinessConnection', { business_connection_id: id })).id, id);
  assert.equal((await native.call(made.token, 'business.get', { connection: id })).person.id, Number(shop));
  await assert.rejects(classic.call(T, 'getBusinessConnection', { business_connection_id: 'nope' }), { status: 400 });

  // the customer writes to the shop → the bot gets it
  const chat = await chats.getOrCreatePrivate(buyer, shop);
  await messages.sendMessage(buyer, chat.id, { text: 'price of the gold ring?' });
  await flush();
  ups = await updates();
  const bm = ups.find((u) => u.business_message).business_message;
  assert.equal(bm.business_connection_id, id);
  assert.equal(bm.text, 'price of the gold ring?');
  // the native event
  await messages.sendMessage(buyer, chat.id, { text: 'and delivery?' });
  await flush();
  const ev = (await native.call(made.token, 'events.poll', {})).events.find((e) => e.kind === 'business_message');
  assert.equal(ev.business_message.connection, id);
  assert.equal(ev.business_message.message.text, 'and delivery?');
  await native.call(made.token, 'events.poll', { after: ev.event_id });

  // the bot answers as the owner, marked "via @bot"; its own answer isn't sent back to it
  const reply = await classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'Rs 25,000 — delivery in 2 days' });
  assert.equal(reply.business_connection_id, id);
  assert.equal(reply.from.id, Number(shop));
  const row = await db.one('SELECT sender_id, via_bot_id FROM messages WHERE id = $1', [reply.message_id]);
  assert.equal(Number(row.sender_id), Number(shop));
  assert.equal(Number(row.via_bot_id), Number(made.bot.id));
  const seen = (await messages.listMessages(buyer, chat.id, {})).messages.find((m) => m.id === reply.message_id);
  assert.equal(seen.via_bot.username, 'phase_assist_bot');
  await flush();
  assert.equal((await updates()).filter((u) => u.business_message).length, 0);
  // the native way, with the chat id
  const r2 = await native.call(made.token, 'message.send', { business: id, to: chat.id, text: 'Anything else?' });
  assert.equal(r2.author.id, Number(shop));
  // text only, no buttons
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'x', reply_markup: JSON.stringify({ inline_keyboard: [[{ text: 'A', callback_data: 'a' }]] }) }), { status: 400 });
  // "typing…" as the owner
  assert.equal(await classic.call(T, 'sendChatAction', { business_connection_id: id, chat_id: buyer, action: 'typing' }), true);

  // the owner takes over the chat
  assert.deepEqual(await business.chatState(shop, chat.id), { managed: true, paused: false, bot: { id: Number(made.bot.id), username: 'phase_assist_bot', name: 'Assistant' }, can_reply: true });
  await business.setPaused(shop, chat.id, true);
  assert.equal((await business.chatState(shop, chat.id)).paused, true);
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'hello?' }), { status: 403 });
  await messages.sendMessage(buyer, chat.id, { text: 'are you there?' });
  await flush();
  assert.equal((await updates()).filter((u) => u.business_message).length, 0, 'a paused chat isn’t sent to the bot');
  await business.setPaused(shop, chat.id, false);

  // only within 24 hours of the customer's last message
  await db.query(`UPDATE messages SET created_at = now() - interval '25 hours' WHERE chat_id = $1 AND sender_id = $2`, [chat.id, buyer]);
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'late' }), { status: 403 });
  await db.query(`UPDATE messages SET created_at = now() WHERE chat_id = $1 AND sender_id = $2`, [chat.id, buyer]);

  // only the chats the owner chose: contacts only → a stranger's chat isn't the bot's
  await business.connect(shop, { username: 'phase_assist_bot', chats: 'contacts' });
  await updates();
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'not yours' }), { status: 403 });
  assert.equal((await business.chatState(shop, chat.id)).managed, false);
  // can't reply → no answers
  await business.connect(shop, { username: 'phase_assist_bot', chats: 'all', can_reply: false });
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'no' }), { status: 403 });
  // another bot can't use this connection
  const otherBot = await bots.createBot(dev, { name: 'Other', username: 'phase_other_assist_bot' });
  await assert.rejects(classic.call(otherBot.classic_token, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'hi' }), { status: 400 });
  // Plus ended → the bot stops
  await business.connect(shop, { username: 'phase_assist_bot', chats: 'all' });
  await db.query(`UPDATE users SET premium_until = now() - interval '1 day' WHERE id = $1`, [shop]);
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'hi' }), { status: 403 });
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [shop]);
  // stories need their own permission
  await assert.rejects(native.call(made.token, 'story.post', { business: id }), { status: 403 });
  // disconnect: the bot is told, and the connection is gone
  await updates();
  await business.disconnect(shop);
  const off = (await updates()).find((u) => u.business_connection).business_connection;
  assert.equal(off.is_enabled, false);
  await assert.rejects(classic.call(T, 'sendMessage', { business_connection_id: id, chat_id: buyer, text: 'bye' }), { status: 400 });
  assert.deepEqual(await business.chatState(shop, chat.id), { managed: false });
  rateLimit.reset();
});

test('message effects, coin gifts from the owner’s monthly budget, paid photos and channel promotions for bots', async () => {
  const native = require('../src/services/botv2.service');
  const extras = require('../src/services/botextras.service');
  const coins = require('../src/services/coin.service');
  const boosts = require('../src/services/boost.service');
  rateLimit.reset();
  const dev = (await signup('+923290008201', 'Gift Dev')).id;
  const fan = (await signup('+923290008202', 'Fan')).id;
  const stranger = (await signup('+923290008203', 'Stranger')).id;
  const made = await bots.createBot(dev, { name: 'Rewards', username: 'phase_reward_bot' });
  const T = made.classic_token;
  const chat = await chats.getOrCreatePrivate(fan, made.bot.id);
  const bal = async (id) => Number((await db.one('SELECT coins FROM users WHERE id = $1', [id])).coins);

  // effects: text only, from the list
  const fx = await classic.call(T, 'sendMessage', { chat_id: fan, text: 'You won!', message_effect_id: 'confetti' });
  assert.equal(fx.effect_id, 'confetti');
  assert.equal((await native.call(made.token, 'message.send', { to: chat.id, text: 'Yay', effect: 'hearts' })).effect, 'hearts');
  await assert.rejects(classic.call(T, 'sendMessage', { chat_id: fan, text: 'x', message_effect_id: 'explosion' }), { status: 400 });
  assert.equal((await messages.listMessages(fan, chat.id, {})).messages.find((m) => m.id === fx.message_id).meta.effect, 'confetti');

  // gifts: off until the owner sets a budget
  await assert.rejects(native.call(made.token, 'gift.send', { person: fan, amount: 5 }), { code: 'gifts_off' });
  await assert.rejects(extras.setBudget(fan, made.bot.id, { coins: 10 }), { status: 404 });
  await assert.rejects(extras.setBudget(dev, made.bot.id, { coins: -1 }), { status: 400 });
  assert.deepEqual(await extras.setBudget(dev, made.bot.id, { coins: 30 }), { budget: 30, spent: 0, left: 30 });
  await assert.rejects(native.call(made.token, 'gift.send', { person: fan, amount: 5 }), { code: 'owner_balance' });
  await db.tx((c) => coins.change(c, dev, 100, 'admin', {}));
  const g = await native.call(made.token, 'gift.send', { person: fan, amount: 20, note: 'Thanks for joining' });
  assert.equal(g.amount, 20);
  assert.equal(g.budget_left, 10);
  assert.equal(await bal(dev), 80);
  assert.equal(await bal(fan), 20);
  const tx = await db.one(`SELECT kind, note FROM coin_tx WHERE user_id = $1 ORDER BY id DESC LIMIT 1`, [fan]);
  assert.equal(tx.kind, 'gift_received');
  assert.match(tx.note, /@phase_reward_bot/);
  // over the budget, to someone with no chat with the bot, to the owner, wrong amounts
  await assert.rejects(native.call(made.token, 'gift.send', { person: fan, amount: 11 }), { code: 'budget_used' });
  await assert.rejects(native.call(made.token, 'gift.send', { person: stranger, amount: 1 }), { status: 404 });
  await assert.rejects(native.call(made.token, 'gift.send', { person: dev, amount: 1 }), { status: 400 });
  await assert.rejects(native.call(made.token, 'gift.send', { person: fan, amount: 0 }), { status: 400 });
  // two at once can't both fit in the last 10
  const both = await Promise.allSettled([1, 2].map(() => native.call(made.token, 'gift.send', { person: fan, amount: 6 })));
  assert.equal(both.filter((x) => x.status === 'fulfilled').length, 1);
  assert.deepEqual(await native.call(made.token, 'gift.budget', {}), { budget: 30, spent: 26, left: 4 });
  assert.equal((await classic.call(T, 'sendCoinGift', { user_id: fan, amount: 4 })).budget_left, 0);
  assert.equal(Number((await require('../src/services/botplatform.service').dashboard(dev, made.bot.id)).gifts_month), 30);
  // next month starts again
  await db.query(`UPDATE bot_gifts SET created_at = date_trunc('month', now()) - interval '1 day' WHERE bot_id = $1`, [made.bot.id]);
  assert.equal((await native.call(made.token, 'gift.budget', {})).left, 30);

  // paid photos: a verified bot that accepts coins
  const dir = path.join(config.uploadDir, 'test');
  fs.mkdirSync(dir, { recursive: true });
  const pixel = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d4944415478da6364f8ff1f0003030200ef9a4f1e0000000049454e44ae426082', 'hex');
  const png = () => {
    const f = path.join(dir, `paid-${Date.now()}-${Math.random()}.png`);
    fs.writeFileSync(f, pixel);
    return { path: f, size: pixel.length, mimetype: 'image/png', originalname: 'p.png' };
  };
  const media = JSON.stringify([{ type: 'photo', media: 'attach://pic' }]);
  await assert.rejects(classic.call(T, 'sendPaidMedia', { chat_id: fan, star_count: 15, media }, { pic: png() }), { code: 'payments_off' });
  await db.query('UPDATE users SET is_verified = true WHERE id = $1', [made.bot.id]);
  await db.query('UPDATE bots SET accept_coins = true WHERE user_id = $1', [made.bot.id]);
  await assert.rejects(classic.call(T, 'sendPaidMedia', { chat_id: fan, star_count: 0, media }, { pic: png() }), { status: 400 });
  const post = await classic.call(T, 'sendPaidMedia', { chat_id: fan, star_count: 15, payload: 'set-7', caption: 'Full chart', media }, { pic: png() });
  assert.equal(post.paid_media.star_count, 15);
  assert.equal(post.paid_media.payload, 'set-7');
  // locked for the fan: no file, the price, and the file itself isn't reachable
  const locked = (await messages.listMessages(fan, chat.id, {})).messages.find((m) => m.id === post.message_id);
  assert.equal(locked.media, null);
  assert.deepEqual([locked.meta.paid.price, locked.meta.paid.locked], [15, true]);
  assert.equal(locked.meta.paid.payload, undefined, 'the bot’s payload stays with the bot');
  const mediaId = (await db.one('SELECT media_id FROM messages WHERE id = $1', [post.message_id])).media_id;
  await assert.rejects(require('../src/services/media.service').getAccessible(fan, mediaId), { status: 404 });
  // can't be forwarded to get around it
  const other = await chats.getOrCreatePrivate(fan, stranger);
  await assert.rejects(messages.forwardMessages(fan, { from_chat_id: chat.id, message_ids: [post.message_id], to_chat_ids: [other.id] }), { status: 404 });
  // paying: the exact price, enough coins
  await assert.rejects(extras.unlock(fan, post.message_id, { amount: 14, confirm: true }), { code: 'confirm' });
  await assert.rejects(extras.unlock(stranger, post.message_id, { amount: 15, confirm: true }), { status: 404 });
  await db.query('UPDATE users SET coins = 40 WHERE id = $1', [fan]);
  const before = await bal(dev);
  const paid = await Promise.all([1, 2].map(() => extras.unlock(fan, post.message_id, { amount: 15, confirm: true })));
  assert.equal(paid.filter((x) => x.paid).length, 1, 'paid once');
  assert.equal(await bal(fan), 25);
  assert.equal(await bal(dev), before + 14); // 10% fee (rounded down) stays with Hushavia
  assert.ok(paid[0].message.media && paid[0].message.media.id);
  assert.equal(paid[0].message.meta.paid.locked, false);
  assert.ok(await require('../src/services/media.service').getAccessible(fan, mediaId));
  // the bot hears about it, and can list who paid
  const ev = (await native.call(made.token, 'events.poll', {})).events.find((e) => e.kind === 'paid_purchase');
  assert.deepEqual([ev.paid_purchase.person.id, ev.paid_purchase.payload, ev.paid_purchase.amount], [Number(fan), 'set-7', 15]);
  assert.equal((await native.call(made.token, 'paid.buyers', { message: post.message_id })).buyers[0].person.id, Number(fan));
  // resend by file_id, the native way
  const again = await native.call(made.token, 'paid.send', { to: chat.id, file_id: mediaId, price: 3, text: 'cheaper' });
  assert.equal(again.paid.price, 3);
  await assert.rejects(native.call(made.token, 'paid.send', { to: chat.id, file_id: 999999, price: 3 }), { status: 400 });

  // channel promotions: admin bots can list them and hear about new ones
  const ch = await chats.createChannel(dev, { title: 'Reward Deals', username: 'reward_deals_pk', is_public: true });
  const chId = ch.id || ch.chat.id;
  await db.query(`INSERT INTO chat_members (chat_id, user_id, role) VALUES ($1, $2, 'admin') ON CONFLICT (chat_id, user_id) DO UPDATE SET role = 'admin'`, [chId, made.bot.id]);
  await native.call(made.token, 'events.poll', { after: ev.event_id });
  await db.tx((c) => coins.change(c, dev, 1000, 'admin', {}));
  await boosts.boost(dev, chId, { days: 1 });
  await flush();
  const be = (await native.call(made.token, 'events.poll', { after: ev.event_id })).events.find((e) => e.kind === 'boost');
  assert.equal(be.boost.by.id, Number(dev));
  assert.equal(be.boost.days, 1);
  const list = await native.call(made.token, 'conversation.boosts', { to: chId });
  assert.equal(list.boosts.length, 1);
  assert.ok(list.promoted_until);
  const cb = await classic.call(T, 'getUserChatBoosts', { chat_id: -(1000000000000 + Number(chId)), user_id: dev });
  assert.equal(cb.boosts.length, 1);
  assert.equal((await classic.call(T, 'getUserChatBoosts', { chat_id: -(1000000000000 + Number(chId)), user_id: fan })).boosts.length, 0);
  // not an admin → no list
  await db.query(`UPDATE chat_members SET role = 'member' WHERE chat_id = $1 AND user_id = $2`, [chId, made.bot.id]);
  await assert.rejects(native.call(made.token, 'conversation.boosts', { to: chId }), { status: 403 });
  rateLimit.reset();
});
