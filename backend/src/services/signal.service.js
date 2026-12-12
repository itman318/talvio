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

const ACTIONS = ['tp', 'sl', 'be', 'close', 'cancel', 'reopen', 'edit'];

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

// ------------------------------------------------------------------ numbers shown on the card
/** "3,692.5" → 3692.5; "1,0850" → 1.085; anything else → null. */
function num(raw) {
  let t = String(raw === null || raw === undefined ? '' : raw).trim().replace(/\s+/g, '');
  if (!t) return null;
  t = t.replace(/,(?=\d{3}(?:\D|$))/g, '').replace(/,/g, '.');
  if (!/^\d+(?:\.\d+)?$/.test(t)) return null;
  const n = Number(t);
  return Number.isFinite(n) ? n : null;
}

/**
 * The entry as a range, low to high. Posters write "3692-90" meaning 3692 down to 3690: a short
 * second number replaces the last digits of the first. Returns { low, high, text } or null.
 */
function entryRange(raw) {
  const t = String(raw === null || raw === undefined ? '' : raw).trim();
  const one = num(t);
  if (one !== null) return { low: one, high: one, text: fmt(one, t) };
  const m = t.match(/^([\d.,]+)\s*(?:-|–|—|~|\/|to)\s*([\d.,]+)$/i);
  if (!m) return null;
  let [, a, b] = m;
  // shorthand: "3692-90" → 3690, "1.0850-45" → 1.0845 (only when the digits it replaces have no point)
  if (b.length < a.length && !b.includes('.') && !b.includes(',') && !a.slice(a.length - b.length).match(/[.,]/)) {
    b = a.slice(0, a.length - b.length) + b;
  }
  const x = num(a);
  const y = num(b);
  if (x === null || y === null) return null;
  const [low, high] = x <= y ? [x, y] : [y, x];
  const [lowRaw, highRaw] = x <= y ? [a, b] : [b, a];
  return { low, high, text: low === high ? fmt(low, lowRaw) : `${fmt(low, lowRaw)} – ${fmt(high, highRaw)}` };
}

/** Writes a number with as many decimals as the poster used. */
function fmt(n, like) {
  const d = String(like || '').replace(/,(?=\d{3}(?:\D|$))/g, '').replace(/,/g, '.').split('.')[1];
  return n.toFixed(d ? Math.min(d.length, 8) : 0);
}

const FX = ['USD', 'EUR', 'GBP', 'JPY', 'AUD', 'NZD', 'CAD', 'CHF', 'SGD', 'HKD', 'NOK', 'SEK', 'DKK', 'ZAR', 'MXN', 'TRY', 'PLN', 'CNH', 'HUF', 'CZK'];

/** One pip for the symbol, or null when the market counts in points (indices, crypto, stocks). */
function pipSize(symbol) {
  const s = String(symbol || '').toUpperCase().replace(/[^A-Z]/g, '');
  if (s.startsWith('XAU') || s === 'GOLD') return 0.1; // gold: $0.10 a pip, as most signal channels count it
  if (s.startsWith('XAG') || s === 'SILVER') return 0.01;
  if (s.length === 6 && FX.includes(s.slice(0, 3)) && FX.includes(s.slice(3))) return s.endsWith('JPY') ? 0.01 : 0.0001;
  return null;
}

const round1 = (x) => Math.round(x * 10) / 10;

/**
 * What the card shows on top of what was posted: the entry low to high, and the result once a target,
 * the stop loss or breakeven settled it. Moves are measured from the middle of the entry.
 *   { entry_text, entry_low, entry_high, closed_at, outcome: { exit, pips | points, rr, final } | null }
 */
