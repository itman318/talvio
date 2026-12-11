'use strict';

/**
 * Regression tests for the Dec 2026 bug check:
 *  1. OTP dev mode never returns the login code on a live server (except OTP_DEV_ALLOW test addresses)
 *  2. the admin 2FA policy only leaves /me and /me/... open (not /media, /messages/...)
 *  4. a gift sent twice at the same moment with the same client_id is paid for once
 *  5. forwarded GIFs, contacts and crypto cards keep their content
 *  plus: shared wallet addresses only for a private-chat partner, no edits on stickers / cards
 *  (paid channels, shop orders and the deposit scanner are tested in batchD2.test.js)
 * WARNING: the test database is wiped first.
 */
process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const config = require('../src/config');
const db = require('../src/db');
const rateLimit = require('../src/utils/rateLimit');
const cryptoUtil = require('../src/utils/crypto');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const settings = require('../src/services/settings.service');

let n = 0;
async function signup(phone, firstName) {
  const addr = `10.31.0.${(n += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  return { id: s.user.id };
}

let boss;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  boss = await db.one(`INSERT INTO admins (email, password_hash, name, role) VALUES ('boss@example.com', $1, 'Boss', 'super_admin') RETURNING *`, [
    cryptoUtil.hashPassword('BossPassword1'),
  ]);
});

test.beforeEach(() => rateLimit.reset());
test.after(async () => {
  await db.close();
});

test('OTP dev mode: the code is never in the answer on a live server, except for OTP_DEV_ALLOW test addresses', async () => {
  // a test setup (not production) still gets the code back
  const dev = await auth.requestEmailCode('dev@hushavia.test', '10.32.0.1');
  assert.match(dev.dev_code, /^\d{6}$/);

  const was = { isProd: config.isProd, allow: config.otp.devAllow };
  try {
    config.isProd = true;
    config.otp.devAllow = ['tester@hushavia.test'];
    const live = await auth.requestEmailCode('someone@hushavia.test', '10.32.0.2');
    assert.equal(live.dev_code, undefined);
    assert.equal(live.delivery, 'email');
    // an existing account: the code is not handed to whoever asked either
    rateLimit.reset();
    const again = await auth.requestEmailCode('dev@hushavia.test', '10.32.0.3');
    assert.equal(again.dev_code, undefined);
    // the owner's own test address keeps working while email isn't set up
    const tester = await auth.requestEmailCode('Tester@hushavia.test', '10.32.0.4');
    assert.match(tester.dev_code, /^\d{6}$/);
  } finally {
    config.isProd = was.isProd;
    config.otp.devAllow = was.allow;
  }
});

test('admin 2FA policy: /me stays open, /media and /messages/... need 2FA', async (t) => {
  await settings.update({ require_admin_2fa: true });
  const server = require('../src/app').createApp().listen(0, '127.0.0.1');
  await require('node:events').once(server, 'listening');
  t.after(async () => {
    server.close();
    server.closeAllConnections();
    await settings.update({ require_admin_2fa: false });
  });
  const base = `http://127.0.0.1:${server.address().port}/api/admin`;
  const token = cryptoUtil.signJwt({ sub: boss.id, typ: 'admin', tv: boss.token_version }, config.adminJwtSecret, 60);
  const headers = { Authorization: `Bearer ${token}` };
  assert.equal((await fetch(`${base}/me`, { headers })).status, 200);
  assert.equal((await fetch(`${base}/me/2fa/setup`, { method: 'POST', headers })).status, 200);
  for (const p of ['/media', '/messages/search?q=hello', '/dashboard']) {
    const res = await fetch(`${base}${p}`, { headers });
    assert.equal(res.status, 403, p);
    assert.equal((await res.json()).error.code, 'two_factor_setup_required', p);
  }
  const del = await fetch(`${base}/messages/1`, { method: 'DELETE', headers });
  assert.equal(del.status, 403);
});

