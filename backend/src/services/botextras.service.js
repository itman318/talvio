'use strict';

/**
 * Coins for bots:
 *  - gifts: a bot gives coins to people, paid by its owner, never more than the monthly budget the owner sets in
 *    the Bot Console (0 = off). Only to people who share a chat with the bot.
 *  - paid photos and videos: a verified bot that accepts coins sends a photo or video with a price. People see a
 *    blurred preview; paying unlocks it for them. The owner gets the price minus Hushavia's fee and the bot gets
 *    a paid_media_purchased event.
 *  - promotions: admin bots of a channel can list its promotions and hear when an admin promotes it.
 */
const db = require('../db');
const bus = require('../bus');
const v = require('../utils/validate');
const rateLimit = require('../utils/rateLimit');
const settings = require('./settings.service');
const coins = require('./coin.service');
const { badRequest, notFound, forbidden, conflict } = require('../utils/errors');

const MAX_GIFT = 10000;
const MAX_BUDGET = 1000000;
const MAX_PRICE = 10000;

const unix = (d) => Math.floor(new Date(d).getTime() / 1000);

// ------------------------------------------------------------------ gifts
async function monthSpent(botId, c = db) {
  const q = `SELECT coalesce(sum(amount), 0)::int AS n FROM bot_gifts WHERE bot_id = $1 AND created_at >= date_trunc('month', now())`;
  const r = c === db ? await db.one(q, [botId]) : (await c.query(q, [botId])).rows[0];
  return Number(r.n);
}

/** Console: the owner's monthly gift budget for a bot. */
async function setBudget(ownerId, botIdRaw, body = {}) {
  const amount = Number(body.coins);
  if (!Number.isInteger(amount) || amount < 0 || amount > MAX_BUDGET) throw badRequest('invalid_input', `Use 0 to ${MAX_BUDGET.toLocaleString('en-US')} coins`);
  const r = await db.one('UPDATE bots SET gift_budget_month = $3 WHERE user_id = $2 AND owner_id = $1 RETURNING user_id', [ownerId, v.id(botIdRaw, 'bot_id'), amount]);
  if (!r) throw notFound('bot_not_found', 'Bot not found');
  return gifts(r.user_id, amount);
}

async function gifts(botId, budget) {
  const spent = await monthSpent(botId);
  return { budget, spent, left: Math.max(0, budget - spent) };
}

/** The bot gives coins to someone (the owner pays). */
async function sendGift(bot, p = {}) {
  await settings.requireFeature('feature_coins', 'Coins');
  const toId = v.id(p.user_id, 'user_id');
  const amount = Number(p.amount);
  if (!Number.isInteger(amount) || amount < 1 || amount > MAX_GIFT) throw badRequest('invalid_amount', `Give 1 to ${MAX_GIFT.toLocaleString('en-US')} coins`);
  const note = v.str(p.note, { field: 'note', max: 120 }) || null;
  const ownerId = Number(bot.owner_id);
  if (toId === ownerId || toId === Number(bot.user_id)) throw badRequest('invalid_input', 'The bot can’t give coins to its owner or itself');
  const to = await db.one(
    `SELECT u.id, u.first_name FROM users u WHERE u.id = $1 AND u.status = 'active' AND NOT u.is_bot AND EXISTS (
       SELECT 1 FROM chat_members a JOIN chat_members b ON b.chat_id = a.chat_id WHERE a.user_id = $1 AND b.user_id = $2)`,
    [toId, bot.user_id],
  );
  if (!to) throw notFound('user_not_found', 'This person has no chat with the bot');
  const people = require('./user.service'); // eslint-disable-line global-require
  if (await people.isBlockedEither(ownerId, toId) || await people.isBlockedEither(bot.user_id, toId)) throw forbidden('blocked', 'This person can’t get coins from the bot');
  rateLimit.enforce(`botgift:${bot.user_id}`, 30, 60 * 1000, 'Too many gifts. Try again shortly');
  const label = `Gift from @${bot.username}`;
  const r = await db.tx(async (c) => {
    // one gift at a time per bot, so two at once can't both fit in what's left of the budget
    const b = (await c.query(`SELECT gift_budget_month FROM bots WHERE user_id = $1 AND owner_id = $2 AND status = 'active' FOR UPDATE`, [bot.user_id, ownerId])).rows[0];
    if (!b) throw notFound('bot_not_found', 'Bot not found');
    const budget = Number(b.gift_budget_month) || 0;
    if (!budget) throw forbidden('gifts_off', 'The bot’s owner hasn’t set a gift budget in the Bot Console');
    const spent = await monthSpent(bot.user_id, c);
    if (spent + amount > budget) throw forbidden('budget_used', `This month’s gift budget has ${Math.max(0, budget - spent).toLocaleString('en-US')} coins left`);
    await c.query('SELECT id FROM users WHERE id IN ($1, $2) ORDER BY id FOR UPDATE', [ownerId, toId]);
    let owner;
    try {
      owner = await coins.change(c, ownerId, -amount, 'bot_gift', { peerId: toId, note: `@${bot.username} gift` });
    } catch (e) {
      if (e.code === 'not_enough_coins') throw forbidden('owner_balance', 'The bot’s owner doesn’t have enough coins');
      throw e;
    }
    const theirs = await coins.change(c, toId, amount, 'gift_received', { peerId: bot.user_id, note: note ? `${label}: ${note}` : label });
    const g = (await c.query('INSERT INTO bot_gifts (bot_id, owner_id, to_id, amount) VALUES ($1, $2, $3, $4) RETURNING id, created_at', [bot.user_id, ownerId, toId, amount])).rows[0];
    return { owner, theirs, g, left: budget - spent - amount };
  });
  coins.announce(ownerId, r.owner);
  coins.announce(toId, r.theirs);
  await require('./notice.service').notify(toId, 'payment', `@${bot.username} sent you ${amount.toLocaleString('en-US')} coins 🪙`, note || 'Open Coins to see your balance.', { from: Number(bot.user_id), amount }); // eslint-disable-line global-require
  return { gift_id: Number(r.g.id), user_id: toId, amount, date: unix(r.g.created_at), budget_left: r.left };
}

