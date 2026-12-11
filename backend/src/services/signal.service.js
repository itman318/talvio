'use strict';

/**
 * Trade signal cards: Buy / Sell, symbol, entry, stop loss and up to 6 take profits. The poster (or a
 * channel / group admin) marks what happened — TP hit, SL hit, breakeven, closed, cancelled — and the
 * card updates for everyone. A chat's closed signals give its win rate.
 */
const db = require('../db');
const bus = require('../bus');
const v = require('../utils/validate');
const { badRequest, forbidden, notFound } = require('../utils/errors');

const chats = () => require('./chat.service'); // eslint-disable-line global-require
const messages = () => require('./message.service'); // eslint-disable-line global-require

const ACTIONS = ['tp', 'sl', 'be', 'close', 'cancel', 'reopen'];

function price(x, field, required = true) {
  return v.str(x === undefined || x === null ? '' : String(x), { field, min: required ? 1 : 0, max: 30, required });
}

/** Checks a new card and returns what is stored in meta.signal. */
function parse(raw) {
  const b = raw && typeof raw === 'object' ? raw : {};
  const symbol = v.str(String(b.symbol || ''), { field: 'symbol', min: 2, max: 20, required: true }).toUpperCase().replace(/\s+/g, '');
  if (!/^[A-Z0-9./_-]{2,20}$/.test(symbol)) throw badRequest('invalid_signal', 'Use a symbol like XAUUSD or BTC/USDT');
  const side = v.oneOf(String(b.side || '').toLowerCase(), ['buy', 'sell'], 'side');
  const tps = (Array.isArray(b.tps) ? b.tps : []).map((t) => String(t === null || t === undefined ? '' : t).trim()).filter(Boolean);
  if (tps.length < 1 || tps.length > 6) throw badRequest('invalid_signal', 'Add 1 to 6 take profits');
  return {
    symbol,
    side,
    entry: price(b.entry, 'entry'),
    sl: price(b.sl, 'sl'),
    tps: tps.map((t, i) => ({ price: price(t, `tp${i + 1}`), hit: false })),
    status: 'open', // open | running (a TP hit) | closed
    result: null, // win | loss | be | cancelled (when closed)
    sl_hit: false,
    updated_at: null,
  };
}

/** One line for chat lists and notifications. */
function previewText(meta) {
  const s = meta && meta.signal;
  if (!s) return '📈 Trade signal';
  return `${s.side === 'sell' ? '🔴' : '🟢'} ${String(s.side).toUpperCase()} ${s.symbol}`;
}

const LABEL = { win: 'closed in profit ✅', loss: 'stop loss hit ❌', be: 'closed at breakeven ➖', cancelled: 'cancelled' };

/** Marks what happened to a signal; may also post a short reply so followers get a notification. */
async function update(userId, messageIdRaw, body = {}) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m || m.type !== 'signal' || !m.meta || !m.meta.signal) throw notFound('message_not_found', 'Signal not found');
  const chat = await chats().requireMember(m.chat_id, userId);
  const admin = chat.type === 'channel' ? chats().hasRight(chat, 'post_messages') : chats().ADMIN_ROLES.includes(chat.my_role);
  if (Number(m.sender_id) !== Number(userId) && !admin) throw forbidden('no_right', 'Only the person who posted the signal or an admin can update it');
  const action = v.oneOf(String(body.action || ''), ACTIONS, 'action');
  const s = JSON.parse(JSON.stringify(m.meta.signal));
  if (action !== 'reopen' && s.status === 'closed') throw badRequest('signal_closed', 'This signal is already closed');
  let note;
  if (action === 'tp') {
    const i = Number(body.index);
    if (!Number.isInteger(i) || i < 0 || i >= s.tps.length) throw badRequest('invalid_input', 'Pick a take profit');
    for (let k = 0; k <= i; k++) s.tps[k].hit = true;
    const last = i === s.tps.length - 1;
    s.status = last ? 'closed' : 'running';
    s.result = last ? 'win' : null;
    note = `🎯 TP${i + 1} hit (${s.tps[i].price})${last ? ' — all targets reached ✅' : ''}`;
  } else if (action === 'sl') {
    s.sl_hit = true;
    s.status = 'closed';
    s.result = s.tps.some((t) => t.hit) ? 'win' : 'loss';
    note = s.result === 'win' ? `Stopped out after ${s.tps.filter((t) => t.hit).length} target(s) — closed in profit ✅` : `❌ Stop loss hit (${s.sl})`;
  } else if (action === 'reopen') {
    s.tps = s.tps.map((t) => ({ ...t, hit: false }));
    s.sl_hit = false;
    s.status = 'open';
    s.result = null;
  } else {
    s.status = 'closed';
    s.result = { be: 'be', close: 'win', cancel: 'cancelled' }[action];
    note = `Signal ${LABEL[s.result]}`;
  }
  s.updated_at = new Date().toISOString();
  const row = await db.one(`UPDATE messages SET meta = jsonb_set(meta, '{signal}', $2::jsonb) WHERE id = $1 RETURNING *`, [m.id, JSON.stringify(s)]);
  const [message] = await messages().serializeRows(0, [row]);
  bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chats().memberIds(m.chat_id) });
  if (body.announce === true && note) {
    await messages().sendMessage(userId, m.chat_id, { type: 'text', text: `${s.side.toUpperCase()} ${s.symbol}: ${note}`, reply_to_id: m.id }).catch(() => null);
  }
  return message;
}

/** A chat's signal record: how many won, lost, broke even; win rate over the closed ones. */
async function stats(userId, chatIdRaw) {
  const chat = await chats().requireMember(chatIdRaw, userId);
  const rows = await db.many(
    `SELECT meta->'signal'->>'status' AS status, meta->'signal'->>'result' AS result, count(*)::int AS n
       FROM messages WHERE chat_id = $1 AND type = 'signal' AND deleted_at IS NULL
      GROUP BY 1, 2`,
    [chat.id],
  );
  const out = { total: 0, open: 0, won: 0, lost: 0, breakeven: 0, cancelled: 0, win_rate: null, recent: [] };
  for (const r of rows) {
    out.total += r.n;
    if (r.status !== 'closed') out.open += r.n;
    else if (r.result === 'win') out.won += r.n;
    else if (r.result === 'loss') out.lost += r.n;
    else if (r.result === 'be') out.breakeven += r.n;
    else if (r.result === 'cancelled') out.cancelled += r.n;
  }
  if (out.won + out.lost > 0) out.win_rate = Math.round((out.won / (out.won + out.lost)) * 1000) / 10;
  const recent = await db.many(
    `SELECT id, meta->'signal'->>'result' AS result, meta->'signal'->>'symbol' AS symbol, meta->'signal'->>'side' AS side, created_at
       FROM messages WHERE chat_id = $1 AND type = 'signal' AND deleted_at IS NULL AND meta->'signal'->>'status' = 'closed'
      ORDER BY id DESC LIMIT 10`,
    [chat.id],
  );
  out.recent = recent.map((r) => ({ id: Number(r.id), result: r.result, symbol: r.symbol, side: r.side, at: r.created_at }));
  return out;
}

module.exports = { parse, previewText, update, stats };
