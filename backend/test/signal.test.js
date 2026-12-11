'use strict';

/**
 * Trade signal cards: posting, marking TP / SL, who may update, previews and the chat's win rate.
 * WARNING: the test database is wiped first.
 */
process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const db = require('../src/db');
const rateLimit = require('../src/utils/rateLimit');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const messages = require('../src/services/message.service');
const signals = require('../src/services/signal.service');
const settings = require('../src/services/settings.service');

let n = 0;
async function signup(phone, firstName) {
  const addr = `10.41.0.${(n += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  return { id: s.user.id };
}

async function rejects(p, code) {
  await assert.rejects(p, (e) => {
    assert.equal(e.code, code);
    return true;
  });
}

let A, B, group;
const card = { symbol: 'xauusd', side: 'sell', entry: '3750-52', sl: '3760', tps: ['3744', '3730', '3720'] };

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  A = await signup('+923331110001', 'Ayaan');
  B = await signup('+923331110002', 'Bilal');
  group = (await chats.createGroup(A.id, { title: 'Gold Room', member_ids: [B.id] })).chat;
});
test.beforeEach(() => rateLimit.reset());
test.after(async () => {
  await db.close();
});

test('a signal card is checked and stored; the note rides along as text', async () => {
  const m = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card, text: 'Wait for the **H1** close' });
  assert.equal(m.type, 'signal');
  assert.equal(m.meta.signal.symbol, 'XAUUSD');
  assert.equal(m.meta.signal.side, 'sell');
  assert.deepEqual(m.meta.signal.tps.map((t) => t.price), ['3744', '3730', '3720']);
  assert.equal(m.meta.signal.status, 'open');
  assert.equal(m.text, 'Wait for the **H1** close');
  assert.equal(signals.previewText(m.meta), '🔴 SELL XAUUSD');
  await rejects(messages.sendMessage(A.id, group.id, { type: 'signal', signal: { ...card, tps: [] } }), 'invalid_signal');
  await rejects(messages.sendMessage(A.id, group.id, { type: 'signal', signal: { ...card, symbol: 'gold now!' } }), 'invalid_signal');
  await rejects(messages.sendMessage(A.id, group.id, { type: 'signal', signal: { ...card, sl: '' } }), 'invalid_input');
  await rejects(messages.sendMessage(A.id, group.id, { type: 'signal', signal: { ...card, side: 'hold' } }), 'invalid_input');
});

test('TP hits mark every target up to it; the last one closes it as a win; members can’t update', async () => {
  const m = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  await rejects(signals.update(B.id, m.id, { action: 'tp', index: 0 }), 'no_right');
  let u = await signals.update(A.id, m.id, { action: 'tp', index: 1, announce: true });
  assert.deepEqual(u.meta.signal.tps.map((t) => t.hit), [true, true, false]);
  assert.equal(u.meta.signal.status, 'running');
  // the announcement is a reply to the card
  const reply = await db.one(`SELECT * FROM messages WHERE chat_id = $1 AND reply_to_id = $2`, [group.id, m.id]);
  assert.match(reply.text, /SELL XAUUSD: 🎯 TP2 hit \(3730\)/);
  // the reply quotes the card as "🔴 SELL XAUUSD", not as an empty message
  const [shown] = await messages.serializeRows(B.id, [reply]);
  assert.equal(shown.reply_to.text, '🔴 SELL XAUUSD');
  // stopped out after two targets: still a win
  u = await signals.update(A.id, m.id, { action: 'sl' });
  assert.equal(u.meta.signal.status, 'closed');
  assert.equal(u.meta.signal.result, 'win');
  await rejects(signals.update(A.id, m.id, { action: 'tp', index: 2 }), 'signal_closed');
  u = await signals.update(A.id, m.id, { action: 'reopen' });
  assert.equal(u.meta.signal.status, 'open');
  assert.deepEqual(u.meta.signal.tps.map((t) => t.hit), [false, false, false]);
  u = await signals.update(A.id, m.id, { action: 'tp', index: 2 });
  assert.equal(u.meta.signal.result, 'win');
  await rejects(signals.update(A.id, m.id, { action: 'tp', index: 0 }), 'signal_closed');
});

test('win rate counts wins against losses; breakeven and cancelled stay apart', async () => {
  const loss = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  await signals.update(A.id, loss.id, { action: 'sl' });
  const be = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  await signals.update(A.id, be.id, { action: 'be' });
  const cancel = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  await signals.update(A.id, cancel.id, { action: 'cancel' });
  const s = await signals.stats(B.id, group.id);
  // from the tests above: one open card, one win (TP3); here: one loss, one breakeven, one cancelled
  assert.equal(s.total, 5);
  assert.equal(s.open, 1);
  assert.equal(s.won, 1);
  assert.equal(s.lost, 1);
  assert.equal(s.breakeven, 1);
  assert.equal(s.cancelled, 1);
  assert.equal(s.win_rate, 50);
  assert.equal(s.recent[0].result, 'cancelled');
});

test('clearing a channel for everyone deletes its posts (new subscribers don’t see them); for me only hides them for me', async () => {
  const ch = await chats.createChannel(A.id, { title: 'Gold Signals' });
  const id = (ch.chat || ch).id;
  const p1 = await messages.sendMessage(A.id, id, { text: 'Welcome' });
  await messages.sendMessage(A.id, id, { text: 'Post two' });
  // for me only: the posts stay
  await chats.clearHistory(A.id, id);
  assert.equal((await db.one('SELECT deleted_at FROM messages WHERE id = $1', [p1.id])).deleted_at, null);
  // for everyone: deleted, but the "channel created" line stays
  await chats.clearHistory(A.id, id, { for_everyone: true });
  const left = await db.many('SELECT type, meta FROM messages WHERE chat_id = $1 AND deleted_at IS NULL', [id]);
  assert.deepEqual(left.map((m) => m.meta && m.meta.event), ['channel_created']);
});