// ------------------------------------------------------------------ paid photos and videos
function price(raw) {
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 1 || n > MAX_PRICE) throw badRequest('invalid_price', `Set a price of 1 to ${MAX_PRICE.toLocaleString('en-US')} coins`);
  return n;
}

/**
 * A photo or video behind a price. `file` is an upload; or p.file_id names a photo or video this bot sent before.
 * Returns the message as bots see it.
 */
async function sendPaid(bot, p = {}, file = null, { botChat, toBotMessage, parseReplyMarkup }) {
  if (!bot.is_verified || !bot.accept_coins) throw forbidden('payments_off', 'Enable payments on a verified bot first');
  const amount = price(p.price);
  const payload = p.payload === undefined || p.payload === null ? null : v.str(String(p.payload), { field: 'payload', max: 128 }) || null;
  const chat = await botChat(bot, p.chat_id);
  const media = require('./media.service'); // eslint-disable-line global-require
  let m;
  if (file) {
    const kind = String(file.mimetype || '').startsWith('video/') ? 'video' : 'image';
    m = await media.registerUpload(bot.user_id, file, { kind });
  } else {
    const id = v.id(p.file_id, 'file_id');
    m = await db.one(`SELECT * FROM media WHERE id = $1 AND uploader_id = $2 AND kind IN ('image', 'video') AND NOT verification_proof`, [id, bot.user_id]);
    if (!m) throw badRequest('file_not_found', 'Send a photo or video this bot uploaded');
  }
  if (!['image', 'video'].includes(m.kind)) throw badRequest('invalid_media', 'Paid posts can be a photo or a video');
  const body = { type: m.kind, text: p.caption || '', media_id: m.id };
  if (p.reply_to_message_id) body.reply_to_id = p.reply_to_message_id;
  if (p.message_thread_id) body.topic_id = p.message_thread_id;
  if (p.disable_notification === true || p.disable_notification === 'true') body.silent = true;
  const sent = await require('./message.service').sendMessage(bot.user_id, chat.id, body, { // eslint-disable-line global-require
    meta: { paid: { price: amount, ...(payload ? { payload } : {}) } },
    replyMarkup: parseReplyMarkup(p.reply_markup, bot.username),
  });
  return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [sent.id]), chat);
}

