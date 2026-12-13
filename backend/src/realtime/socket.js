'use strict';

const { Server } = require('socket.io');
const { cut } = require('../utils/text');
const config = require('../config');
const letterAvatar = require('../utils/letterAvatar');
const db = require('../db');
const bus = require('../bus');
const presence = require('../services/presence');
const authService = require('../services/auth.service');
const chatService = require('../services/chat.service');
const messageService = require('../services/message.service');
const userService = require('../services/user.service');
const push = require('../services/push.service');
const callService = require('../services/call.service');
const secretService = require('../services/secret.service');
const rateLimit = require('../utils/rateLimit');
const { AppError } = require('../utils/errors');

/*
 Client → server events (all accept an optional ack callback → {ok, ...} | {ok:false, error, message}):
   message:send      { chat_id, type, text, media_id, reply_to_id, client_id }  → { ok, message }
   messages:list     { chat_id, limit?, before?, after? }  → { ok, messages, has_more }  (same as GET /chats/:id/messages)
   message:read      { chat_id, message_id }
   message:delivered { chat_id, message_id }
   typing            { chat_id }
   call:start        { user_id | chat_id, video }            → { ok, call, ice_servers }  (call.status 'busy' = line busy)
   call:accept       { call_id }                            → { ok, call, ice_servers }
   call:decline      { call_id }
   call:hangup       { call_id, reason?: 'hangup'|'failed' }
   call:signal       { call_id, kind: offer|answer|ice|media, sdp?, candidate?, muted?, video_off?, ice_restart? }
   secret:create     { user_id, public_key }                 → { ok, secret_chat }
   secret:accept     { secret_chat_id, public_key }          → { ok, secret_chat }
   secret:close      { secret_chat_id }                      (decline a request or close the chat)
   secret:send       { secret_chat_id, ciphertext, media_id?, ttl_sec, client_id } → { ok, message:{id, created_at} }
   secret:ack        { secret_chat_id, message_ids }         (stored on this device → server forgets the ciphertext)
   secret:read       { secret_chat_id, max_id }
   secret:typing     { secret_chat_id }
   secret:delete     { secret_chat_id, message_ids }         (delete for both)
   secret:notify     { secret_chat_id, kind: 'screenshot' }

 Server → client events:
   message:new       { chat_id, message }
   message:edited    { chat_id, message }
   message:deleted   { chat_id, message_ids }
   receipt:read      { chat_id, user_id, message_id }
   receipt:delivered { chat_id, user_id, message_id }
   chat:updated      { chat_id }     → refetch GET /api/chats/:id
   chat:removed      { chat_id }     → drop from list
   typing            { chat_id, user_id }
   presence          { user_id, online, last_seen }
   user:updated      { user_id }
   message:reactions { chat_id, message_id, reactions, user_id, emoji }
   message:poll      { chat_id, message_id, poll }        (counts only; keep your own my_votes)
   support:updated   { ticket_id }   → an admin replied to your support ticket
   session:revoked   { reason }      → log out locally
   call:incoming     { call }        → ring (all of the callee's devices)
   call:accepted     { call_id }     → caller: create the WebRTC offer · callee's other devices: stop ringing
   call:signal       { call_id, kind, sdp?, candidate?, muted?, video_off? }  (only to the device on the call)
   call:ended        { call_id, status, end_reason, duration_sec }
   secret:request    { secret_chat }   → all of the peer's devices; the first to accept owns the chat
   secret:accepted   { secret_chat }   → the initiating device (their_key = peer's public key)
   secret:taken      { secret_chat_id, session_id }  → peer's other devices drop the request
   secret:closed     { secret_chat_id, reason }
   secret:message    { message }       → only to the other device of the chat (ciphertext)
   secret:delivered  { secret_chat_id, message_ids } · secret:read { secret_chat_id, max_id, read_at }
   secret:typing     { secret_chat_id } · secret:deleted { secret_chat_id, message_ids } · secret:notify { secret_chat_id, kind }
*/

let io = null;
const CALL_GRACE_MS = 15 * 1000;

const userRoom = (id) => `user:${id}`;
const sessionRoom = (id) => `session:${id}`;