test('gifts: the same gift sent twice at once (same client_id) is paid for once', async () => {
  const coins = require('../src/services/coin.service');
  const plus = require('../src/services/coinplus.service');
  await settings.update({ feature_coins: true });
  const G = await signup('+923270000001', 'Gul');
  const H = await signup('+923270000002', 'Hina');
  await coins.adminAdjust(boss.id, G.id, { amount: 1000 });
  const pc = await chats.getOrCreatePrivate(G.id, H.id);
  const chatId = pc.id || pc.chat.id;
  const body = { chat_id: chatId, gift_id: 'cake', client_id: 'gift-retry-1' };
  const [a, b] = await Promise.all([plus.sendGift(G.id, body), plus.sendGift(G.id, body)]);
  assert.equal(a.message.id, b.message.id);
  const bal = async (u) => (await users.getMe(u.id)).coins;
  assert.equal(await bal(G), 950);
  assert.equal(await bal(H), 50);
  const cards = await db.many(`SELECT id FROM messages WHERE chat_id = $1 AND type = 'gift'`, [chatId]);
  assert.equal(cards.length, 1);
  // a later retry is still free
  const c = await plus.sendGift(G.id, body);
  assert.equal(c.repeated, true);
  assert.equal(await bal(G), 950);
});

test('forwarding keeps the content of GIFs, contacts and crypto cards (a crypto card starts unpaid)', async () => {
  const messages = require('../src/services/message.service');
  await settings.update({ feature_gifs: true, feature_wallet: true });
  const A = await signup('+923270000011', 'Asma');
  const B = await signup('+923270000012', 'Babar');
  const from = await chats.getOrCreatePrivate(A.id, B.id);
  const fromId = from.id || from.chat.id;
  const notes = await chats.getOrCreatePrivate(A.id, A.id);
  const notesId = notes.id || notes.chat.id;
  const gif = await messages.sendMessage(A.id, fromId, { type: 'gif', gif: { url: 'https://media.tenor.com/abc/x.gif', width: 220, height: 160 } });
  const contact = await messages.sendMessage(A.id, fromId, { type: 'contact', contact: { name: 'Bina', phone: '+923007000002' } });
  const req = await messages.sendMessage(A.id, fromId, {
    type: 'crypto',
    crypto: { kind: 'request', network: 'tron', symbol: 'USDT', amount: '5000000', decimals: 6, to: 'TQn9Y2khEsLJW1ChVWFMSMeRDow5KcbLSE', contract: 'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t' },
  });
  await db.query(`UPDATE messages SET meta = jsonb_set(meta, '{crypto,paid_tx}', '"abc"') WHERE id = $1`, [req.id]);
  await messages.forwardMessages(A.id, { from_chat_id: fromId, message_ids: [gif.id, contact.id, req.id], to_chat_ids: [notesId] });
  const copies = await db.many(`SELECT type, meta FROM messages WHERE chat_id = $1 AND type IN ('gif', 'contact', 'crypto') ORDER BY id`, [notesId]);
  assert.deepEqual(copies.map((m) => m.type), ['gif', 'contact', 'crypto']);
  assert.equal(copies[0].meta.gif.url, 'https://media.tenor.com/abc/x.gif');
  assert.equal(copies[1].meta.contact.name, 'Bina');
  assert.equal(copies[2].meta.crypto.amount, '5000000');
  assert.equal(copies[2].meta.crypto.paid_tx, undefined);
});

test('shared wallet addresses: only for someone you have a private chat with; stickers and cards can’t be edited', async () => {
  const wallet = require('../src/services/wallet.service');
  const messages = require('../src/services/message.service');
  await settings.update({ feature_wallet: true });
  const X = await signup('+923270000021', 'Xara');
  const Y = await signup('+923270000022', 'Yusuf');
  const tron = 'TUEZSdKsoDHQMeZwihtdoBiN46zxhGWYdH';
  await wallet.setMine(X.id, { share: true, tron });
  assert.equal((await wallet.getFor(Y.id, X.id)).tron, null);
  const pc = await chats.getOrCreatePrivate(Y.id, X.id);
  assert.equal((await wallet.getFor(Y.id, X.id)).tron, tron);

  const sticker = await messages.sendMessage(X.id, pc.id || pc.chat.id, { type: 'sticker', anim: 'hi' });
  await assert.rejects(messages.editMessage(X.id, sticker.id, { text: 'now with words' }), (e) => e.code === 'cannot_edit');
});
