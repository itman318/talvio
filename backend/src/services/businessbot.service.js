'use strict';

/**
 * Business bots (Hushavia Plus): a person connects a bot to their own account. The bot then gets the
 * messages of their private chats and, if allowed, answers as them, like a shop assistant.
 *
 *  - one bot per person; they choose which chats (all, contacts, people not in contacts, or only chats that
 *    start after connecting), whether it may reply, and whether it may post stories for them
 *  - any chat can be paused (the person takes over); a paused chat isn't sent to the bot either
 *  - the bot may reply only within 24 hours of the other person's last message, only text, and never
 *    in chats with bots; every reply is marked "via @bot" for the owner
 *  - the bot gets business_connection events when it is connected, changed or disconnected
 */
const crypto = require('crypto');
const db = require('../db');
const bus = require('../bus');
const v = require('../utils/validate');
const { badRequest, notFound, forbidden } = require('../utils/errors');

const CHATS = ['all', 'contacts', 'non_contacts', 'new'];
const REPLY_WINDOW_HOURS = 24;

async function requirePlus(userId) {
  const ok = await require('./payment.service').isPremium(userId); // eslint-disable-line global-require
  if (!ok) throw forbidden('premium_required', 'Business bots come with Hushavia Plus');
}

function out(r, bot) {
  if (!r) return null;
  return {
    bot: bot ? { id: Number(bot.id), username: bot.username, name: bot.first_name } : { id: Number(r.bot_id) },
    can_reply: r.can_reply, can_post_stories: r.can_post_stories, chats: r.chats,
    paused_chats: (r.paused_chats || []).map(Number), connected_at: r.created_at,
  };
}

/** The person's business bot, or null. */
async function get(userId) {
  const r = await db.one('SELECT * FROM business_bots WHERE owner_id = $1', [userId]);
  if (!r) return null;
  return out(r, await db.one('SELECT id, username, first_name FROM users WHERE id = $1', [r.bot_id]));
}

/** What a bot hears about its connection (Classic shape; native translates it). */
async function connectionEvent(r, enabled) {
  const owner = await db.one('SELECT id, first_name, last_name, username FROM users WHERE id = $1', [r.owner_id]);
  const chat = await db.one(
    `SELECT c.id FROM chats c JOIN chat_members a ON a.chat_id = c.id AND a.user_id = $1 JOIN chat_members b ON b.chat_id = c.id AND b.user_id = $2
     WHERE c.type = 'private' LIMIT 1`, [r.owner_id, r.bot_id],
  );
  return {
    business_connection: {
      id: r.connection_id,
      user: { id: Number(owner.id), is_bot: false, first_name: owner.first_name, last_name: owner.last_name || undefined, username: owner.username || undefined },
      user_chat_id: chat ? Number(chat.id) : Number(owner.id),
      date: Math.floor(new Date(r.created_at).getTime() / 1000),
      can_reply: r.can_reply, can_post_stories: r.can_post_stories, is_enabled: enabled,
      rights: { can_reply: r.can_reply, can_manage_stories: r.can_post_stories },
    },
  };
}

async function tell(r, enabled) {
  const bots = require('./bot.service'); // eslint-disable-line global-require
  await bots.enqueue(Number(r.bot_id), await connectionEvent(r, enabled)).catch(() => {});
}

/** Connects (or changes) the person's business bot. body: {username, can_reply, can_post_stories, chats} */
async function connect(userId, body = {}) {
  await requirePlus(userId);
  const name = String(body.username || '').trim().replace(/^@/, '').toLowerCase();
  if (!name) throw badRequest('invalid_input', 'username: the bot’s username');
  const bot = await db.one(
    `SELECT u.id, u.username, u.first_name FROM users u JOIN bots b ON b.user_id = u.id
     WHERE lower(u.username) = $1 AND u.is_bot AND u.status = 'active' AND b.status = 'active'`, [name],
  );
  if (!bot) throw notFound('bot_not_found', 'No active bot with this username');
  if (require('./sysbots.service').which(Number(bot.id))) throw badRequest('invalid_input', 'Hushavia’s own bots can’t be connected'); // eslint-disable-line global-require
  const chats = v.oneOf(body.chats || 'all', CHATS, 'chats');
  const canReply = body.can_reply === undefined ? true : v.bool(body.can_reply, 'can_reply');
  const canStories = body.can_post_stories === undefined ? false : v.bool(body.can_post_stories, 'can_post_stories');
  const before = await db.one('SELECT * FROM business_bots WHERE owner_id = $1', [userId]);
  const same = before && Number(before.bot_id) === Number(bot.id);
  const r = await db.one(
    `INSERT INTO business_bots (owner_id, bot_id, connection_id, can_reply, can_post_stories, chats)
     VALUES ($1, $2, $3, $4, $5, $6)
     ON CONFLICT (owner_id) DO UPDATE SET bot_id = EXCLUDED.bot_id, can_reply = EXCLUDED.can_reply,
       can_post_stories = EXCLUDED.can_post_stories, chats = EXCLUDED.chats,
       connection_id = CASE WHEN business_bots.bot_id = EXCLUDED.bot_id THEN business_bots.connection_id ELSE EXCLUDED.connection_id END,
       paused_chats = CASE WHEN business_bots.bot_id = EXCLUDED.bot_id THEN business_bots.paused_chats ELSE '{}' END,
       created_at = CASE WHEN business_bots.bot_id = EXCLUDED.bot_id THEN business_bots.created_at ELSE now() END
     RETURNING *`,
    [userId, bot.id, crypto.randomBytes(12).toString('base64url'), canReply, canStories, chats],
  );
  if (before && !same) await tell(before, false); // the old bot is told it was disconnected
  await tell(r, true);
  return out(r, bot);
}