// how long the server takes to accept a message (ms): logged every 15 min as "send timing" for diagnose
const sendTimes = [];
setInterval(() => {
  if (!sendTimes.length) return;
  const t = sendTimes.splice(0).sort((a, b) => a - b);
  const at = (q) => t[Math.min(t.length - 1, Math.floor(q * t.length))].toFixed(1);
  console.log(`send timing: n=${t.length} p50=${at(0.5)}ms p95=${at(0.95)}ms max=${t[t.length - 1].toFixed(1)}ms`); // eslint-disable-line no-console
}, 15 * 60 * 1000).unref();

function toAck(err) {
  if (err instanceof AppError) return { ok: false, error: err.code, message: err.message, ...(err.extra || {}), status: err.status };
  // eslint-disable-next-line no-console
  console.error('Socket handler error', err);
  return { ok: false, error: 'server_error', status: 500, message: 'Something went wrong' };
}

function handler(fn) {
  return async (payload, ack) => {
    const reply = typeof ack === 'function' ? ack : () => {};
    try {
      const result = await fn(payload && typeof payload === 'object' ? payload : {});
      reply({ ok: true, ...(result || {}) });
    } catch (err) {
      reply(toAck(err));
    }
  };
}

function emitToUsers(userIds, event, payload) {
  if (!io) return;
  for (const id of new Set(userIds)) io.to(userRoom(id)).emit(event, payload);
}

/** Users allowed to see `userId`'s online status: private-chat peers, filtered by privacy and blocks. */
async function presenceAudience(userId) {
  const u = await db.one('SELECT privacy_last_seen FROM users WHERE id = $1', [userId]);
  if (!u) return [];
  // "last seen" privacy + its exceptions (always / never share with)
  const rows = await db.many(
    `SELECT DISTINCT cm2.user_id FROM chat_members cm1
     JOIN chats c ON c.id = cm1.chat_id AND c.type = 'private'
     JOIN chat_members cm2 ON cm2.chat_id = c.id AND cm2.user_id <> cm1.user_id
     LEFT JOIN privacy_exceptions pe ON pe.owner_id = $1 AND pe.setting = 'last_seen' AND pe.target_id = cm2.user_id
     WHERE cm1.user_id = $1
       AND NOT EXISTS (SELECT 1 FROM blocks b WHERE (b.blocker_id = $1 AND b.blocked_id = cm2.user_id)
                                                OR (b.blocker_id = cm2.user_id AND b.blocked_id = $1))
       AND (pe.allow IS TRUE OR (pe.allow IS NULL AND (
             $2 = 'everyone'
             OR ($2 = 'contacts' AND EXISTS (SELECT 1 FROM contacts ct WHERE ct.owner_id = $1 AND ct.contact_id = cm2.user_id)))))`,
    [userId, u.privacy_last_seen],
  );
  return rows.map((r) => r.user_id);
}

async function broadcastPresence(userId, online) {
  let lastSeen = null;
  if (!online) {
    const r = await db.one('UPDATE users SET last_seen_at = now() WHERE id = $1 RETURNING last_seen_at', [userId]);
    lastSeen = r ? new Date(r.last_seen_at).toISOString() : null;
  }
  const audience = await presenceAudience(userId);
  emitToUsers(audience, 'presence', { user_id: userId, online, last_seen: lastSeen });
}

function previewText(message) {
  // Hushavia custom emoji (Private Use Area U+E900…) show as a fox in notifications
  return previewRaw(message).replace(/[\uE900-\uE9FF]/g, '🦊');
}