function summary(s) {
  if (!s || typeof s !== 'object') return null;
  const range = entryRange(s.entry);
  const out = {
    entry_text: range ? range.text : String(s.entry || ''),
    entry_low: range ? range.low : null,
    entry_high: range ? range.high : null,
    closed_at: s.status === 'closed' ? s.closed_at || s.updated_at || null : null,
    outcome: null,
  };
  const sl = num(s.sl);
  const tps = Array.isArray(s.tps) ? s.tps : [];
  let lastHit = -1;
  tps.forEach((t, i) => { if (t && t.hit) lastHit = i; });
  if (!range) return out;
  const mid = (range.low + range.high) / 2;
  let exit = null;
  if (s.status === 'closed' && s.result === 'be') exit = mid;
  else if (s.status === 'closed' && s.result === 'loss') exit = sl;
  else if (lastHit >= 0 && s.result !== 'cancelled') exit = num(tps[lastHit].price);
  if (exit === null) return out;
  const dir = s.side === 'sell' ? -1 : 1;
  const move = (exit - mid) * dir;
  const pip = pipSize(s.symbol);
  // R:R against the stop loss as first posted (moving it to entry later doesn't make the risk zero)
  const firstSl = s.sl_original !== undefined && s.sl_original !== null ? num(s.sl_original) : sl;
  const risk = firstSl === null ? 0 : Math.abs(mid - firstSl);
  out.outcome = {
    exit,
    final: s.status === 'closed',
    ...(pip ? { pips: round1(move / pip) } : { points: Number(move.toFixed(8)) }),
    rr: risk > 0 ? Math.round((move / risk) * 100) / 100 : null,
  };
  return out;
}

/** The stored card plus its summary, as apps receive it. */
function decorate(meta) {
  if (!meta || !meta.signal || typeof meta.signal !== 'object') return meta;
  return { ...meta, signal: { ...meta.signal, summary: summary(meta.signal) } };
}

/** "+250 pips · 1:2.9" for update lines. */
function resultLine(sum) {
  const o = sum && sum.outcome;
  if (!o) return '';
  const sign = (x) => (x > 0 ? '+' : x < 0 ? '−' : '');
  const amount = o.pips !== undefined ? `${sign(o.pips)}${Math.abs(o.pips)} pips` : `${sign(o.points)}${Math.abs(o.points)} points`;
  const rr = o.rr === null ? '' : o.rr > 0 ? ` · R:R 1:${round1(o.rr)}` : o.rr < 0 ? ` · −${round1(Math.abs(o.rr))}R` : '';
  return amount + rr;
}

const LABEL = { win: 'closed in profit ✅', loss: 'stop loss hit ❌', be: 'closed at breakeven ➖', cancelled: 'cancelled' };