async function disconnect(userId) {
  const r = await db.one('DELETE FROM business_bots WHERE owner_id = $1 RETURNING *', [userId]);
  if (r) await tell(r, false);
  return { ok: true };
}

async function ownPrivateChat(userId, chatIdRaw) {
  const chatId = v.id(chatIdRaw, 'chat_id');
  const c = await db.one(
    `SELECT c.id FROM chats c JOIN chat_members m ON m.chat_id = c.id AND m.user_id = $2 WHERE c.id = $1 AND c.type = 'private'`, [chatId, userId],
  );
  if (!c) throw notFound('chat_not_found', 'Private chat not found');
  return chatId;
}

/** The person takes over a chat (pause) or gives it back to the bot (resume). */
async function setPaused(userId, chatIdRaw, paused) {
  const chatId = await ownPrivateChat(userId, chatIdRaw);
  const r = await db.one(
    `UPDATE business_bots SET paused_chats = CASE WHEN $3 THEN array(SELECT DISTINCT unnest(paused_chats || ARRAY[$2::bigint]))
       ELSE array_remove(paused_chats, $2::bigint) END WHERE owner_id = $1 RETURNING *`, [userId, chatId, !!paused],
  );
  if (!r) throw notFound('no_business_bot', 'No business bot is connected');
  return { paused: !!paused };
}

/** Does the bot handle this chat? For the chat screen's banner: {bot, paused} or {managed: false}. */
async function chatState(userId, chatIdRaw) {
  const chatId = await ownPrivateChat(userId, chatIdRaw);
  const r = await db.one('SELECT * FROM business_bots WHERE owner_id = $1', [userId]);
  if (!r) return { managed: false };
  const peer = await db.one(`SELECT u.id, u.is_bot FROM chat_members m JOIN users u ON u.id = m.user_id WHERE m.chat_id = $1 AND m.user_id <> $2`, [chatId, userId]);
  if (!peer || peer.is_bot || !(await chatFits(r, chatId, Number(peer.id)))) return { managed: false };
  const bot = await db.one('SELECT id, username, first_name FROM users WHERE id = $1', [r.bot_id]);
  return { managed: true, paused: (r.paused_chats || []).map(Number).includes(chatId), bot: { id: Number(bot.id), username: bot.username, name: bot.first_name }, can_reply: r.can_reply };
}

/** Whether a private chat with this peer is one the person chose for the bot. */
async function chatFits(r, chatId, peerId) {
  if (r.chats === 'all') return true;
  if (r.chats === 'new') {
    const c = await db.one('SELECT created_at FROM chats WHERE id = $1', [chatId]);
    return !!c && new Date(c.created_at) >= new Date(r.created_at);
  }
  const contact = !!(await db.one('SELECT 1 AS x FROM contacts WHERE owner_id = $1 AND contact_id = $2', [r.owner_id, peerId]));
  return r.chats === 'contacts' ? contact : !contact;
}

/** New messages in a connected person's private chats go to their bot. */
async function onNewMessage({ chatId, message, memberIds, senderId }) {
  // the bot's own replies (sent "via" it) and automatic greetings don't go back to it
  if (!message || !senderId || ['system', 'call'].includes(message.type) || message.via_bot || (message.meta && message.meta.auto)) return;
  if (!memberIds || memberIds.length !== 2) return;
  const conns = await db.many('SELECT * FROM business_bots WHERE owner_id = ANY($1::bigint[])', [memberIds]);
  if (!conns.length) return;
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [chatId]);
  if (!chat || chat.type !== 'private') return;
  const people = await db.many('SELECT id, is_bot FROM users WHERE id = ANY($1::bigint[])', [memberIds]);
  if (people.some((p) => p.is_bot)) return;
  const bots = require('./bot.service'); // eslint-disable-line global-require
  for (const r of conns) {
    const peerId = memberIds.map(Number).find((id) => id !== Number(r.owner_id));
    if ((r.paused_chats || []).map(Number).includes(Number(chatId))) continue;
    if (!(await require('./payment.service').isPremium(Number(r.owner_id)))) continue; // eslint-disable-line global-require
    if (!(await chatFits(r, Number(chatId), peerId))) continue;
    const row = await db.one('SELECT * FROM messages WHERE id = $1', [message.id]);
    if (!row) return;
    const m = await bots.toBotMessage(row, chat);
    m.chat = { ...m.chat, business_owner: Number(r.owner_id) };
    await bots.enqueue(Number(r.bot_id), { business_message: { ...m, business_connection_id: r.connection_id } });
  }
}