function previewRaw(message) {
  if (message.meta?.security_notice || message.sender?.username?.toLowerCase() === 'hushaviacodes') return 'New security alert';
  if (message.view_once) return message.type === 'voice' ? '🎤 View once voice message' : message.type === 'video' ? '🎬 View once video' : '📷 View once photo';
  switch (message.type) {
    case 'image':
      return message.text ? `📷 ${message.text}` : '📷 Photo';
    case 'video':
      return message.text ? `🎬 ${message.text}` : '🎬 Video';
    case 'voice':
      return '🎤 Voice message';
    case 'video_note':
      return '📹 Video message';
    case 'file':
      return `📎 ${message.media && message.media.name ? message.media.name : 'File'}`;
    case 'poll':
      return `📊 ${message.text}`;
    case 'location':
      return message.meta && message.meta.live ? '📍 Live location' : '📍 Location';
    case 'sticker':
      return `${(message.meta && message.meta.sticker && message.meta.sticker.emoji) || '🙂'} Sticker`;
    case 'gif':
      return message.text ? `GIF · ${message.text}` : 'GIF';
    case 'crypto':
      return require('../services/wallet.service').previewText(message.meta); // eslint-disable-line global-require
    case 'signal':
      return require('../services/signal.service').previewText(message.meta); // eslint-disable-line global-require
    case 'gift':
    case 'giveaway':
      return require('../services/coinplus.service').previewText(message.type, message.meta); // eslint-disable-line global-require
    case 'contact':
      return `👤 ${(message.meta && message.meta.contact && message.meta.contact.name) || 'Contact'}`;
    default:
      // **bold** _italic_ ~strike~ ++underline++ `code` [text](link) "> quote" ``` → plain; ||spoiler|| stays hidden
      return String(message.text || '')
        .replace(/^\s*```[A-Za-z0-9_+-]*\s*$/gm, '')
        .replace(/^> ?/gm, '')
        .replace(/\n{2,}/g, '\n')
        .trim()
        .replace(/\|\|([^\n]+?)\|\|/g, '▒▒▒▒')
        .replace(/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)/g, '$1')
        .replace(/(?<![\w+])\+\+(?=[^\s+])([^\n]*?[^\s+])\+\+(?![\w+])/g, '$1')
        .replace(/\*\*([^\n]+?)\*\*/g, '$1')
        .replace(/`([^`\n]+)`/g, '$1')
        .replace(/(^|[^\w~])~([^\n~]+?)~(?![\w~])/g, '$1$2')
        .replace(/(^|[^\w\\])_([^\n_]+?)_(?!\w)/g, '$1$2');
  }
}

/**
 * People whose app looked open got the message over the live connection only. On mobile data that
 * connection can be dead without anyone knowing yet; if their phone hasn't confirmed the message
 * within a few seconds, they get the notification too — so nothing waits until the next reconnect.
 */
const LATE_MS = 7000;
function checkDeliveredSoon(e) {
  const { chatId, message, memberIds, senderId } = e;
  if (!message || message.type === 'system' || message.silent || message.thread_id) return;
  const live = memberIds.filter((id) => Number(id) !== Number(senderId) && presence.isActive(id));
  if (!live.length || live.length > 300) return; // big channels: the regular path is enough
  setTimeout(async () => {
    try {
      const chat = await db.one('SELECT type FROM chats WHERE id = $1', [chatId]);
      if (!chat || chat.type === 'channel') return;
      const late = await db.many(
        'SELECT user_id FROM chat_members WHERE chat_id = $1 AND user_id = ANY($2::bigint[]) AND last_delivered_message_id < $3',
        [chatId, live, message.id],
      );
      if (late.length) await pushNewMessage({ ...e, only: late.map((r) => Number(r.user_id)) });
    } catch (err) {
      console.error('late push error', err); // eslint-disable-line no-console
    }
  }, LATE_MS).unref();
}

async function pushNewMessage({ chatId, message, memberIds, senderId, only }) {
  if (message.type === 'system' || message.silent || message.thread_id) return;
  const offline = only || memberIds.filter((id) => id !== senderId && !presence.isActive(id));
  if (offline.length === 0) return;
  // muted chats still notify people who were @mentioned / replied to
  const rows = await db.many(
    `SELECT m.user_id, m.is_locked, u.notify_settings AS ns FROM chat_members m JOIN users u ON u.id = m.user_id
     WHERE m.chat_id = $1 AND m.user_id = ANY($2::bigint[]) AND NOT m.is_request
       AND (m.muted_until IS NULL OR m.muted_until < now() OR m.user_id = ANY($3::bigint[]))`,
    [chatId, offline, message.mentions || []],
  ).then(async (all) => {
    // Settings → Notifications: private chats / groups / channels can be switched off (an @mention still comes through)
    const ct = (await db.one('SELECT type FROM chats WHERE id = $1', [chatId]))?.type;
    const key = ct === 'channel' ? 'channels' : ct === 'group' ? 'groups' : 'private';
    const mentioned = new Set((message.mentions || []).map(Number));
    return all.filter((r) => (r.ns || {})[key] !== false || mentioned.has(Number(r.user_id)));
  });
  const noPreview = new Set(rows.filter((r) => (r.ns || {}).preview === false).map((r) => Number(r.user_id)));
  // locked chats: a plain "New message" (no name, no text) — the phone opens the chat after the fingerprint
  const locked = rows.filter((r) => r.is_locked).map((r) => r.user_id);
  if (locked.length) {
    await push.sendToUsers(locked, { title: 'Hushavia', body: 'New message' }, { type: 'message', chat_id: chatId, message_id: message.id, locked: 1 });
  }
  const targets = rows.filter((r) => !r.is_locked).map((r) => r.user_id);
  if (targets.length === 0) return;
  if (message.meta?.security_notice || message.sender?.username?.toLowerCase() === 'hushaviacodes') {
    await push.sendToUsers(targets, { title: 'Hushavia', body: 'New security alert' },
      { type: 'message', chat_id: chatId, message_id: message.id, security_notice: 1 },
      { dataOnlyAndroid: true });
    return;
  }
  const chat = await db.one('SELECT type, title, avatar_media_id FROM chats WHERE id = $1', [chatId]);
  const plain = targets.filter((id) => noPreview.has(Number(id)));
  // the picture next to the notification: the group's photo, or the sender's when anyone may see it
  // (no photo: the initials on the same colour the app shows)
  let avatarId = null;
  let letters = null;
  if (chat.type !== 'private') {
    avatarId = chat.avatar_media_id;
    letters = letterAvatar.urlFor(config.publicUrl, chat.title, chatId);
  } else if (senderId) {
    const s = await db.one('SELECT avatar_media_id, privacy_avatar, first_name, last_name FROM users WHERE id = $1', [senderId]);
    if (s && s.avatar_media_id && (!s.privacy_avatar || s.privacy_avatar === 'everyone')) avatarId = s.avatar_media_id;
    if (s) letters = letterAvatar.urlFor(config.publicUrl, `${s.first_name || ''} ${s.last_name || ''}`, senderId);
  }
  const avatar = avatarId ? `${config.publicUrl}/api/media/${avatarId}/public?v=s` : (letters || undefined);
  const full = targets.filter((id) => !noPreview.has(Number(id)));
  if (chat.type === 'channel') {
    if (full.length) await push.sendToUsers(full, { title: chat.title, body: previewText(message) }, { type: 'message', chat_id: chatId, message_id: message.id, avatar });
    if (plain.length) await push.sendToUsers(plain, { title: chat.title, body: 'New post' }, { type: 'message', chat_id: chatId, message_id: message.id, avatar });
    return;
  }
  const senderName = message.sender
    ? userService.displayName({ ...message.sender, status: message.sender.deleted ? 'deleted' : 'active' })
    : 'Someone';
  const body = previewText(message);
  const notification =
    chat.type === 'group' ? { title: chat.title, body: `${senderName}: ${body}` } : { title: senderName, body };
  const notify = require('../services/notify.service');
  if (plain.length) {
    // "Show message text" off: who wrote, but not what
    await push.sendToUsers(plain, { title: notification.title, body: 'New message' }, {
      type: 'message',
      chat_id: chatId,
      message_id: message.id,
      chat_title: chat.type === 'group' ? chat.title : senderName,
      sender: senderName,
      group: chat.type === 'group' ? 1 : 0,
      avatar,
    }, { dataOnlyAndroid: true, category: 'MESSAGE', perSession: (row) => ({ reply_token: notify.replyToken(row.user_id, row.id, chatId) }) });
  }
  if (!full.length) return;
  await push.sendToUsers(full, notification, {
    type: 'message',
    chat_id: chatId,
    message_id: message.id,
    chat_title: chat.type === 'group' ? chat.title : senderName,
    sender: senderName,
    group: chat.type === 'group' ? 1 : 0,
    avatar,
  }, {
    dataOnlyAndroid: true,
    category: 'MESSAGE',
    perSession: (row) => ({ reply_token: notify.replyToken(row.user_id, row.id, chatId) }),
  });
}

function wireBus() {
  bus.on('message:new', (e) => {
    emitToUsers(e.memberIds, 'message:new', { chat_id: e.chatId, message: e.message });
    pushNewMessage(e).catch((err) => console.error('push error', err)); // eslint-disable-line no-console
    checkDeliveredSoon(e);
  });
  bus.on('message:edited', (e) => emitToUsers(e.memberIds, 'message:edited', { chat_id: e.chatId, message: e.message }));
  bus.on('message:deleted', (e) => emitToUsers(e.userIds, 'message:deleted', { chat_id: e.chatId, message_ids: e.messageIds }));
  bus.on('chat:updated', (e) => emitToUsers(e.memberIds, 'chat:updated', { chat_id: e.chatId }));
  bus.on('chat:removed', (e) => emitToUsers(e.userIds, 'chat:removed', { chat_id: e.chatId }));
  bus.on('draft:updated', (e) => emitToUsers([e.userId], 'draft:updated', { chat_id: e.chatId, text: e.text, at: e.at }));
  bus.on('receipt:read', (e) =>
    emitToUsers(e.memberIds.filter((id) => id !== e.userId), 'receipt:read', {
      chat_id: e.chatId,
      user_id: e.userId,
      message_id: e.messageId,
    }),
  );
  bus.on('receipt:delivered', (e) =>
    emitToUsers(e.memberIds.filter((id) => id !== e.userId), 'receipt:delivered', {
      chat_id: e.chatId,
      user_id: e.userId,
      message_id: e.messageId,
    }),
  );
  bus.on('message:reactions', (e) =>
    emitToUsers(e.memberIds, 'message:reactions', {
      chat_id: e.chatId,
      message_id: e.messageId,
      reactions: e.reactions,
      user_id: e.userId,
    }),
  );
  bus.on('message:poll', (e) => emitToUsers(e.memberIds, 'message:poll', { chat_id: e.chatId, message_id: e.messageId, poll: e.poll }));
  bus.on('support:reply', (e) => {
    emitToUsers([e.userId], 'support:updated', { ticket_id: e.ticketId });
    if (!presence.isActive(e.userId)) {
      push
        .sendToUsers([e.userId], { title: `Support: ${e.subject}`, body: e.text }, { type: 'support', ticket_id: e.ticketId })
        .catch(() => {});
    }
  });
  // --- extra pushes, each behind its own switch in Settings → Notifications
  async function wantPush(userIds, key, chatId) {
    const ids = [...new Set(userIds.map(Number))].filter((id) => id && !presence.isActive(id));
    if (!ids.length) return [];
    const rows = await db.many(
      chatId
        ? `SELECT u.id, u.notify_settings AS ns FROM users u JOIN chat_members m ON m.user_id = u.id AND m.chat_id = $2
           WHERE u.id = ANY($1::bigint[]) AND NOT m.is_locked AND (m.muted_until IS NULL OR m.muted_until < now())`
        : 'SELECT u.id, u.notify_settings AS ns FROM users u WHERE u.id = ANY($1::bigint[])',
      chatId ? [ids, chatId] : [ids],
    );
    return rows.filter((r) => (r.ns || {})[key] !== false).map((r) => r.id);
  }
  const nameOf = async (id) => {
    const u = await db.one('SELECT first_name, last_name FROM users WHERE id = $1', [id]);
    return u ? `${u.first_name || ''} ${u.last_name || ''}`.trim() || 'Someone' : 'Someone';
  };
  bus.on('message:reactions', async (e) => {
    try {
      if (!e.emoji || !e.authorId || Number(e.authorId) === Number(e.userId)) return;
      const to = await wantPush([e.authorId], 'reactions', e.chatId);
      if (!to.length) return;
      const who = await nameOf(e.userId);
      const m = await db.one('SELECT type, text FROM messages WHERE id = $1', [e.messageId]);
      const what = m && m.text ? `“${cut(m.text, 60)}”` : 'your message';
      await push.sendToUsers(to, { title: who, body: `Reacted ${e.emoji} to ${what}` }, { type: 'message', chat_id: e.chatId, message_id: e.messageId }, { tag: `r${e.chatId}` });
    } catch (_) {
      /* best-effort */
    }
  });
  bus.on('message:pinned', async (e) => {
    try {
      const members = await db.many('SELECT user_id FROM chat_members WHERE chat_id = $1 AND user_id <> $2 AND NOT is_request', [e.chatId, e.userId]);
      const to = await wantPush(members.map((r) => r.user_id), 'pinned', e.chatId);
      if (!to.length) return;
      const chat = await db.one('SELECT title FROM chats WHERE id = $1', [e.chatId]);
      const m = await db.one('SELECT type, text, meta FROM messages WHERE id = $1', [e.messageId]);
      const who = await nameOf(e.userId);
      const body = `${who} pinned ${m && m.text ? `“${cut(m.text, 80)}”` : 'a message'}`;
      await push.sendToUsers(to, { title: (chat && chat.title) || 'Hushavia', body }, { type: 'message', chat_id: e.chatId, message_id: e.messageId });
    } catch (_) {
      /* best-effort */
    }
  });
  bus.on('user:updated', async ({ userId }) => {
    try {
      const rows = await db.many(
        `SELECT DISTINCT cm2.user_id FROM chat_members cm1
         JOIN chats c ON c.id = cm1.chat_id AND c.type = 'private'
         JOIN chat_members cm2 ON cm2.chat_id = c.id
         WHERE cm1.user_id = $1`,
        [userId],
      );
      emitToUsers(rows.map((r) => r.user_id), 'user:updated', { user_id: userId });
    } catch (err) {
      console.error(err); // eslint-disable-line no-console
    }
  });
  const relay = ({ event, payload, userIds, sessionIds }) => {
    if (!io) return;
    if (userIds && userIds.length) emitToUsers(userIds, event, payload);
    for (const sid of sessionIds || []) if (sid) io.to(sessionRoom(sid)).emit(event, payload);
  };
  bus.on('call:emit', relay);
  bus.on('rt:emit', relay);
  bus.on('sessions:revoked', ({ userId, sessionIds, reason }) => {
    (sessionIds ? Promise.all(sessionIds.map((id) => callService.endBySession(id))) : callService.endByUser(userId)).catch(() => {});
    (sessionIds ? Promise.all(sessionIds.map((id) => secretService.closeBySession(id))) : secretService.closeByUser(userId)).catch(() => {});
    if (!io) return;
    const rooms = sessionIds ? sessionIds.map(sessionRoom) : [userRoom(userId)];
    for (const room of rooms) {
      io.to(room).emit('session:revoked', { reason });
      io.in(room).disconnectSockets(true);
    }
  });
}

function init(httpServer) {
  // "online" follows the app being on screen (see presence.js), not just a connected socket
  presence.setListener((userId, online) => broadcastPresence(userId, online).catch(() => {}));
  io = new Server(httpServer, {
    cors: { origin: config.corsOrigins.includes('*') ? '*' : config.corsOrigins },
    maxHttpBufferSize: 1e6,
    // patient with slow mobile data (a short ping wait dropped working connections → "Connecting…");
    // "online" doesn't depend on this anyway: it follows the app being on screen (presence.js)
    // a connection that died silently (phone switched network, went to sleep) is noticed within ~35 s
    pingInterval: 15000,
    pingTimeout: 20000,
  });

  io.use(async (socket, next) => {
    try {
      const header = socket.handshake.headers.authorization || '';
      const token = (socket.handshake.auth && socket.handshake.auth.token) || (header.startsWith('Bearer ') ? header.slice(7) : null);
      // behind nginx the socket's own address is 127.0.0.1: the real one is the LAST entry nginx added
      const fwd = config.trustProxy ? String(socket.handshake.headers['x-forwarded-for'] || '').split(',').pop().trim() : '';
      if (await require('../http/middleware').isIpBlocked(fwd || socket.handshake.address)) throw new AppError(403, 'ip_blocked', 'Blocked');
      const { user, sessionId } = await authService.authenticate(token);
      socket.data.userId = user.id;
      socket.data.sessionId = sessionId;
      socket.data.memberCache = new Map(); // chatId -> expiresAt
      next();
    } catch (err) {
      const e = new Error(err instanceof AppError ? err.code : 'unauthorized');
      e.data = err instanceof AppError ? { code: err.code, message: err.message, ...(err.extra || {}) } : {};
      next(e);
    }
  });

  io.on('connection', (socket) => {
    const uid = socket.data.userId;
    socket.join(userRoom(uid));
    socket.join(sessionRoom(socket.data.sessionId));
    presence.add(uid);
    // the app says in the handshake if it connected while hidden (then it stays "last seen")
    presence.socketUp(socket.id, uid, { foreground: !(socket.handshake.auth && socket.handshake.auth.active === false) });
    // the app tells us when it goes to the background / comes back, so pushes aren't skipped while it's hidden
    socket.on('app:state', (p) => presence.setForeground(socket.id, uid, !(p && p.active === false)));
    messageService.markAllDelivered(uid).catch(() => {});
    db.query('UPDATE sessions SET last_active_at = now() WHERE id = $1', [socket.data.sessionId]).catch(() => {});

    async function isMember(chatId) {
      const cached = socket.data.memberCache.get(chatId);
      if (cached && cached > Date.now()) return true;
      const r = await db.one('SELECT 1 AS x FROM chat_members WHERE chat_id = $1 AND user_id = $2', [chatId, uid]);
      if (r) socket.data.memberCache.set(chatId, Date.now() + 60 * 1000);
      return !!r;
    }

    socket.on(
      'message:send',
      handler(async (p) => {
        const t0 = process.hrtime.bigint();
        const r = await messageService.sendMessage(uid, p.chat_id, p);
        sendTimes.push(Number(process.hrtime.bigint() - t0) / 1e6);
        if (sendTimes.length > 2000) sendTimes.splice(0, 1000);
        return r && (r.scheduled || r.queued) ? r : { message: r };
      }),
    );
    // the history of a chat over the already-open connection: no new HTTPS handshake (≈ ½ s from far away)
    socket.on(
      'messages:list',
      handler((p) => {
        // the same page an app asks for over HTTPS; a socket can't ask faster than the app ever needs
        if (!rateLimit.hit(`mlist:${socket.id}`, 60, 10 * 1000).allowed) throw new AppError(429, 'rate_limited', 'Slow down');
        const q = {};
        for (const k of ['limit', 'before', 'after', 'around', 'thread_id', 'topic_id']) if (p[k] !== undefined && p[k] !== null) q[k] = String(p[k]);
        return messageService.listMessages(uid, p.chat_id, q);
      }),
    );
    socket.on(
      'message:read',
      handler((p) => messageService.markRead(uid, p.chat_id, p.message_id)),
    );
    socket.on(
      'message:delivered',
      handler((p) => messageService.markDelivered(uid, p.chat_id, p.message_id)),
    );
    // "typing…", "recording a voice message…", "sending a photo…" (cancel = stopped)
    const TYPING_ACTIONS = ['typing', 'recording_voice', 'recording_video', 'uploading_photo', 'uploading_video', 'uploading_file', 'choosing_sticker', 'cancel'];
    socket.on('typing', async (p) => {
      try {
        const chatId = parseInt(p && p.chat_id, 10);
        if (!Number.isSafeInteger(chatId) || chatId <= 0) return;
        const action = TYPING_ACTIONS.includes(p && p.action) ? p.action : 'typing';
        if (!rateLimit.hit(`typing:${socket.id}:${chatId}:${action}`, 1, 2500).allowed) return;
        if (!(await isMember(chatId))) return;
        // channels: nobody sees subscribers "typing" (only nothing would be posted) — and it would reach every subscriber
        const ct = await db.one(`SELECT c.type, m.role FROM chats c JOIN chat_members m ON m.chat_id = c.id AND m.user_id = $2 WHERE c.id = $1`, [chatId, uid]);
        if (!ct || ct.type === 'channel') return;
        // "Show when I'm typing" off: nobody sees it (cancel still goes out, so nothing gets stuck)
        if (action !== 'cancel') {
          const me = await db.one('SELECT show_typing FROM users WHERE id = $1', [uid]);
          if (me && me.show_typing === false) return;
        }
        const ids = (await chatService.memberIds(chatId)).filter((id) => id !== uid);
        emitToUsers(ids, 'typing', { chat_id: chatId, user_id: uid, action });
      } catch (_) {
        /* ignore */
      }
    });

    const callLimit = (fn, limit = 300) => async (p, ack) => {
      if (!rateLimit.hit(`callsig:${socket.id}`, limit, 10 * 1000).allowed) {
        if (typeof ack === 'function') ack({ ok: false, error: 'rate_limited', message: 'Slow down' });
        return;
      }
      return fn(p, ack);
    };
    const sid = socket.data.sessionId;
    socket.on('call:start', handler((p) => callService.startCall(uid, sid, p)));
    socket.on('call:accept', handler((p) => callService.acceptCall(uid, sid, p.call_id)));
    socket.on('call:decline', handler((p) => callService.declineCall(uid, p.call_id)));
    socket.on('call:hangup', handler((p) => callService.hangup(uid, p.call_id, p.reason)));
    socket.on('call:ringing', handler((p) => callService.ringing(uid, p && p.call_id)));
    socket.on('call:signal', callLimit(handler((p) => callService.relaySignal(uid, sid, p))));

    // live voice chats
    const vcs = require('../services/voicechat.service'); // eslint-disable-line global-require
    socket.on('vc:join', handler((p) => vcs.join(uid, p.chat_id, p, sid)));
    socket.on('vc:start', handler((p) => vcs.start(uid, p.chat_id, { ...p, session_id: sid })));
    socket.on('vc:leave', handler((p) => vcs.leave(uid, p.chat_id)));
    socket.on('vc:signal', callLimit(handler((p) => vcs.relay(uid, p))));
    socket.on('vc:speaking', handler((p) => vcs.speaking(uid, p)));

    socket.on('secret:create', handler((p) => secretService.create(uid, sid, p)));
    socket.on('secret:accept', handler((p) => secretService.accept(uid, sid, p.secret_chat_id, p)));
    socket.on('secret:close', handler((p) => secretService.close(uid, sid, p.secret_chat_id)));
    socket.on('secret:send', handler((p) => secretService.send(uid, sid, p)));
    socket.on('secret:ack', handler((p) => secretService.ack(uid, sid, p)));
    socket.on('secret:read', handler((p) => secretService.markRead(uid, sid, p)));
    socket.on('secret:typing', handler((p) => secretService.typing(uid, sid, p)));
    socket.on('secret:delete', handler((p) => secretService.deleteMessages(uid, sid, p)));
    socket.on('secret:notify', handler((p) => secretService.notify(uid, sid, p)));

    // the app asks "are you there?" after a network switch or when an answer is late: a quick ack
    // shows the connection is alive; no ack in a couple of seconds and the app reconnects at once
    socket.on('hb', (_p, ack) => {
      if (typeof ack === 'function') ack({ ok: true });
    });
    socket.on('disconnect', () => {
      presence.remove(uid);
      presence.socketDown(socket.id, uid);
      // Give a flaky mobile connection a moment to come back before dropping this device's call.
      const t = setTimeout(async () => {
        try {
          if (!io) return;
          const still = await io.in(sessionRoom(sid)).fetchSockets();
          if (still.length === 0) {
            await callService.endBySession(sid);
            await require('../services/voicechat.service').leaveBySession(sid); // eslint-disable-line global-require
          }
        } catch (_) {
          /* ignore */
        }
      }, CALL_GRACE_MS);
      if (t.unref) t.unref();
    });
  });

  return io;
}

wireBus();

/** On shutdown: drop every live connection so the old process can exit at once (apps reconnect to the new one). */
function disconnectAll() {
  if (io) io.disconnectSockets(true);
}

module.exports = { init, emitToUsers, disconnectAll };
