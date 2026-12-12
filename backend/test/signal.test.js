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

test('the card shows the entry low to high, the result in pips and R:R, and when it closed', async () => {
  // "3692-90" is how posters write 3692 down to 3690
  assert.deepEqual(signals.entryRange('3692-90'), { low: 3690, high: 3692, text: '3690 – 3692' });
  assert.deepEqual(signals.entryRange('1.0850-45'), { low: 1.0845, high: 1.085, text: '1.0845 – 1.0850' });
  assert.equal(signals.entryRange('2350').text, '2350');
  assert.equal(signals.entryRange('soon'), null);
  assert.equal(signals.pipSize('XAUUSD'), 0.1);
  assert.equal(signals.pipSize('EURUSD'), 0.0001);
  assert.equal(signals.pipSize('USDJPY'), 0.01);
  assert.equal(signals.pipSize('BTC/USDT'), null);

  const buy = { symbol: 'XAUUSD', side: 'buy', entry: '3692-90', sl: '3684', tps: ['3699', '3708', '3716'] };
  const m = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: buy });
  assert.equal(m.meta.signal.summary.entry_text, '3690 – 3692');
  assert.equal(m.meta.signal.summary.outcome, null); // nothing hit yet
  assert.equal(m.meta.signal.summary.closed_at, null);
  // the stored card stays as the poster wrote it
  const stored = await db.one('SELECT meta FROM messages WHERE id = $1', [m.id]);
  assert.equal(stored.meta.signal.entry, '3692-90');
  assert.equal(stored.meta.signal.summary, undefined);

  let u = await signals.update(A.id, m.id, { action: 'tp', index: 0 });
  assert.deepEqual(u.meta.signal.summary.outcome, { exit: 3699, final: false, pips: 80, rr: 1.14 }); // so far, from the middle 3691
  u = await signals.update(A.id, m.id, { action: 'tp', index: 2, announce: true });
  const sum = u.meta.signal.summary;
  assert.deepEqual(sum.outcome, { exit: 3716, final: true, pips: 250, rr: 3.57 });
  assert.ok(sum.closed_at && !Number.isNaN(Date.parse(sum.closed_at)));

  // the update under it is a styled reply: the app draws meta.signal_update, the text is the fallback
  const reply = await db.one(`SELECT * FROM messages WHERE reply_to_id = $1 ORDER BY id DESC LIMIT 1`, [m.id]);
  assert.equal(reply.text, 'BUY XAUUSD: 🎯 TP3 hit (3716) — all targets reached ✅ · +250 pips · R:R 1:3.6');
  assert.equal(reply.meta.signal_update.event, 'tp');
  assert.equal(reply.meta.signal_update.index, 2);
  assert.equal(reply.meta.signal_update.price, '3716');
  assert.equal(reply.meta.signal_update.hit, 3);
  assert.equal(reply.meta.signal_update.targets, 3);
  assert.equal(reply.meta.signal_update.outcome.pips, 250);
  assert.equal(Number(reply.meta.signal_update.message_id), Number(m.id));

  // reopening clears the close time
  u = await signals.update(A.id, m.id, { action: 'reopen' });
  assert.equal(u.meta.signal.summary.closed_at, null);
  assert.equal(u.meta.signal.summary.outcome, null);

  // a sell stopped out: a loss of one R, in pips
  const sell = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  u = await signals.update(A.id, sell.id, { action: 'sl', announce: true });
  assert.deepEqual(u.meta.signal.summary.outcome, { exit: 3760, final: true, pips: -90, rr: -1 });
  const lost = await db.one(`SELECT * FROM messages WHERE reply_to_id = $1`, [sell.id]);
  assert.equal(lost.text, 'SELL XAUUSD: ❌ Stop loss hit (3760) · −90 pips · −1R');
  assert.equal(lost.meta.signal_update.event, 'sl');

  // breakeven is zero; crypto counts points
  const btc = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: { symbol: 'BTC/USDT', side: 'buy', entry: '60000', sl: '59000', tps: ['61500'] } });
  u = await signals.update(A.id, btc.id, { action: 'tp', index: 0 });
  assert.deepEqual(u.meta.signal.summary.outcome, { exit: 61500, final: true, points: 1500, rr: 1.5 });
  const flat = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: buy });
  u = await signals.update(A.id, flat.id, { action: 'be' });
  assert.equal(u.meta.signal.summary.outcome.pips, 0);
  // these cards are cleaned up so the win-rate test below counts what it did before
  await db.query('UPDATE messages SET deleted_at = now() WHERE id = ANY($1::bigint[])', [[m.id, sell.id, btc.id, flat.id]]);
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

test('a forwarded signal can’t be marked and doesn’t count towards the win rate', async () => {
  const other = (await chats.createGroup(B.id, { title: 'Copy Room', member_ids: [A.id] })).chat;
  const m = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: card });
  const res = await messages.forwardMessages(B.id, { from_chat_id: group.id, message_ids: [m.id], to_chat_ids: [other.id] });
  const copy = await db.one(`SELECT id FROM messages WHERE chat_id = $1 AND type = 'signal' ORDER BY id DESC LIMIT 1`, [other.id]);
  assert.ok(copy, JSON.stringify(res));
  await rejects(signals.update(B.id, copy.id, { action: 'tp', index: 0 }), 'signal_forwarded');
  const s = await signals.stats(B.id, other.id);
  assert.equal(s.total, 0);
});


test('moving the stop loss and changing targets; a stop at entry closes as breakeven, above it as a win', async () => {
  const m = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: { symbol: 'XAUUSD', side: 'buy', entry: '3690-3692', sl: '3684', tps: ['3699', '3708', '3716'] } });
  await rejects(signals.update(B.id, m.id, { action: 'edit', sl: '3691' }), 'no_right');
  await rejects(signals.update(A.id, m.id, { action: 'edit' }), 'invalid_input');
  let u = await signals.update(A.id, m.id, { action: 'edit', sl: '3691', announce: true });
  assert.equal(u.meta.signal.sl, '3691');
  assert.equal(u.meta.signal.sl_original, '3684');
  const upd = await db.one(`SELECT text, meta FROM messages WHERE chat_id = $1 AND reply_to_id = $2 ORDER BY id DESC LIMIT 1`, [group.id, m.id]);
  assert.equal(upd.meta.signal_update.event, 'sl_moved');
  assert.equal(upd.meta.signal_update.from, '3684');
  assert.match(upd.text, /SL 3684 → 3691/);
  // targets: the ones not reached can change
  await signals.update(A.id, m.id, { action: 'tp', index: 0 });
  await rejects(signals.update(A.id, m.id, { action: 'edit', tps: [] }), 'invalid_signal');
  u = await signals.update(A.id, m.id, { action: 'edit', tps: ['1', '3712', '3725'] });
  assert.deepEqual(u.meta.signal.tps.map((t) => [t.price, t.hit]), [['3699', true], ['3712', false], ['3725', false]]);
  // stopped at entry after TP1: still a win (a target was hit); R:R still against the first stop
  u = await signals.update(A.id, m.id, { action: 'sl' });
  assert.equal(u.meta.signal.result, 'win');
  // no target hit, stop moved exactly to the middle of the entry: breakeven
  const be = await messages.sendMessage(A.id, group.id, { type: 'signal', signal: { symbol: 'XAUUSD', side: 'sell', entry: '3750', sl: '3760', tps: ['3740'] } });
  await signals.update(A.id, be.id, { action: 'edit', sl: '3750' });
  u = await signals.update(A.id, be.id, { action: 'sl' });
  assert.equal(u.meta.signal.result, 'be');
});