/**
 * For a bot answering as the person: checks the connection and the chat, and returns {ownerId, chatId}.
 * Only text replies, only when allowed, only within 24 hours of the other person's last message.
 */
async function replyTarget(botId, connectionId, chatIdRaw) {
  const r = await db.one('SELECT * FROM business_bots WHERE connection_id = $1 AND bot_id = $2', [String(connectionId || ''), botId]);
  if (!r) throw badRequest('business_connection_invalid', 'This business connection doesn’t exist or was removed');
  if (!r.can_reply) throw forbidden('business_reply_off', 'The person didn’t allow this bot to reply');
  if (!(await require('./payment.service').isPremium(Number(r.owner_id)))) throw forbidden('business_inactive', 'The person’s Hushavia Plus has ended'); // eslint-disable-line global-require
  // chat_id: the private chat, or the other person's user id (as Classic bots give it)
  const id = v.id(chatIdRaw, 'chat_id');
  let chat = await db.one(`SELECT c.id FROM chats c JOIN chat_members m ON m.chat_id = c.id AND m.user_id = $2 WHERE c.id = $1 AND c.type = 'private'`, [id, r.owner_id]);
  if (!chat) {
    chat = await db.one(
      `SELECT c.id FROM chats c JOIN chat_members a ON a.chat_id = c.id AND a.user_id = $1 JOIN chat_members b ON b.chat_id = c.id AND b.user_id = $2
       WHERE c.type = 'private' LIMIT 1`, [r.owner_id, id],
    );
  }
  if (!chat) throw notFound('chat_not_found', 'No private chat between the person and this user');
  const chatId = Number(chat.id);
  const peer = await db.one(`SELECT u.id, u.is_bot FROM chat_members m JOIN users u ON u.id = m.user_id WHERE m.chat_id = $1 AND m.user_id <> $2`, [chatId, r.owner_id]);
  if (!peer || peer.is_bot) throw forbidden('business_chat_closed', 'Business bots can’t answer chats with bots');
  if ((r.paused_chats || []).map(Number).includes(chatId)) throw forbidden('business_chat_paused', 'The person paused the bot in this chat');
  if (!(await chatFits(r, chatId, Number(peer.id)))) throw forbidden('business_chat_closed', 'This chat isn’t one the person gave to the bot');
  const recent = await db.one(
    `SELECT 1 AS x FROM messages WHERE chat_id = $1 AND sender_id = $2 AND deleted_at IS NULL AND created_at > now() - make_interval(hours => $3) LIMIT 1`,
    [chatId, peer.id, REPLY_WINDOW_HOURS],
  );
  if (!recent) throw forbidden('business_chat_closed', `Bots can answer only within ${REPLY_WINDOW_HOURS} hours of the other person’s last message`);
  return { ownerId: Number(r.owner_id), chatId };
}

/** For a bot posting a story for the person. */
async function storyOwner(botId, connectionId) {
  const r = await db.one('SELECT * FROM business_bots WHERE connection_id = $1 AND bot_id = $2', [String(connectionId || ''), botId]);
  if (!r) throw badRequest('business_connection_invalid', 'This business connection doesn’t exist or was removed');
  if (!r.can_post_stories) throw forbidden('business_stories_off', 'The person didn’t allow this bot to post stories');
  if (!(await require('./payment.service').isPremium(Number(r.owner_id)))) throw forbidden('business_inactive', 'The person’s Hushavia Plus has ended'); // eslint-disable-line global-require
  return Number(r.owner_id);
}

/** For getBusinessConnection / business.get. */
async function forBot(botId, connectionId) {
  const r = await db.one('SELECT * FROM business_bots WHERE connection_id = $1 AND bot_id = $2', [String(connectionId || ''), botId]);
  if (!r) throw badRequest('business_connection_invalid', 'This business connection doesn’t exist or was removed');
  return (await connectionEvent(r, true)).business_connection;
}

bus.on('message:new', (e) => {
  onNewMessage(e).catch((err) => console.error('business bot', err.message)); // eslint-disable-line no-console
});

module.exports = { get, connect, disconnect, setPaused, chatState, replyTarget, storyOwner, forBot, onNewMessage, CHATS };