/** Someone pays to see a paid photo or video. */
async function unlock(userId, messageIdRaw, body = {}) {
  await settings.requireFeature('feature_coins', 'Coins');
  const id = v.id(messageIdRaw, 'message_id');
  const m = await db.one(`SELECT m.*, b.owner_id, b.accept_coins, u.username AS bot_username, u.is_verified
    FROM messages m JOIN bots b ON b.user_id = m.sender_id JOIN users u ON u.id = m.sender_id
    WHERE m.id = $1 AND m.deleted_at IS NULL AND m.meta->'paid' IS NOT NULL`, [id]);
  if (!m) throw notFound('message_not_found', 'Message not found');
  await require('./chat.service').requireMember(m.chat_id, userId); // eslint-disable-line global-require
  const cost = Number(m.meta.paid.price);
  if (Number(body.amount) !== cost || body.confirm !== true) throw badRequest('confirm', 'Confirm the exact price');
  if (!m.accept_coins || !m.is_verified) throw forbidden('payments_off', 'This bot isn’t taking payments right now');
  const ownerId = Number(m.owner_id);
  if (ownerId === userId) throw badRequest('invalid_input', 'This is your own bot');
  const people = require('./user.service'); // eslint-disable-line global-require
  if (await people.isBlockedEither(userId, ownerId)) throw forbidden('blocked', 'Payment unavailable');
  await require('./tags.service').assertNotBlocked(userId, 'send coins'); // eslint-disable-line global-require
  rateLimit.enforce(`coins:send:${userId}`, 30, 60 * 60 * 1000, 'Too many payments. Try again later.');
  const pct = Number((await settings.getAll()).bot_sales_fee_percent) || 0;
  const fee = Math.max(0, Math.min(cost - 1, Math.floor((cost * pct) / 100)));
  const note = `@${m.bot_username} paid post`;
  const r = await db.tx(async (c) => {
    await c.query('SELECT id FROM users WHERE id IN ($1, $2) ORDER BY id FOR UPDATE', [userId, ownerId]);
    const done = (await c.query('INSERT INTO paid_unlocks (message_id, user_id, amount, fee) VALUES ($1, $2, $3, $4) ON CONFLICT DO NOTHING RETURNING message_id', [id, userId, cost, fee])).rows[0];
    if (!done) return null; // already paid: just show it
    return {
      mine: await coins.change(c, userId, -cost, 'bot_paid', { peerId: m.sender_id, note }),
      theirs: await coins.change(c, ownerId, cost - fee, 'bot_income', { peerId: userId, note }),
    };
  });
  if (r) {
    coins.announce(userId, r.mine);
    coins.announce(ownerId, r.theirs);
    const u = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
    const bots = require('./bot.service'); // eslint-disable-line global-require
    await bots.enqueue(m.sender_id, { purchased_paid_media: { from: bots.botUser(u), paid_media_payload: m.meta.paid.payload || '', message_id: Number(id), chat_id: Number(m.chat_id), amount: cost } }).catch(() => {});
  }
  const service = require('./message.service'); // eslint-disable-line global-require
  const [message] = await service.serializeRows(userId, [await db.one('SELECT * FROM messages WHERE id = $1', [id])]);
  return { message, paid: !!r };
}

/** Bot: who paid for one of its paid posts. */
async function paidBuyers(bot, p = {}) {
  const id = v.id(p.message_id, 'message_id');
  const m = await db.one(`SELECT id FROM messages WHERE id = $1 AND sender_id = $2 AND meta->'paid' IS NOT NULL`, [id, bot.user_id]);
  if (!m) throw badRequest('message_not_found', 'paid post not found');
  const rows = await db.many(`SELECT pu.user_id, pu.amount, pu.created_at, u.username, u.first_name FROM paid_unlocks pu
    JOIN users u ON u.id = pu.user_id WHERE pu.message_id = $1 ORDER BY pu.created_at DESC LIMIT 200`, [id]);
  return rows.map((x) => ({ user: { id: Number(x.user_id), first_name: x.first_name, username: x.username || undefined, is_bot: false }, amount: x.amount, date: unix(x.created_at) }));
}

// ------------------------------------------------------------------ promotions (boosts)
function boostOut(r, users) {
  const u = r.user_id && users.get(Number(r.user_id));
  return {
    boost_id: String(r.id), add_date: unix(r.created_at), expiration_date: unix(r.ends_at), days: r.days, coins: r.coins,
    source: { source: 'promotion', ...(u ? { user: u } : {}) },
  };
}

async function boosts(bot, chat) {
  if (!['owner', 'admin'].includes(chat.my_role)) throw forbidden('not_admin', 'the bot must be an admin of the chat');
  const rows = await db.many('SELECT * FROM chat_boosts WHERE chat_id = $1 ORDER BY id DESC LIMIT 100', [chat.id]);
  const people = await db.many('SELECT * FROM users WHERE id = ANY($1::bigint[])', [rows.map((r) => r.user_id).filter(Boolean)]);
  const { botUser } = require('./bot.service'); // eslint-disable-line global-require
  const users = new Map(people.map((u) => [Number(u.id), botUser(u)]));
  const r = await db.one('SELECT promoted_until FROM chats WHERE id = $1', [chat.id]);
  return {
    promoted_until: r && r.promoted_until && new Date(r.promoted_until) > new Date() ? unix(r.promoted_until) : null,
    boosts: rows.map((x) => boostOut(x, users)),
  };
}

bus.on('chat:boosted', async ({ chatId, boostId }) => {
  try {
    const bots = require('./bot.service'); // eslint-disable-line global-require
    const ids = await bots.ownerBotsIn(chatId, true);
    if (!ids.length) return;
    const r = await db.one('SELECT * FROM chat_boosts WHERE id = $1', [boostId]);
    const chat = await db.one('SELECT id, type, title, username FROM chats WHERE id = $1', [chatId]);
    if (!r || !chat) return;
    const u = r.user_id ? await db.one('SELECT * FROM users WHERE id = $1', [r.user_id]) : null;
    const users = new Map(u ? [[Number(u.id), bots.botUser(u)]] : []);
    const c = { id: chat.id, type: chat.type, title: chat.title, ...(chat.username ? { username: chat.username } : {}) };
    for (const id of ids) await bots.enqueue(id, { chat_boost: { chat: c, boost: boostOut(r, users) } });
  } catch (e) {
    console.error('boost event', e.message);
  }
});

module.exports = { setBudget, gifts, sendGift, sendPaid, unlock, paidBuyers, boosts, price, MAX_GIFT };