/** Marks what happened to a signal; may also post a short reply so followers get a notification. */
async function update(userId, messageIdRaw, body = {}) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m || m.type !== 'signal' || !m.meta || !m.meta.signal) throw notFound('message_not_found', 'Signal not found');
  const chat = await chats().requireMember(m.chat_id, userId);
  const admin = chat.type === 'channel' ? chats().hasRight(chat, 'post_messages') : chats().ADMIN_ROLES.includes(chat.my_role);
  if (Number(m.sender_id) !== Number(userId) && !admin) throw forbidden('no_right', 'Only the person who posted the signal or an admin can update it');
  // a forwarded copy shows the original's result as it was; it is not this chat's signal to mark
  if (m.forwarded_from_user_id || m.forwarded_from_name) throw badRequest('signal_forwarded', 'This is a forwarded signal — it can only be updated where it was posted');
  const action = v.oneOf(String(body.action || ''), ACTIONS, 'action');
  const s = JSON.parse(JSON.stringify(m.meta.signal));
  if (action !== 'reopen' && s.status === 'closed') throw badRequest('signal_closed', 'This signal is already closed');
  let note;
  let event = action;
  let prevSl = null;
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
    // a stop moved to entry or into profit doesn't make a loss
    const range = entryRange(s.entry);
    const slN = num(s.sl);
    const locked = range && slN !== null ? (slN - (range.low + range.high) / 2) * (s.side === 'sell' ? -1 : 1) : null;
    if (s.tps.some((t) => t.hit) || (locked !== null && locked > 0)) s.result = 'win';
    else if (locked === 0) s.result = 'be';
    else s.result = 'loss';
    if (s.result === 'win') event = 'sl_after_tp';
    if (s.result === 'be') event = 'be';
    note = s.result === 'win'
      ? `Stopped out — closed in profit ✅`
      : s.result === 'be' ? 'Stopped at entry — breakeven ➖' : `❌ Stop loss hit (${s.sl})`;
  } else if (action === 'edit') {
    // move the stop loss (to entry, into profit…) or change targets not reached yet
    const changes = [];
    prevSl = s.sl;
    if (body.sl !== undefined && body.sl !== null && String(body.sl).trim() !== '') {
      const next = price(body.sl, 'sl');
      if (next !== s.sl) {
        if (s.sl_original === undefined || s.sl_original === null) s.sl_original = s.sl;
        changes.push(`SL ${s.sl} → ${next}`);
        s.sl = next;
      }
    }
    if (Array.isArray(body.tps)) {
      const list = body.tps.map((t) => String(t === null || t === undefined ? '' : t).trim()).filter(Boolean);
      const hitCount = s.tps.filter((t) => t.hit).length;
      if (list.length < Math.max(1, hitCount) || list.length > 6) throw badRequest('invalid_signal', 'Keep 1 to 6 take profits, including the ones already hit');
      const next = list.map((p, i) => (i < hitCount ? s.tps[i] : { price: price(p, `tp${i + 1}`), hit: false }));
      const before = s.tps.map((t) => t.price).join(',');
      if (next.map((t) => t.price).join(',') !== before) {
        changes.push(`Targets ${next.map((t) => t.price).join(' / ')}`);
        s.tps = next;
      }
    }
    if (!changes.length) throw badRequest('invalid_input', 'Nothing changed');
    event = changes.length === 1 && changes[0].startsWith('SL') ? 'sl_moved' : 'edited';
    note = `✏️ ${changes.join(' · ')}`;
  } else if (action === 'reopen') {
    s.tps = s.tps.map((t) => ({ ...t, hit: false }));
    s.sl_hit = false;
    s.status = 'open';
    s.result = null;
    s.closed_at = null;
  } else {
    s.status = 'closed';
    s.result = { be: 'be', close: 'win', cancel: 'cancelled' }[action];
    note = `Signal ${LABEL[s.result]}`;
  }
  s.updated_at = new Date().toISOString();
  if (s.status === 'closed' && !s.closed_at) s.closed_at = s.updated_at;
  // only if nobody changed it since we read it (two quick taps, or two admins at once)
  const row = await db.one(
    `UPDATE messages SET meta = jsonb_set(meta, '{signal}', $2::jsonb)
      WHERE id = $1 AND deleted_at IS NULL AND (meta->'signal'->>'updated_at') IS NOT DISTINCT FROM $3 RETURNING *`,
    [m.id, JSON.stringify(s), m.meta.signal.updated_at || null],
  );
  if (!row) throw badRequest('signal_changed', 'This signal was just updated — have a look and try again');
  const [message] = await messages().serializeRows(0, [row]);
  bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chats().memberIds(m.chat_id) });
  if (body.announce === true && note) {
    // a styled update in the app (meta.signal_update); the text is what notifications and older apps show
    const sum = summary(s);
    const result = action === 'edit' ? '' : resultLine(sum);
    const idx = action === 'tp' ? Number(body.index) : null;
    const signalUpdate = {
      message_id: Number(m.id),
      side: s.side,
      symbol: s.symbol,
      event, // tp | sl | sl_after_tp | be | close | cancel | sl_moved | edited
      index: idx,
      price: action === 'tp' ? s.tps[idx].price : action === 'sl' || action === 'edit' ? s.sl : null,
      from: action === 'edit' ? prevSl : undefined,
      tps: action === 'edit' ? s.tps.map((t) => t.price) : undefined,
      targets: s.tps.length,
      hit: s.tps.filter((t) => t.hit).length,
      status: s.status,
      result: s.result,
      outcome: action === 'edit' ? null : sum && sum.outcome,
    };
    await messages().sendMessage(userId, m.chat_id,
      { type: 'text', text: `${s.side.toUpperCase()} ${s.symbol}: ${note}${result ? ` · ${result}` : ''}`, reply_to_id: m.id },
      { meta: { signal_update: signalUpdate } }).catch(() => null);
  }
  return message;
}

/** A chat's signal record: how many won, lost, broke even; win rate over the closed ones. */
async function stats(userId, chatIdRaw) {
  const chat = await chats().requireMember(chatIdRaw, userId);
  const rows = await db.many(
    `SELECT meta->'signal'->>'status' AS status, meta->'signal'->>'result' AS result, count(*)::int AS n
       FROM messages WHERE chat_id = $1 AND type = 'signal' AND deleted_at IS NULL
        AND forwarded_from_user_id IS NULL AND forwarded_from_name IS NULL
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
        AND forwarded_from_user_id IS NULL AND forwarded_from_name IS NULL
      ORDER BY id DESC LIMIT 10`,
    [chat.id],
  );
  out.recent = recent.map((r) => ({ id: Number(r.id), result: r.result, symbol: r.symbol, side: r.side, at: r.created_at }));
  return out;
}

module.exports = { parse, previewText, update, stats, summary, decorate, entryRange, pipSize };
