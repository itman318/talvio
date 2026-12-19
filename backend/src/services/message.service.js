'use strict';

const db = require('../db');
const { cut } = require('../utils/text');
const bus = require('../bus');
const settings = require('./settings.service');
const userService = require('./user.service');
const chatService = require('./chat.service');
const mediaService = require('./media.service');
const moderation = require('./moderation.service');
const rateLimit = require('../utils/rateLimit');
const v = require('../utils/validate');
const { AppError, badRequest, conflict, forbidden, notFound } = require('../utils/errors');

const EFFECTS = ['confetti', 'hearts', 'balloons', 'fireworks'];
const SEND_TYPES = ['text', 'image', 'video', 'voice', 'video_note', 'file', 'poll', 'location', 'sticker', 'gif', 'contact', 'crypto', 'gift', 'giveaway', 'signal'];
const SLOW_MODE_VALUES = [0, 10, 30, 60, 300, 900, 3600];
const MENTION_RE = /(^|[^A-Za-z0-9_@])@([A-Za-z][A-Za-z0-9_]{3,31})/g;
const MEDIA_KINDS_FOR_TYPE = {
  image: ['image'],
  video: ['video'],
  voice: ['voice'],
  video_note: ['video'],
  file: ['file', 'image', 'video', 'voice'],
};
const MAX_TEXT = 4096;
const MAX_CAPTION = 1024;
const BROADCAST_VIEWER = 0; // serialize as a stranger would see it (privacy-safe for fan-out)
// the first eight show in the quick bar; the rest behind its “+”
const REACTIONS = ['👍', '❤️', '🔥', '😂', '😮', '😢', '👏', '🙏', '🎉', '👎', '😍', '🥰', '🤩', '😁', '🤣', '🥳', '😎', '😇', '🤔', '🤯', '😱', '😡', '😴', '👀', '🙌', '💪', '🤝', '👌', '💯', '⚡', '🏆', '🚀', '🎯', '💜', '💔', '🍾'];

const VISIBLE_SQL = `m.deleted_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM message_hidden h WHERE h.user_id = $USER AND h.message_id = m.id)`;

function iso(d) {
  return d ? new Date(d).toISOString() : null;
}

function minimalUser(u) {
  if (!u) return null;
  return {
    id: u.id,
    first_name: u.first_name,
    last_name: u.last_name,
    username: u.username,
    avatar_url: u.avatar_url,
    deleted: !!u.deleted,
    is_bot: !!u.is_bot,
  };
}

function nameOf(serializedUser) {
  if (!serializedUser) return 'Deleted Account';
  return userService.displayName({ ...serializedUser, status: serializedUser.deleted ? 'deleted' : 'active' });
}

// ------------------------------------------------------------------ polls & reactions (read side)
async function loadPolls(viewerId, messageIds) {
  const map = new Map();
  if (!messageIds.length) return map;
  const polls = await db.many('SELECT * FROM polls WHERE message_id = ANY($1::bigint[])', [messageIds]);
  if (!polls.length) return map;
  const pollIds = polls.map((p) => p.id);
  const options = await db.many('SELECT poll_id, idx, text FROM poll_options WHERE poll_id = ANY($1::bigint[]) ORDER BY idx', [pollIds]);
  const counts = await db.many(
    'SELECT poll_id, option_idx, count(*) AS n FROM poll_votes WHERE poll_id = ANY($1::bigint[]) GROUP BY poll_id, option_idx',
    [pollIds],
  );
  const voters = await db.many(
    'SELECT poll_id, count(DISTINCT user_id) AS n FROM poll_votes WHERE poll_id = ANY($1::bigint[]) GROUP BY poll_id',
    [pollIds],
  );
  const mine = viewerId
    ? await db.many('SELECT poll_id, option_idx FROM poll_votes WHERE poll_id = ANY($1::bigint[]) AND user_id = $2', [pollIds, viewerId])
    : [];
  for (const p of polls) {
    const myVotes = mine.filter((x) => x.poll_id === p.id).map((x) => x.option_idx);
    const closed = !!p.closed_at || (p.close_at && new Date(p.close_at) <= new Date());
    const reveal = p.is_quiz && (closed || myVotes.length > 0);
    map.set(p.message_id, {
      id: p.id,
      question: p.question,
      options: options
        .filter((o) => o.poll_id === p.id)
        .map((o) => ({ text: o.text, votes: (counts.find((c) => c.poll_id === p.id && c.option_idx === o.idx) || { n: 0 }).n })),
      total_voters: (voters.find((x) => x.poll_id === p.id) || { n: 0 }).n,
      anonymous: p.is_anonymous,
      multiple: p.multiple,
      quiz: p.is_quiz,
      closed: !!closed,
      close_at: p.close_at && !p.closed_at ? new Date(p.close_at).toISOString() : null,
      my_votes: myVotes,
      correct_option: reveal ? p.correct_option : null,
      explanation: reveal ? p.explanation : null,
    });
  }
  return map;
}

async function loadReactions(viewerId, messageIds) {
  const map = new Map();
  if (!messageIds.length) return map;
  const rows = await db.many(
    `SELECT message_id, emoji, count(*) AS n FROM message_reactions WHERE message_id = ANY($1::bigint[])
     GROUP BY message_id, emoji ORDER BY n DESC`,
    [messageIds],
  );
  const mine = viewerId
    ? await db.many('SELECT message_id, emoji FROM message_reactions WHERE message_id = ANY($1::bigint[]) AND user_id = $2', [messageIds, viewerId])
    : [];
  for (const r of rows) {
    if (!map.has(r.message_id)) map.set(r.message_id, { list: [], mine: null });
    map.get(r.message_id).list.push({ emoji: r.emoji, count: r.n });
  }
  for (const r of mine) {
    if (!map.has(r.message_id)) map.set(r.message_id, { list: [], mine: null });
    map.get(r.message_id).mine = r.emoji;
  }
  return map;
}

/** Converts message rows to API objects (batched lookups for media, replies, senders, polls, reactions). */
async function serializeRows(viewerId, rows) {
  if (rows.length === 0) return [];
  const ids = rows.map((r) => r.id);
  const chatIds = [...new Set(rows.map((r) => r.chat_id))];
  const chats = await db.many('SELECT id, type, signatures, comments_enabled FROM chats WHERE id = ANY($1::bigint[])', [chatIds]);
  const chatMap = new Map(chats.map((c) => [c.id, c]));

  const replyIds = [...new Set(rows.map((r) => r.reply_to_id).filter(Boolean))];
  const replies = replyIds.length
    ? await db.many('SELECT id, sender_id, type, text, media_id, meta, deleted_at FROM messages WHERE id = ANY($1::bigint[])', [replyIds])
    : [];
  const replyMap = new Map(replies.map((r) => [r.id, r]));

  // Replies include safe media metadata so audio files can be identified accurately.
  // Never include deleted or view-once media.
  const REPLY_THUMB = ['image', 'video', 'gif', 'sticker', 'video_note', 'file'];
  const replyMedia = (r) => (r && !r.deleted_at && r.media_id && REPLY_THUMB.includes(r.type) && !(r.meta && (r.meta.view_once || r.meta.paid)) ? r.media_id : null);
  const mediaIds = [...new Set([...rows.map((r) => r.media_id), ...replies.map(replyMedia)].filter(Boolean))];
  const medias = mediaIds.length ? await db.many('SELECT * FROM media WHERE id = ANY($1::bigint[])', [mediaIds]) : [];
  const mediaMap = new Map(medias.map((m) => [m.id, m]));

  const userIds = [...rows.map((r) => r.sender_id), ...replies.map((r) => r.sender_id), ...rows.map((r) => r.via_bot_id)].filter(Boolean);
  const users = await userService.getUsersMap(viewerId, userIds);
  const polls = await loadPolls(viewerId, rows.filter((r) => r.type === 'poll').map((r) => r.id));
  const reactions = await loadReactions(viewerId, ids);
  const mentionRows = await db.many('SELECT message_id, user_id FROM message_mentions WHERE message_id = ANY($1::bigint[])', [ids]);
  // a forwarded channel post shows the original post's views (like the post itself does)
  const fwdIds = [...new Set(rows.map((r) => r.forward_source_id).filter(Boolean))];
  const fwdViews = new Map((fwdIds.length
    ? await db.many(`SELECT m.id, m.views_count FROM messages m JOIN chats c ON c.id = m.chat_id WHERE m.id = ANY($1::bigint[]) AND c.type = 'channel'`, [fwdIds])
    : []).map((r) => [r.id, r.views_count || 0]));
  const postIds = rows.filter((r) => !r.thread_id && (chatMap.get(r.chat_id) || {}).type === 'channel').map((r) => r.id);
  const commentRows = postIds.length
    ? await db.many(
      `SELECT thread_id, count(*)::int AS n FROM messages WHERE thread_id = ANY($1::bigint[]) AND deleted_at IS NULL GROUP BY thread_id`,
      [postIds],
    )
    : [];
  const commentMap = new Map(commentRows.map((c) => [c.thread_id, c.n]));
  // groups: "owner" / "admin" (or their custom title) / a member tag next to the sender's name
  const groupRows = rows.filter((r) => r.sender_id && (chatMap.get(r.chat_id) || {}).type === 'group');
  const badgeRows = groupRows.length
    ? await db.many(
      `SELECT chat_id, user_id, role, admin_title, member_tag FROM chat_members
       WHERE chat_id = ANY($1::bigint[]) AND user_id = ANY($2::bigint[])`,
      [[...new Set(groupRows.map((r) => r.chat_id))], [...new Set(groupRows.map((r) => r.sender_id))]],
    )
    : [];
  const badgeMap = new Map(badgeRows.map((b) => [`${b.chat_id}:${b.user_id}`, b]));
  const badgeOf = (m) => {
    const b = badgeMap.get(`${m.chat_id}:${m.sender_id}`);
    if (!b) return null;
    if (b.role === 'owner') return { kind: 'owner', text: b.admin_title || 'owner' };
    if (b.role === 'admin') return { kind: 'admin', text: b.admin_title || 'admin' };
    return b.member_tag ? { kind: 'tag', text: b.member_tag } : null;
  };
  // voice, round video, video and audio files: the sender sees when they were played
  const PLAYABLE = ['voice', 'video_note', 'video', 'file'];
  const voiceIds = rows.filter((r) => PLAYABLE.includes(r.type)).map((r) => r.id);
  const playRows = voiceIds.length
    ? await db.many('SELECT message_id, count(*)::int AS n FROM message_plays WHERE message_id = ANY($1::bigint[]) GROUP BY message_id', [voiceIds])
    : [];
  const playMap = new Map(playRows.map((p) => [p.message_id, p.n]));
  // paid photos and videos: locked (no file, a blurred preview and the price) until this viewer pays
  const paidIds = rows.filter((r) => r.meta && r.meta.paid && Number(r.sender_id) !== Number(viewerId)).map((r) => r.id);
  const unlocked = new Set(paidIds.length && viewerId
    ? (await db.many('SELECT message_id FROM paid_unlocks WHERE user_id = $1 AND message_id = ANY($2::bigint[])', [viewerId, paidIds])).map((x) => Number(x.message_id))
    : []);
  const lockedOf = (m) => !!(m.meta && m.meta.paid) && Number(m.sender_id) !== Number(viewerId) && !unlocked.has(Number(m.id));
  // what a locked one shows: its shape and a tiny preview the app blurs, never the file
  const paidPreview = (md) => (md ? { kind: md.kind, width: md.width || null, height: md.height || null, duration: md.duration_sec || null, thumb: md.thumb || null } : null);
  const onceIds = rows.filter((r) => r.meta && r.meta.view_once).map((r) => r.id);
  const onceRows = onceIds.length ? await db.many('SELECT message_id, user_id FROM message_once_views WHERE message_id = ANY($1::bigint[])', [onceIds]) : [];

  return rows.map((m) => {
    const chat = chatMap.get(m.chat_id) || { type: 'private' };
    // comments under a channel post are written by people, so they show the real sender
    const isChannel = chat.type === 'channel' && !m.thread_id;
    const r = m.reply_to_id ? replyMap.get(m.reply_to_id) : null;
    const replyUser = r && r.sender_id ? users.get(r.sender_id) : null;
    const sender = m.sender_id ? users.get(m.sender_id) : null;
    const react = reactions.get(m.id);
    const official = require('../config').playBotProfile && sender?.is_bot ? sender.username?.toLowerCase() : null;
    const wallet = official === 'hushaviawalletbot';
    const plus = official === 'hushaviaplusbot';
    const retiredOffer = wallet && /\/deposit —|address for adding coins|Adding coins with USDT|couldn’t get your address/i.test(m.text)
      || plus && /choose a plan|choose how long to extend|extend it any time|costs .* coins|pay .* coins for|pay by card|can’t be bought/i.test(m.text);
    return {
      id: m.id,
      chat_id: m.chat_id,
      // Channel posts are authored by the channel itself; admins stay anonymous unless signatures are on.
      sender_id: isChannel ? null : m.sender_id,
      sender: isChannel ? null : minimalUser(sender),
      author_signature: isChannel && chat.signatures && m.type !== 'system' ? nameOf(sender) : null,
      sender_badge: chat.type === 'group' ? badgeOf(m) : null,
      via_bot: m.via_bot_id && users.get(m.via_bot_id) ? { id: m.via_bot_id, username: users.get(m.via_bot_id).username } : null,
      type: m.type,
      text: retiredOffer ? 'Open the bot to view your current status and activity.' : m.text,
      // view-once photos never carry the inline preview
      media: m.media_id && !lockedOf(m) ? mediaService.serialize(mediaMap.get(m.media_id), { noThumb: !!(m.meta && m.meta.view_once) }) : null,
      poll: m.type === 'poll' ? polls.get(m.id) || null : null,
      reply_to: r
        ? {
            id: r.id,
            sender_id: isChannel ? null : r.sender_id,
            sender_name: isChannel ? '' : nameOf(replyUser),
            type: r.type,
            // a signal card is quoted by what it is (SELL XAUUSD), not by its note
            // eslint-disable-next-line global-require
            text: r.deleted_at ? '' : r.type === 'signal' ? require('./signal.service').previewText(r.meta) : r.meta?.security_notice || replyUser?.username?.toLowerCase() === 'hushaviacodes' ? 'Security alert' : cut(r.text, 120),
            deleted: !!r.deleted_at,
            media: replyMedia(r) ? mediaService.serialize(mediaMap.get(r.media_id)) : null,
          }
        : null,
      forwarded_from: m.forwarded_from_name ? { user_id: m.forwarded_from_user_id, name: m.forwarded_from_name } : null,
      reactions: react ? react.list : [],
      my_reaction: react ? react.mine : null,
      views: m.forward_source_id && fwdViews.has(m.forward_source_id)
        ? fwdViews.get(m.forward_source_id)
        : ((chatMap.get(m.chat_id) || {}).type === 'private' ? 0 : m.views_count || 0), // no view counts in private chats
      played: PLAYABLE.includes(m.type) ? (playMap.get(m.id) || 0) > 0 : undefined,
      silent: !!m.silent,
      mentions: mentionRows.filter((x) => x.message_id === m.id).map((x) => x.user_id),
      // signal cards also carry what the card shows: the entry low to high, the result, when it closed
      // eslint-disable-next-line global-require
      meta: m.type === 'signal' ? require('./signal.service').decorate(m.meta) || null
        : m.meta && m.meta.paid ? { ...m.meta, paid: { price: m.meta.paid.price, locked: lockedOf(m), preview: lockedOf(m) ? paidPreview(mediaMap.get(m.media_id)) : null } }
          : m.meta || null,
      tips: m.coin_tips || 0, // coins tipped to this channel post
      view_once: !!(m.meta && m.meta.view_once),
      opened_by: m.meta && m.meta.view_once ? onceRows.filter((x) => x.message_id === m.id).map((x) => x.user_id).slice(0, 200) : undefined,
      thread_id: m.thread_id || null,
      album_id: m.album_id || null,
      topic_id: m.topic_id || null,
      comments_count: commentMap.get(m.id) || 0,
      reply_markup: retiredOffer || wallet || plus ? null : m.reply_markup || null,
      link_preview: m.link_preview || null,
      expires_at: iso(m.expires_at),
      client_id: m.client_id || null,
      edited_at: iso(m.edited_at),
      created_at: iso(m.created_at),
    };
  });
}

async function serializeByIds(viewerId, ids) {
  const map = new Map();
  if (!ids.length) return map;
  const rows = await db.many('SELECT * FROM messages WHERE id = ANY($1::bigint[])', [ids]);
  for (const m of await serializeRows(viewerId, rows)) map.set(m.id, m);
  return map;
}

// ------------------------------------------------------------------ reading
// Shared media tabs (chat info → Media / Files / Links / Voice)
const FILTERS = {
  // (bots' paid photos and videos stay in the chat, where they can be unlocked)
  media: "m.type IN ('image', 'video', 'gif') AND NOT COALESCE((m.meta->>'view_once')::boolean, FALSE) AND m.meta->'paid' IS NULL",
  files: "m.type = 'file'",
  voice: "m.type IN ('voice', 'video_note') AND NOT COALESCE((m.meta->>'view_once')::boolean, FALSE)",
  links: "m.type = 'text' AND (m.link_preview IS NOT NULL OR m.text ~* 'https?://')",
};
function filterSql(f) {
  const sql = Object.prototype.hasOwnProperty.call(FILTERS, f) ? FILTERS[f] : null;
  if (!sql) throw badRequest('invalid_filter', 'Unknown filter');
  return sql;
}

/** How many photos/files/links/voice messages a chat has. */
async function mediaCounts(userId, chatIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const vis = VISIBLE_SQL.replace(/\$USER/g, '$3');
  const parts = Object.entries(FILTERS).map(([k, sql]) => `count(*) FILTER (WHERE ${sql}) AS ${k}`).join(', ');
  const r = await db.one(`SELECT ${parts} FROM messages m WHERE m.chat_id = $1 AND m.id > $2 AND ${vis}`, [chat.id, chat.cleared_before_id, userId]);
  return Object.fromEntries(Object.keys(FILTERS).map((k) => [k, Number(r[k])]));
}

async function listMessages(userId, chatIdRaw, query = {}) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const lim = v.limit(query.limit, 50, 100);
  const params = [chat.id, chat.cleared_before_id, userId];
  let cond = `m.chat_id = $1 AND m.id > $2 AND ${VISIBLE_SQL.replace(/\$USER/g, '$3')}`;
  if (query.thread_id) {
    params.push(v.id(query.thread_id, 'thread_id'));
    cond += ` AND m.thread_id = $${params.length}`;
  } else {
    cond += ' AND m.thread_id IS NULL';
  }
  if (chat.is_forum && query.topic_id !== undefined && query.topic_id !== '') {
    if (query.topic_id === 'general' || query.topic_id === '0') {
      cond += ' AND m.topic_id IS NULL';
    } else {
      params.push(v.id(query.topic_id, 'topic_id'));
      cond += ` AND m.topic_id = $${params.length}`;
    }
  }
  if (query.filter) cond += ` AND ${filterSql(query.filter)}`;
  let order = 'DESC';
  if (query.before) {
    params.push(v.id(query.before, 'before'));
    cond += ` AND m.id < $${params.length}`;
  } else if (query.after) {
    params.push(v.id(query.after, 'after'));
    cond += ` AND m.id > $${params.length}`;
    order = 'ASC';
  }
  params.push(lim + 1);
  const rows = await db.many(`SELECT m.* FROM messages m WHERE ${cond} ORDER BY m.id ${order} LIMIT $${params.length}`, params);
  // Remove the lookahead row in query order, before reversing forward pages.
  const hasMore = rows.length > lim;
  if (hasMore) rows.pop();
  if (order === 'ASC') rows.reverse();
  return { messages: await serializeRows(userId, rows), has_more: hasMore };
}

async function getVisibleMessage(userId, messageIdRaw) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m) throw notFound('message_not_found', 'Message not found');
  const chat = await chatService.requireMember(m.chat_id, userId);
  if (m.id <= chat.cleared_before_id) throw notFound('message_not_found', 'Message not found');
  return { m, chat };
}

// ------------------------------------------------------------------ sending
/** Throws if `userId` may not post in `chat` (suspended, channel subscriber, blocked / deleted peer). */
async function assertCanSend(userId, chat, { comment = false } = {}) {
  if (chat.is_suspended) throw forbidden('chat_suspended', 'This group has been suspended');
  if (chat.my_restricted_until && new Date(chat.my_restricted_until) > new Date()) {
    throw forbidden('restricted', `An admin muted you in this group until ${new Date(chat.my_restricted_until).toUTCString()}`);
  }
  if (chat.type === 'channel' && comment) {
    if (!chat.comments_enabled) throw forbidden('comments_disabled', 'Comments are turned off in this channel');
  } else if (chat.type === 'channel' && !chatService.ADMIN_ROLES.includes(chat.my_role)) {
    throw forbidden('not_admin', 'Only channel admins can post');
  }
  if (chat.type === 'private') {
    const peerId = await chatService.privatePeerId(chat.id, userId);
    if (peerId) {
      const peer = await db.one('SELECT id, status, is_bot, first_name, privacy_messages FROM users WHERE id = $1', [peerId]);
      if (!peer || peer.status === 'deleted') throw forbidden('peer_deleted', 'You can’t message a deleted account');
      if (await userService.isBlockedEither(userId, peerId)) {
        throw forbidden('blocked', 'You can’t send messages to this user');
      }
      if (peer.privacy_messages === 'contacts' && !peer.is_bot) {
        const ok = await db.one(
          `SELECT (EXISTS (SELECT 1 FROM contacts WHERE owner_id = $2 AND contact_id = $1)
                   OR EXISTS (SELECT 1 FROM privacy_exceptions WHERE owner_id = $2 AND target_id = $1 AND setting = 'messages' AND allow)
                   OR EXISTS (SELECT 1 FROM messages WHERE chat_id = $3 AND sender_id = $2 AND type <> 'system'))
             AND NOT EXISTS (SELECT 1 FROM privacy_exceptions WHERE owner_id = $2 AND target_id = $1 AND setting = 'messages' AND NOT allow) AS ok`,
          [userId, peerId, chat.id],
        );
        if (!ok.ok) throw forbidden('privacy_messages', `${peer.first_name || 'This user'} only accepts messages from their contacts`);
      }
    }
  }
}

function cleanText(text) {
  return typeof text === 'string' ? text.replace(/\r\n?/g, '\n').trim() : '';
}

function parsePoll(raw) {
  if (!raw || typeof raw !== 'object') throw badRequest('invalid_poll', 'Poll details are required');
  const question = v.str(raw.question, { field: 'question', min: 1, max: 300, required: true });
  if (!Array.isArray(raw.options) || raw.options.length < 2 || raw.options.length > 10) {
    throw badRequest('invalid_poll', 'A poll needs 2 to 10 options');
  }
  const options = raw.options.map((o) => v.str(String(o), { field: 'option', min: 1, max: 100 }));
  if (new Set(options.map((o) => o.toLowerCase())).size !== options.length) {
    throw badRequest('invalid_poll', 'Poll options must be different');
  }
  const quiz = raw.quiz === true;
  const poll = {
    question,
    options,
    anonymous: raw.anonymous !== false,
    multiple: !quiz && raw.multiple === true,
    quiz,
    correct_option: null,
    explanation: '',
    close_in_sec: null,
  };
  // optional deadline: the poll closes by itself (5 minutes … 30 days)
  if (raw.close_in_sec !== undefined && raw.close_in_sec !== null) {
    const secs = Number(raw.close_in_sec);
    if (!Number.isInteger(secs) || secs < 300 || secs > 30 * 24 * 3600) throw badRequest('invalid_poll', 'A poll can run from 5 minutes to 30 days');
    poll.close_in_sec = secs;
  }
  if (quiz) {
    const c = Number(raw.correct_option);
    if (!Number.isInteger(c) || c < 0 || c >= options.length) {
      throw badRequest('invalid_poll', 'Choose the correct answer for the quiz');
    }
    poll.correct_option = c;
    poll.explanation = v.str(raw.explanation, { field: 'explanation', max: 200 }) || '';
  }
  return poll;
}

/**
 * Validates a send request and returns what to insert (no side effects).
 * Shared by direct sends and scheduled posts.
 */
async function prepareMessage(userId, chat, body, internal = {}) {
  const type = v.oneOf(body.type || 'text', SEND_TYPES, 'type');
  const text = cleanText(body.text);
  const out = { type, text, mediaId: null, replyToId: null, poll: null, meta: null };
  if (body.view_once === true && !['image', 'video', 'voice'].includes(type)) {
    throw badRequest('invalid_input', 'Only photos, videos and voice messages can be view once');
  }
  if (type === 'poll') await settings.requireFeature('feature_polls', 'Polls');
  if (type === 'voice' || type === 'video_note') await settings.requireFeature('feature_voice_messages', 'Voice messages');
  if (type === 'location') await settings.requireFeature('feature_location', 'Location sharing');

  if (type === 'text') {
    if (!text) throw badRequest('empty_message', 'Message is empty');
    if (text.length > MAX_TEXT) throw badRequest('message_too_long', `Messages can be at most ${MAX_TEXT} characters`);
    if (body.effect !== undefined && body.effect !== null) {
      // full-screen animation played when the message arrives
      out.meta = { effect: v.oneOf(body.effect, EFFECTS, 'effect') };
    }
  } else if (type === 'poll') {
    if (chat.type === 'private' && !internal.botPoll) throw badRequest('invalid_poll', 'Polls can be sent in groups and channels');
    out.poll = parsePoll(body.poll);
    out.text = out.poll.question;
  } else if (type === 'sticker' && body.anim) {
    // Pebo, our free animated pack: drawn by the app, so no file is needed
    const PEBO = ['hi', 'love', 'laugh', 'cry', 'angry', 'cool', 'thumbsUp', 'party', 'sleep', 'think', 'wow', 'ok', 'kiss', 'facepalm', 'run', 'gift'];
    const pose = String(body.anim);
    if (!PEBO.includes(pose)) throw badRequest('invalid_sticker', 'Unknown sticker');
    out.meta = { sticker: { anim: pose, emoji: v.str(String(body.emoji || ''), { field: 'emoji', max: 8 }) || '🙂' } };
    out.text = '';
  } else if (type === 'sticker' && body.tavi) {
    // Tavi, our animated mascot: drawn by the app, so no file is needed
    const FREE = ['wave', 'love', 'sleep', 'think', 'laugh', 'thumbsUp', 'coffee'];
    const PLUS = ['celebrate', 'hideEyes', 'search', 'mail', 'sad', 'cool', 'angry', 'shocked', 'music'];
    const pose = String(body.tavi);
    if (![...FREE, ...PLUS].includes(pose)) throw badRequest('invalid_sticker', 'Unknown Tavi sticker');
    if (PLUS.includes(pose) && !(await require('./payment.service').limitsFor(userId)).exclusive_stickers) { // eslint-disable-line global-require
      throw forbidden('premium_required', 'This Tavi sticker is part of Hushavia Plus');
    }
    out.meta = { sticker: { tavi: pose, emoji: v.str(String(body.emoji || ''), { field: 'emoji', max: 8 }) || '🙂' } };
    out.text = '';
  } else if (type === 'sticker') {
    await settings.requireFeature('feature_stickers', 'Stickers');
    const st = await require('./sticker.service').stickerForSend(body.sticker_id, userId); // lazy: avoids circular import
    out.mediaId = st.media_id;
    out.meta = { sticker: { id: st.id, pack_id: st.pack_id, emoji: st.emoji, pack_title: st.pack_title } };
    out.text = '';
  } else if (type === 'signal') {
    // trade signal card; the text under it is an optional note
    out.meta = { signal: require('./signal.service').parse(body.signal) }; // eslint-disable-line global-require
    if (text.length > MAX_CAPTION) throw badRequest('message_too_long', `At most ${MAX_CAPTION} characters`);
  } else if (type === 'crypto') {
    out.meta = await require('./wallet.service').cardMeta(body); // eslint-disable-line global-require
    out.text = '';
  } else if (type === 'gift' || type === 'giveaway') {
    // only the coins service posts these (after the coins really moved) — an app can't make one up
    if (!internal.meta || !internal.meta[type]) throw badRequest('invalid_input', 'This kind of message can’t be sent directly');
    if (body.schedule_at) throw badRequest('invalid_input', 'This can’t be scheduled');
    out.meta = internal.meta;
    out.text = '';
  } else if (type === 'contact') {
    const c = body.contact || {};
    const name = v.str(c.name, { field: 'name', min: 1, max: 64, required: true });
    const phone = c.phone ? v.tryNormalizePhone(String(c.phone)) : null;
    let email = null;
    if (c.email) {
      try {
        email = v.normalizeEmail(String(c.email));
      } catch (_) {
        email = null;
      }
    }
    if (!phone && !email && !c.user_id) throw badRequest('invalid_contact', 'A contact needs a phone number, an email or a Hushavia account');
    // link it to a Hushavia account when we can (only phone numbers people allow to be found)
    let userIdForCard = null;
    if (c.user_id) {
      const u = await db.one(`SELECT id FROM users WHERE id = $1 AND status = 'active'`, [v.id(c.user_id, 'user_id')]);
      userIdForCard = u ? u.id : null;
    } else if (phone) {
      const u = await db.one(`SELECT id FROM users WHERE phone = $1 AND status = 'active' AND privacy_phone <> 'nobody'`, [phone]);
      userIdForCard = u ? u.id : null;
    }
    out.meta = { contact: { name, phone, email, user_id: userIdForCard } };
    out.text = name;
  } else if (type === 'gif') {
    await settings.requireFeature('feature_gifs', 'GIFs');
    out.meta = { gif: require('./sticker.service').validateGif(body.gif) };
    if (text.length > MAX_CAPTION) throw badRequest('caption_too_long', `Captions can be at most ${MAX_CAPTION} characters`);
  } else if (type === 'location') {
    const loc = body.location || {};
    const lat = Number(loc.lat);
    const lng = Number(loc.lng);
    if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) {
      throw badRequest('invalid_location', 'Invalid location');
    }
    const title = v.str(loc.title, { field: 'title', max: 120 }) || '';
    out.meta = { location: { lat: Math.round(lat * 1e6) / 1e6, lng: Math.round(lng * 1e6) / 1e6, title } };
    out.text = title;
    if (loc.live_minutes !== undefined && loc.live_minutes !== null) {
      await settings.requireFeature('feature_live_location', 'Live location');
      const minutes = Number(loc.live_minutes);
      if (![15, 60, 480].includes(minutes)) throw badRequest('invalid_location', 'Live location lasts 15 minutes, 1 hour or 8 hours');
      const now = new Date();
      out.meta.live = { until: new Date(now.getTime() + minutes * 60000).toISOString(), updated_at: now.toISOString() };
    }
  } else {
    if (text.length > MAX_CAPTION) throw badRequest('caption_too_long', `Captions can be at most ${MAX_CAPTION} characters`);
    // internal.anyMedia: server code (official bots) re-sending a picture someone gave them
    const media = internal.anyMedia
      ? await db.one('SELECT * FROM media WHERE id = $1', [v.id(body.media_id, 'media_id')])
      : await db.one('SELECT * FROM media WHERE id = $1 AND uploader_id = $2', [v.id(body.media_id, 'media_id'), userId]);
    if (!media) throw notFound('media_not_found', 'Upload the file first');
    if (!MEDIA_KINDS_FOR_TYPE[type].includes(media.kind)) throw badRequest('invalid_media', `This file can't be sent as ${type}`);
    if (type === 'video_note') {
      if (text) throw badRequest('invalid_input', 'Video messages have no caption');
      if (media.duration_sec && media.duration_sec > 60) throw badRequest('video_note_too_long', 'Video messages can be up to 60 seconds');
    }
    out.mediaId = media.id;
    if (type === 'voice' && Array.isArray(body.waveform)) {
      // loudness bars recorded on the phone (0–31 each), drawn by the voice player
      const wave = body.waveform.slice(0, 100).map((x) => Math.max(0, Math.min(31, Math.round(Number(x) || 0))));
      if (wave.length >= 8) out.meta = { waveform: wave };
    }
    if (body.view_once === true) {
      // view once: the other side can open it a single time; it can't be forwarded or saved
      if (chat.type === 'channel') throw badRequest('invalid_input', 'View once is not available in channels');
      out.meta = { ...(out.meta || {}), view_once: true };
    }
  }

  out.threadId = null;
  out.topicId = null;
  out.albumId = null;
  if (body.album_id !== undefined && body.album_id !== null && body.album_id !== '') {
    if (!['image', 'video'].includes(type)) throw badRequest('invalid_input', 'Only photos and videos can be grouped in an album');
    const a = String(body.album_id);
    if (!/^[A-Za-z0-9-]{8,36}$/.test(a)) throw badRequest('invalid_input', 'Invalid album_id');
    out.albumId = a;
  }
  if (body.thread_id) {
    if (chat.type !== 'channel') throw badRequest('invalid_input', 'Comments are only for channel posts');
    if (type === 'poll') throw badRequest('invalid_input', 'Polls can’t be sent as comments');
    const root = await db.one(
      `SELECT id FROM messages WHERE id = $1 AND chat_id = $2 AND thread_id IS NULL AND deleted_at IS NULL AND type <> 'system'`,
      [v.id(body.thread_id, 'thread_id'), chat.id],
    );
    if (!root) throw notFound('post_not_found', 'This post no longer exists');
    out.threadId = root.id;
  }
  if (chat.is_forum && body.topic_id) {
    const t = await db.one('SELECT id, is_closed FROM chat_topics WHERE id = $1 AND chat_id = $2', [v.id(body.topic_id, 'topic_id'), chat.id]);
    if (!t) throw notFound('topic_not_found', 'Topic not found');
    if (t.is_closed && !chatService.ADMIN_ROLES.includes(chat.my_role)) throw forbidden('topic_closed', 'This topic is closed');
    out.topicId = t.id;
  }

  if (body.reply_to_id) {
    const r = await db.one('SELECT id FROM messages WHERE id = $1 AND chat_id = $2 AND deleted_at IS NULL', [
      v.id(body.reply_to_id, 'reply_to_id'),
      chat.id,
    ]);
    if (!r) throw notFound('reply_not_found', 'The message you are replying to no longer exists');
    out.replyToId = r.id;
  }
  return out;
}

/** Low-level insert used by send / forward / system messages. Emits message:new. */
async function insertMessage({
  chatId,
  senderId = null,
  type,
  text = '',
  mediaId = null,
  replyToId = null,
  clientId = null,
  fwdUserId = null,
  fwdName = null,
  meta = null,
  poll = null,
  silent = false,
  mentionCandidates = null,
  threadId = null,
  topicId = null,
  replyMarkup = null,
  viaBotId = null,
  albumId = null,
  savedSourceChat = null,
  savedSourceTitle = null,
  forwardSourceId = null,
  delivery = null,
  batch = null,
}) {
  let row;
  try {
    const write = async (c) => {
      if (delivery) await delivery.lock(c);
      const r = await c.query(
        `INSERT INTO messages (chat_id, sender_id, type, text, media_id, reply_to_id, client_id,
                               forwarded_from_user_id, forwarded_from_name, meta, silent, thread_id, topic_id, reply_markup, via_bot_id, album_id, expires_at,
                               forward_source_id, saved_source_chat, saved_source_title)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16,
                 CASE WHEN $17 THEN (SELECT CASE WHEN disappear_after_sec > 0 THEN now() + make_interval(secs => disappear_after_sec) END FROM chats WHERE id = $1) END,
                 $18, $19, $20)
         RETURNING *`,
        [chatId, senderId, type, text, mediaId, replyToId, clientId, fwdUserId, fwdName, meta ? JSON.stringify(meta) : null, !!silent,
          threadId, topicId, replyMarkup ? JSON.stringify(replyMarkup) : null, viaBotId, albumId, type !== 'system', forwardSourceId, savedSourceChat, savedSourceTitle],
      );
      const m = r.rows[0];
      if (mentionCandidates && senderId) {
        // @username mentions of chat members + the author of the replied-to message
        const usernames = [...new Set(mentionCandidates.usernames)];
        const found = usernames.length
          ? await c.query(
            `SELECT u.id FROM users u JOIN chat_members cm ON cm.chat_id = $1 AND cm.user_id = u.id
               WHERE lower(u.username) = ANY($2::text[]) AND u.id <> $3`,
            [chatId, usernames, senderId],
          )
          : { rows: [] };
        const ids = new Set(found.rows.map((x) => x.id));
        if (mentionCandidates.replyAuthor && mentionCandidates.replyAuthor !== senderId) ids.add(mentionCandidates.replyAuthor);
        if (mentionCandidates.all) {
          // @all from an admin: everyone in the group (notified even when muted)
          const all = await c.query('SELECT user_id FROM chat_members WHERE chat_id = $1 AND user_id <> $2 LIMIT 5000', [chatId, senderId]);
          for (const x of all.rows) ids.add(x.user_id);
        }
        for (const uid of ids) {
          await c.query(
            'INSERT INTO message_mentions (message_id, user_id, chat_id) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING',
            [m.id, uid, chatId],
          );
        }
      }
      if (poll) {
        const p = await c.query(
          `INSERT INTO polls (message_id, question, is_anonymous, multiple, is_quiz, correct_option, explanation, close_at)
           VALUES ($1, $2, $3, $4, $5, $6, $7, CASE WHEN $8::int IS NULL THEN NULL ELSE now() + make_interval(secs => $8::int) END) RETURNING id`,
          [m.id, poll.question, poll.anonymous, poll.multiple, poll.quiz, poll.correct_option, poll.explanation, poll.close_in_sec],
        );
        for (let i = 0; i < poll.options.length; i += 1) {
          await c.query('INSERT INTO poll_options (poll_id, idx, text) VALUES ($1, $2, $3)', [p.rows[0].id, i, poll.options[i]]);
        }
      }
      if (!threadId) {
        await c.query('UPDATE chats SET last_message_id = $2, last_message_at = $3, updated_at = now() WHERE id = $1', [
          chatId,
          m.id,
          m.created_at,
        ]);
      }
      if (topicId) await c.query('UPDATE chat_topics SET last_message_at = $2 WHERE id = $1', [topicId, m.created_at]);
      await c.query('UPDATE chat_members SET is_hidden = FALSE WHERE chat_id = $1 AND is_hidden', [chatId]);
      if (senderId) {
        // replying to a message request accepts it
        await c.query('UPDATE chat_members SET is_request = FALSE WHERE chat_id = $1 AND user_id = $2 AND is_request', [chatId, senderId]);
        await c.query(
          `UPDATE chat_members SET last_read_message_id = GREATEST(last_read_message_id, $3),
             last_delivered_message_id = GREATEST(last_delivered_message_id, $3)
           WHERE chat_id = $1 AND user_id = $2`,
          [chatId, senderId, m.id],
        );
      }
      if (delivery) await delivery.finish(c, m.id);
      return m;
    };
    row = batch ? await write(batch.client) : await db.tx(write);
  } catch (err) {
    if (!batch && !delivery && err.code === '23505' && clientId && senderId) {
      // Same client_id sent twice (retry after a flaky connection) → return the original.
      const existing = await db.one('SELECT * FROM messages WHERE sender_id = $1 AND client_id = $2', [senderId, clientId]);
      if (existing) return (await serializeRows(BROADCAST_VIEWER, [existing]))[0];
    }
    throw err;
  }
  if (batch) {
    batch.publish.push(() => broadcastInserted(row, { chatId, senderId, type, replyToId, meta, text }));
    return row;
  }
  return broadcastInserted(row, { chatId, senderId, type, replyToId, meta, text });
}

async function broadcastInserted(row, { chatId, senderId, type, replyToId, meta, text }) {
  const [message] = await serializeRows(BROADCAST_VIEWER, [row]);
  const memberIds = await chatService.memberIds(chatId);
  bus.emit('message:new', { chatId, message, memberIds, senderId });
  if (type === 'crypto' && replyToId) {
    // paying an invoice / request: the request card turns into "Paid"
    const paid = await require('./wallet.service').linkPayment(chatId, senderId, replyToId, meta).catch(() => null); // eslint-disable-line global-require
    if (paid) {
      const [updated] = await serializeRows(BROADCAST_VIEWER, [paid]);
      bus.emit('message:edited', { chatId, message: updated, memberIds });
    }
  }
  if (text && /https?:\/\//i.test(text) && type !== 'system') {
    // fetch the link preview in the background, then tell everyone the message changed
    setImmediate(() => require('./link.service').enrichMessage(row.id, text, async () => {
      const fresh = await db.one('SELECT * FROM messages WHERE id = $1', [row.id]);
      if (!fresh) return;
      const [updated] = await serializeRows(BROADCAST_VIEWER, [fresh]);
      bus.emit('message:edited', { chatId, message: updated, memberIds: await chatService.memberIds(chatId) });
    }));
  }
  return message;
}

/** Deletes messages whose disappearing timer ran out (called every minute by the server). */
async function sweepExpired() {
  const rows = await db.many(
    `UPDATE messages SET deleted_at = now(), text = '', media_id = NULL, meta = NULL, link_preview = NULL
     WHERE id IN (SELECT id FROM messages WHERE expires_at <= now() AND deleted_at IS NULL ORDER BY expires_at LIMIT 2000)
     RETURNING id, chat_id`,
  );
  const byChat = new Map();
  for (const r of rows) {
    if (!byChat.has(r.chat_id)) byChat.set(r.chat_id, []);
    byChat.get(r.chat_id).push(r.id);
  }
  for (const [chatId, ids] of byChat) {
    bus.emit('message:deleted', { chatId, messageIds: ids, userIds: await chatService.memberIds(chatId) });
  }
  return rows.length;
}

/** Everyone sharing a live location in this chat right now (newest per person) — for the group map. */
async function liveLocations(userId, chatIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const rows = await db.many(
    `SELECT DISTINCT ON (m.sender_id) m.* FROM messages m
     WHERE m.chat_id = $1 AND m.type = 'location' AND m.deleted_at IS NULL AND m.id > $2
       AND m.meta ? 'live' AND COALESCE((m.meta->'live'->>'stopped')::boolean, FALSE) = FALSE
       AND (m.meta->'live'->>'until')::timestamptz > now()
     ORDER BY m.sender_id, m.id DESC`,
    [chat.id, chat.cleared_before_id || 0],
  );
  return { locations: await serializeRows(userId, rows) };
}

/** Live location: the sender's phone posts new coordinates (or stop) until the time runs out. */
async function updateLiveLocation(userId, messageIdRaw, body = {}) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m || m.type !== 'location' || !m.meta || !m.meta.live) throw notFound('message_not_found', 'Live location not found');
  if (m.sender_id !== userId) throw forbidden('not_allowed', 'Only the sender can update a live location');
  const meta = { ...m.meta, live: { ...m.meta.live } };
  const now = new Date();
  if (new Date(meta.live.until) <= now) return { ok: true, ended: true };
  rateLimit.enforce(`live:${m.id}`, 20, 60 * 1000, 'Too many updates');
  if (body.stop === true) {
    meta.live.until = now.toISOString();
    meta.live.stopped = true;
  } else {
    const lat = Number(body.lat);
    const lng = Number(body.lng);
    if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) throw badRequest('invalid_location', 'Invalid location');
    meta.location = { ...meta.location, lat: Math.round(lat * 1e6) / 1e6, lng: Math.round(lng * 1e6) / 1e6 };
    if (Number.isFinite(Number(body.accuracy))) meta.live.accuracy = Math.min(5000, Math.round(Number(body.accuracy)));
    if (Number.isFinite(Number(body.heading))) meta.live.heading = Math.round(Number(body.heading)) % 360;
  }
  meta.live.updated_at = now.toISOString();
  const row = await db.one('UPDATE messages SET meta = $2 WHERE id = $1 RETURNING *', [m.id, JSON.stringify(meta)]);
  const [message] = await serializeRows(BROADCAST_VIEWER, [row]);
  bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chatService.memberIds(m.chat_id) });
  return { ok: true, until: meta.live.until };
}

async function createSystemMessage(chatId, actorId, meta) {
  return insertMessage({ chatId, senderId: actorId, type: 'system', meta });
}

/** Call log entry in a private chat (sent "from" the caller; silent — calls have their own notifications). */
async function createCallMessage(chatId, callerId, meta) {
  return insertMessage({ chatId, senderId: callerId, type: 'call', meta, silent: true });
}

/**
 * Sends a message, or schedules it when body.schedule_at is given (returns { scheduled }).
 * internal: { meta, skipRateLimit } — only set by server code, never from request bodies.
 */
const LINK_RE = /https?:\/\/|www\.|\b[a-z0-9-]+\.(com|net|org|io|pk|me|ly|gg|app|xyz|info)\b/i;
const PERM_LABELS = { media: 'photos, videos and files', links: 'links', polls: 'polls', stickers: 'stickers and GIFs', voice: 'voice and video messages' };

function permOf(prepared) {
  if (['image', 'video', 'file'].includes(prepared.type)) return 'media';
  if (['voice', 'video_note'].includes(prepared.type)) return 'voice';
  if (['sticker', 'gif'].includes(prepared.type)) return 'stickers';
  if (prepared.type === 'poll') return 'polls';
  return null;
}

/** Group protection for ordinary members: human check, permissions, link block, banned words, flood. */
async function assertGroupRules(userId, chat, prepared) {
  if (chat.type !== 'group' || chatService.ADMIN_ROLES.includes(chat.my_role)) return;
  if (chat.my_captcha_until) throw forbidden('verify_first', 'Tap “I’m not a robot” in the group first');
  const perms = chat.member_perms || {};
  // limits an admin or a bot set for this one member (until a time, or until lifted)
  const own = chat.my_limits && (!chat.my_limits_until || new Date(chat.my_limits_until) > new Date()) ? chat.my_limits : {};
  const text = String(prepared.text || '');
  const kind = permOf(prepared);
  if (kind && perms[kind] === false) throw forbidden('no_permission', `Members can’t send ${PERM_LABELS[kind]} in this group`);
  if (kind && own[kind] === false) throw forbidden('no_permission', `An admin stopped you from sending ${PERM_LABELS[kind]} in this group`);
  if ((perms.links === false || chat.anti_links) && LINK_RE.test(text)) throw forbidden('no_links', 'Links aren’t allowed in this group');
  if (own.links === false && LINK_RE.test(text)) throw forbidden('no_links', 'An admin stopped you from sending links in this group');
  const words = Array.isArray(chat.banned_words) ? chat.banned_words : [];
  if (words.length && text) {
    const low = text.toLowerCase();
    if (words.some((w) => w && low.includes(String(w).toLowerCase()))) {
      throw forbidden('banned_word', 'Your message contains a word that isn’t allowed in this group');
    }
  }
  if (chat.anti_mentions && (text.match(/@[A-Za-z0-9_]{3,}/g) || []).length > 5) {
    throw forbidden('mentions', 'Too many @mentions in one message');
  }
  if (chat.anti_flood) {
    if (!rateLimit.hit(`flood:${chat.id}:${userId}`, 5, 10 * 1000).allowed) {
      throw forbidden('flood', 'Slow down — you are sending too fast in this group');
    }
    if (text) {
      const same = await db.one(
        `SELECT count(*)::int AS n FROM (SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 AND deleted_at IS NULL ORDER BY id DESC LIMIT 3) x WHERE x.text = $3`,
        [chat.id, userId, text],
      );
      if (same.n >= 2) throw forbidden('flood', 'Please don’t send the same message again and again');
    }
  }
}

const GUARD_RULES = ['no_links', 'banned_word', 'flood', 'no_forwards', 'mentions'];

/**
 * Group Guard: runs the group's rules; a broken rule is written to the admin log and counts as a
 * warning — with a penalty set, the 3rd warning in 24 h mutes the member for a day or removes them.
 */
async function guarded(userId, chat, check) {
  try {
    await check();
  } catch (err) {
    if (chat.type !== 'group' || !GUARD_RULES.includes(err.code)) throw err;
    await chatService.logEvent(chat.id, null, 'guard_blocked', userId, { rule: err.code });
    const penalty = chat.guard_penalty || 'none';
    if (penalty === 'none') throw err;
    const { n } = await db.one(
      `SELECT count(*)::int AS n FROM chat_events
       WHERE chat_id = $1 AND target_id = $2 AND action = 'guard_blocked' AND created_at > now() - interval '24 hours'
         AND created_at > COALESCE((SELECT max(created_at) FROM chat_events
           WHERE chat_id = $1 AND target_id = $2 AND action IN ('guard_muted', 'guard_removed')), 'epoch')`,
      [chat.id, userId],
    );
    if (n < 3) {
      err.message = `${err.message} (warning ${n} of 3)`;
      throw err;
    }
    if (penalty === 'mute') {
      await db.query("UPDATE chat_members SET restricted_until = now() + interval '1 day' WHERE chat_id = $1 AND user_id = $2", [chat.id, userId]);
      await chatService.logEvent(chat.id, null, 'guard_muted', userId, { rule: err.code });
      bus.emit('chat:updated', { chatId: chat.id, memberIds: [userId] });
      err.message = `${err.message}. After 3 warnings you are muted in this group for 24 hours`;
    } else {
      await chatService.logEvent(chat.id, null, 'guard_removed', userId, { rule: err.code });
      await createSystemMessage(chat.id, null, { event: 'guard_removed', user_id: userId });
      await chatService.removeUserFromGroup(chat.id, userId, { reason: 'guard' });
      await chatService.ban(chat.id, userId, null, 'guard');
      await require('./notice.service').notify(userId, 'group', `Removed from ${chat.title}`, // eslint-disable-line global-require
        `Group Guard removed you from “${chat.title}” after 3 warnings for breaking the group’s rules.`).catch(() => {});
      err.message = `${err.message}. After 3 warnings you were removed from the group`;
    }
    throw err;
  }
}

/** Voice and round video messages in private chats: only from the people the receiver allows. */
async function assertCanSendVoice(userId, chat) {
  if (chat.type !== 'private') return;
  const peerId = await chatService.privatePeerId(chat.id, userId);
  if (!peerId || peerId === userId) return;
  const peer = await db.one('SELECT id, first_name, privacy_voice FROM users WHERE id = $1', [peerId]);
  if (!peer || !peer.privacy_voice || peer.privacy_voice === 'everyone') {
    const deny = await db.one("SELECT 1 FROM privacy_exceptions WHERE owner_id = $1 AND target_id = $2 AND setting = 'voice' AND NOT allow", [peerId, userId]);
    if (!deny) return;
  } else {
    const rel = await userService.relations(userId, [peerId]);
    if (userService.allowedFor(rel, peerId, 'voice', peer.privacy_voice)) return;
  }
  throw forbidden('privacy_voice', `${(peer && peer.first_name) || 'This user'} doesn’t accept voice and video messages from you`);
}

/**
 * How many messages a bot may put into one conversation a minute (forwards and copies count each
 * message) — so a bot, or a stolen bot key, can't flood a chat however many calls it makes.
 */
const BOT_PER_CHAT_MINUTE = { private: 30, group: 20, channel: 20 };
function botPace(sender, chat, n = 1) {
  if (!sender || !sender.is_bot) return;
  rateLimit.enforceMany(`botchat:${sender.id}:${chat.id}`, n, BOT_PER_CHAT_MINUTE[chat.type] || 20, 60 * 1000,
    'Too many messages in this chat — the bot can send more in a minute');
}

async function sendMessage(userId, chatIdRaw, body = {}, internal = {}) {
  if (!internal.skipRateLimit) rateLimit.enforce(`msg:${userId}`, 30, 10 * 1000, 'You are sending messages too fast');
  const chat = await chatService.requireMember(chatIdRaw, userId);
  await assertCanSend(userId, chat, { comment: !!body.thread_id });
  if (body.type === 'voice' || body.type === 'video_note') await assertCanSendVoice(userId, chat);
  const sender = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  if (!internal.delivery && !internal.skipRateLimit) botPace(sender, chat);
  if (chat.slow_mode_sec > 0 && chat.type === 'group' && !chatService.ADMIN_ROLES.includes(chat.my_role) && !body.schedule_at) {
    const last = await db.one(
      `SELECT created_at FROM messages WHERE chat_id = $1 AND sender_id = $2 AND type <> 'system' ORDER BY id DESC LIMIT 1`,
      [chat.id, userId],
    );
    if (last) {
      const wait = Math.ceil(chat.slow_mode_sec - (Date.now() - new Date(last.created_at).getTime()) / 1000);
      if (wait > 0) throw forbidden('slow_mode', `Slow mode is on. You can send another message in ${wait} s`, { retry_after: wait });
    }
  }

  if (internal.botMedia && chat.type === 'channel' && !chatService.hasRight(chat, 'post_messages')) {
    throw forbidden('no_right', 'Bot needs permission to publish');
  }
  const clientId = !internal.delivery && body.client_id ? v.str(String(body.client_id), { field: 'client_id', max: 64 }) : null;
  if (clientId) {
    const existing = await db.one('SELECT * FROM messages WHERE sender_id = $1 AND client_id = $2', [userId, clientId]);
    if (existing) return (await serializeRows(userId, [existing]))[0];
  }

  const prepared = await prepareMessage(userId, chat, body, internal);

  if (chat.type === 'channel' && !prepared.threadId && (body.schedule_at || internal.scheduled) && !chatService.hasRight(chat, 'post_messages')) {
    throw forbidden('no_right', 'Your posts need an admin’s approval — send it now and it will wait for review');
  }
  // channel posts by admins who may not publish (or saved as a draft) wait for approval
  if (chat.type === 'channel' && !prepared.threadId && !internal.skipQueue && !body.schedule_at
      && (body.as_draft === true || !chatService.hasRight(chat, 'post_messages'))) {
    const q = await db.one(
      `INSERT INTO post_queue (chat_id, author_id, body, preview, reply_markup, any_media)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
      [chat.id, userId, { ...body, client_id: undefined, as_draft: undefined },
        draftPreview(prepared), internal.replyMarkup ? JSON.stringify(internal.replyMarkup) : null, internal.anyMedia === true],
    );
    await chatService.emitUpdated(chat.id);
    return { queued: { id: q.id } };
  }

  await guarded(userId, chat, () => assertGroupRules(userId, chat, prepared));

  // groups can keep links and media away from brand-new members for 24 h
  if (chat.type === 'group' && chat.new_member_limits && chat.my_role === 'member' && chat.my_joined_at
      && Date.now() - new Date(chat.my_joined_at).getTime() < 24 * 3600 * 1000
      && (prepared.type !== 'text' || /https?:\/\/|www\./i.test(prepared.text))) {
    throw forbidden('new_member_limits', 'New members can send links, photos and files after 24 hours in this group');
  }

  // private reply: quote a group message in a private chat
  if (body.quote_message_id && prepared.type === 'text') {
    const { m: q, chat: qc } = await getVisibleMessage(userId, body.quote_message_id);
    if (!chatService.isMulti(qc) || qc.protected_content) throw badRequest('invalid_input', 'This message can’t be quoted');
    const qs = q.sender_id ? await db.one('SELECT * FROM users WHERE id = $1', [q.sender_id]) : null;
    prepared.meta = {
      ...(prepared.meta || {}),
      quote: { chat_id: qc.id, chat_title: qc.title, message_id: q.id, type: q.type, sender_name: qs ? userService.displayName(qs) : '', text: cut(q.text, 200) },
    };
  }
  const texts = [prepared.text, ...(prepared.poll ? prepared.poll.options : [])];
  // a limited account can still talk to the official helper bots (account status, support)
  let checked = sender;
  if (chat.type === 'private' && sender.restricted_until) {
    const peer = await chatService.privatePeerId(chat.id, userId);
    if (require('./sysbots.service').which(peer)) checked = { ...sender, restricted_until: null }; // eslint-disable-line global-require
  }
  const flags = await moderation.checkOutgoing(checked, texts);

  if (body.schedule_at) return { scheduled: await schedule(userId, chat, body, internal) };

  let mentionCandidates = null;
  if (chat.type === 'group') {
    const usernames = [];
    for (const match of prepared.text.matchAll(MENTION_RE)) usernames.push(match[2].toLowerCase());
    let replyAuthor = null;
    if (prepared.replyToId) {
      const r = await db.one('SELECT sender_id FROM messages WHERE id = $1', [prepared.replyToId]);
      replyAuthor = r && r.sender_id;
    }
    const all = /(^|\s)@all\b/i.test(prepared.text) && chatService.ADMIN_ROLES.includes(chat.my_role);
    if (usernames.length || replyAuthor || all) mentionCandidates = { usernames: usernames.slice(0, 50), replyAuthor, all };
  }

  if (internal.replace) {
    const old = internal.replace;
    const row = await db.one(`UPDATE messages SET type=$4, media_id=$5, text=$6, meta=$7, reply_markup=$8,
      edited_at=now(), link_preview=NULL WHERE id=$1 AND chat_id=$2 AND sender_id=$3 AND deleted_at IS NULL RETURNING *`,
      [old.id, chat.id, userId, prepared.type, prepared.mediaId, prepared.text, internal.meta || null, internal.replyMarkup || null]);
    if (!row) throw notFound('message_not_found', 'Message no longer available');
    const [updated] = await serializeRows(BROADCAST_VIEWER, [row]);
    moderation.afterSend(sender, updated, flags).catch(err => console.error('moderation error', err));
    return row;
  }
  const args = {
    chatId: chat.id,
    senderId: userId,
    type: prepared.type,
    text: prepared.text,
    mediaId: prepared.mediaId,
    replyToId: prepared.replyToId,
    clientId,
    poll: prepared.poll,
    meta: internal.meta || prepared.meta || null,
    silent: body.silent === true,
    mentionCandidates,
    threadId: prepared.threadId,
    topicId: prepared.topicId,
    albumId: prepared.albumId,
    replyMarkup: internal.replyMarkup || null,
    viaBotId: internal.viaBotId || null,
    delivery: internal.delivery || null,
  };
  if (internal.collect) {
    internal.collect.push({ args, sender, flags, chat });
    return null;
  }
  const message = await insertMessage(args);
  afterMessage(sender, message, flags, chat);
  return message;
}

function afterMessage(sender, message, flags, chat) {
  moderation.afterSend(sender, message, flags).catch((err) => console.error('moderation error', err)); // eslint-disable-line no-console
  if (chat.type === 'channel' && chat.linked_chat_id && !message.thread_id) {
    copyToDiscussion(chat, message).catch((err) => console.error('discussion copy failed', err)); // eslint-disable-line no-console
  }
  return message;
}

/** A new channel post also appears in the linked discussion group, so people can talk about it there. */
async function copyToDiscussion(chat, message) {
  const row = await db.one('SELECT * FROM messages WHERE id = $1', [message.id]);
  if (!row || ['poll', 'system', 'call'].includes(row.type)) return;
  const group = await db.one(`SELECT id FROM chats WHERE id = $1 AND type = 'group'`, [chat.linked_chat_id]);
  if (!group) return;
  await insertMessage({
    chatId: group.id,
    senderId: row.sender_id,
    type: row.type,
    text: row.text,
    mediaId: row.media_id,
    fwdName: chat.title,
    meta: { ...(row.meta || {}), channel_post: { chat_id: chat.id, message_id: row.id } },
  });
}

async function forwardMessages(userId, body = {}, { copy = false, collectIds = false, topicId = null } = {}) {
  const from = await chatService.requireMember(body.from_chat_id, userId);
  if (from.protected_content && !chatService.ADMIN_ROLES.includes(from.my_role)) {
    throw forbidden('protected_content', 'Forwarding is turned off in this chat');
  }
  const ids = v.idList(body.message_ids, 'message_ids', 100);
  const targets = v.idList(body.to_chat_ids, 'to_chat_ids', 10);
  if (!ids.length || !targets.length) throw badRequest('invalid_input', 'Nothing to forward');
  rateLimit.enforce(`fwd:${userId}`, 20, 60 * 1000, 'You are forwarding too fast');
  const forwarder = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  moderation.assertNotRestricted(forwarder);

  const rows = await db.many(
    `SELECT m.* FROM messages m
     WHERE m.chat_id = $1 AND m.id = ANY($2::bigint[]) AND m.id > $3 AND m.type NOT IN ('system', 'poll', 'call', 'gift', 'giveaway')
       AND NOT COALESCE((m.meta->>'view_once')::boolean, FALSE)
       AND (m.meta->'paid' IS NULL OR m.sender_id = $4) -- paid photos and videos stay with the post that sells them
       AND NOT EXISTS (SELECT 1 FROM media proof WHERE proof.id = m.media_id AND proof.verification_proof)
       AND NOT COALESCE((m.meta->>'security_notice')::boolean, FALSE)
       AND NOT EXISTS (SELECT 1 FROM users u WHERE u.id = m.sender_id AND u.is_bot AND lower(u.username) = 'hushaviacodes')
       AND ${VISIBLE_SQL.replace(/\$USER/g, '$4')}
     ORDER BY m.id`,
    [from.id, ids, from.cleared_before_id, userId],
  );
  if (!rows.length) throw notFound('message_not_found', 'Messages not found');
  const senders = await db.many('SELECT * FROM users WHERE id = ANY($1::bigint[])', [
    rows.map((r) => r.sender_id).filter(Boolean),
  ]);
  const senderMap = new Map(senders.map((u) => [u.id, u]));

  const targetChats = [];
  for (const t of targets) {
    const chat = await chatService.requireMember(t, userId);
    await assertCanSend(userId, chat);
    if (chat.type === 'channel' && !chatService.hasRight(chat, 'post_messages')) {
      throw forbidden('no_right', 'You need the “publish posts” right to forward into this channel');
    }
    if (chat.type === 'group' && chat.new_member_limits && chat.my_role === 'member' && chat.my_joined_at
        && Date.now() - new Date(chat.my_joined_at).getTime() < 24 * 3600 * 1000) {
      throw forbidden('new_member_limits', 'New members can forward messages here after 24 hours');
    }
    botPace(forwarder, chat, rows.length);
    // the group's rules apply to forwarded messages too (links, banned words, media…)
    if (chat.type === 'group' && !chatService.ADMIN_ROLES.includes(chat.my_role)) {
      if (chat.slow_mode_sec > 0) {
        const last = await db.one(`SELECT created_at FROM messages WHERE chat_id = $1 AND sender_id = $2 AND type <> 'system' ORDER BY id DESC LIMIT 1`, [chat.id, userId]);
        const wait = last ? Math.ceil(chat.slow_mode_sec - (Date.now() - new Date(last.created_at).getTime()) / 1000) : 0;
        if (wait > 0 || rows.length > 1) throw forbidden('slow_mode', wait > 0 ? `Slow mode is on. You can send another message in ${wait} s` : 'Slow mode is on: forward one message at a time', { retry_after: Math.max(wait, 0) });
      }
      await guarded(userId, chat, async () => {
        if (chat.anti_forward) throw forbidden('no_forwards', 'Forwarded messages aren’t allowed in this group');
        for (const r of rows) await assertGroupRules(userId, chat, { type: r.type, text: r.text || '' });
      });
    }
    targetChats.push(chat);
  }
  // "Forwarded messages" privacy: people can hide the link to their account
  const origIds = [...new Set(rows.map((r) => r.forwarded_from_user_id || r.sender_id).filter(Boolean))];
  const origUsers = await db.many('SELECT id, privacy_forwards FROM users WHERE id = ANY($1::bigint[])', [origIds]);
  const fwdRel = await userService.relations(userId, origIds);
  const fwdLink = new Map(origUsers.map((u) => [u.id, u.id === userId || userService.allowedFor(fwdRel, u.id, 'forwards', u.privacy_forwards || 'everyone')]));
  let privateSourceTitle = 'My notes';
  if (from.type === 'private' && targetChats.some(chat => chat.private_key === userId + ':' + userId)) {
    const peer = await db.one('SELECT u.* FROM chat_members cm JOIN users u ON u.id = cm.user_id WHERE cm.chat_id = $1 AND u.id <> $2 LIMIT 1', [from.id, userId]);
    if (peer) privateSourceTitle = userService.displayName(peer);
  }
  const delivered = [];
  for (const chat of targetChats) {
    for (const r of rows) {
      // Forwarded channel posts show the channel's name, not the admin who posted.
      const fromName = from.type === 'channel' ? from.title : userService.displayName(senderMap.get(r.sender_id));
      const sent = await insertMessage({
        topicId,
        chatId: chat.id,
        senderId: userId,
        type: r.type,
        text: r.text,
        mediaId: r.media_id,
        fwdUserId: copy || from.type === 'channel' ? null : fwdLink.get(r.forwarded_from_user_id || r.sender_id) ? r.forwarded_from_user_id || r.sender_id : null,
        fwdName: copy ? null : r.forwarded_from_name || fromName,
        meta: forwardMeta(r), // voice keeps its waveform, stickers their pack / Tavi pose, GIFs their link…
        savedSourceChat: chat.private_key === userId + ':' + userId ? from.id : null,
        savedSourceTitle: chat.private_key === userId + ':' + userId ? (from.title || privateSourceTitle) : null,
        forwardSourceId: copy ? null : r.forward_source_id || r.id,
        replyMarkup: linkButtonsOnly(r.reply_markup), // link buttons keep working anywhere (bot buttons don't)
      });
      delivered.push(sent.id);
    }
  }
  return collectIds ? delivered : { forwarded: delivered.length };
}

/**
 * What a forwarded copy keeps of the original's meta. Types whose content lives in meta (GIF link,
 * contact card, crypto card…) keep it, or the copy arrives as an empty bubble. A crypto card's
 * "paid" mark belongs to the original chat, so the copy starts unpaid.
 */
function forwardMeta(r) {
  if (!r.meta || !['location', 'voice', 'sticker', 'gif', 'contact', 'crypto', 'signal'].includes(r.type)) return null;
  if (r.type === 'crypto' && r.meta.crypto) {
    const { paid_tx, paid_by, paid_at, ...card } = r.meta.crypto; // eslint-disable-line camelcase, no-unused-vars
    return { ...r.meta, crypto: card };
  }
  return r.meta;
}

/** A forwarded bot message keeps its link (and copy) buttons; buttons that talk to the bot are dropped. */
function linkButtonsOnly(markup) {
  const rows = markup && Array.isArray(markup.inline_keyboard) ? markup.inline_keyboard : null;
  if (!rows) return null;
  const kept = rows
    .map((row) => (Array.isArray(row) ? row.filter((b) => b && b.text && (b.url || b.copy_text)) : []))
    .filter((row) => row.length);
  return kept.length ? { inline_keyboard: kept } : null;
}

/** True when every one of these users shares read receipts. */
async function receiptsOn(userIds) {
  const r = await db.one('SELECT bool_and(read_receipts) AS ok FROM users WHERE id = ANY($1::bigint[])', [userIds]);
  return !r || r.ok !== false;
}

// ------------------------------------------------------------------ message info
/** Who received and read my message (private: the other person; groups: everyone). */
async function messageInfo(userId, messageIdRaw) {
  const { m, chat } = await getVisibleMessage(userId, messageIdRaw);
  if (m.sender_id !== userId) throw forbidden('not_allowed', 'Only the sender can see who read a message');
  if (chat.type === 'channel') return { views: m.views_count || 0, read: [], delivered: [] };
  const rows = await db.many(
    `SELECT user_id, last_read_message_id >= $2 AS read, last_delivered_message_id >= $2 AS delivered
     FROM chat_members WHERE chat_id = $1 AND user_id <> $3 AND joined_at <= $4
     ORDER BY user_id LIMIT 1000`,
    [chat.id, m.id, userId, m.created_at],
  );
  if (chat.type === 'private' && rows.length && !(await receiptsOn([userId, ...rows.map((r) => r.user_id)]))) {
    for (const r of rows) {
      if (r.read) {
        r.read = false;
        r.delivered = true;
      }
    }
  }
  const plays = ['voice', 'video_note', 'video', 'file'].includes(m.type)
    ? await db.many('SELECT user_id, played_at FROM message_plays WHERE message_id = $1 ORDER BY played_at', [m.id])
    : [];
  const users = await userService.getUsersMap(userId, [...rows.map((r) => r.user_id), ...plays.map((p) => p.user_id)]);
  const pick = (f) => rows.filter(f).map((r) => users.get(r.user_id)).filter(Boolean);
  return {
    played: plays.map((p) => ({ ...users.get(p.user_id), played_at: iso(p.played_at) })).filter((u) => u.id),
    read: pick((r) => r.read),
    delivered: pick((r) => !r.read && r.delivered),
    waiting: pick((r) => !r.read && !r.delivered),
  };
}

// ------------------------------------------------------------------ channel post queue (drafts & approval)
function draftPreview(prepared) {
  return {
    type: prepared.type, text: prepared.text, media_id: prepared.mediaId,
    poll: prepared.poll, meta: prepared.meta, reply_to_id: prepared.replyToId,
    album_id: prepared.albumId,
  };
}

async function requireChannelQueue(userId, chatId) {
  const chat = await chatService.requireMember(chatId, userId);
  chatService.requireGroupAdmin(chat);
  if (chat.type !== 'channel') throw badRequest('not_a_channel', 'Drafts are only available in channels');
  return chat;
}

async function queuedPost(chat, userId, idRaw) {
  const id = v.id(idRaw, 'queue_id');
  const q = await db.one('SELECT * FROM post_queue WHERE chat_id = $1 AND id = $2', [chat.id, id]);
  if (!q || (q.author_id !== userId && !chatService.hasRight(chat, 'post_messages'))) {
    throw notFound('post_not_found', 'This draft is unavailable');
  }
  return q;
}

function assertRevision(row, raw) {
  if (raw !== undefined && v.id(raw, 'revision') !== row.revision) {
    throw conflict('queue_changed', 'This item changed. Refresh and review it again.');
  }
}

function queueSummary(q, userId, author) {
  return {
    id: q.id, revision: q.revision, author: author || null,
    type: q.body.type || 'text', text: q.preview?.text ?? q.body.poll?.question ?? q.body.text ?? '',
    has_media: !!(q.preview?.media_id || q.body.media_id), mine: q.author_id === userId,
    status: q.status, review_reason: q.review_reason, reviewed_at: iso(q.reviewed_at),
    created_at: iso(q.created_at),
  };
}

async function listQueue(userId, chatIdRaw) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  const canPublish = chatService.hasRight(chat, 'post_messages');
  const rows = await db.many('SELECT * FROM post_queue WHERE chat_id = $1 AND ($2 OR author_id = $3) ORDER BY id',
    [chat.id, canPublish, userId]);
  const users = await userService.getUsersMap(userId, [...new Set(rows.map((r) => r.author_id))]);
  return { can_publish: canPublish, posts: rows.map((q) => queueSummary(q, userId, users.get(q.author_id))) };
}

async function draftMedia(q) {
  if (q.preview) {
    return q.preview.media_id ? db.one('SELECT * FROM media WHERE id = $1', [q.preview.media_id]) : null;
  }
  const kinds = MEDIA_KINDS_FOR_TYPE[q.body.type];
  if (!kinds || !q.body.media_id) return null;
  return db.one('SELECT * FROM media WHERE id = $1 AND uploader_id = $2 AND kind = ANY($3::text[])',
    [q.body.media_id, q.author_id, kinds]);
}

async function previewQueued(userId, chatIdRaw, queueIdRaw) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  const q = await queuedPost(chat, userId, queueIdRaw);
  const m = await draftMedia(q);
  const users = await userService.getUsersMap(userId, [q.author_id]);
  const preview = q.preview || {
    text: q.body.poll?.question ?? q.body.text ?? '',
    poll: q.body.poll || null,
    meta: { location: q.body.location, contact: q.body.contact, gif: q.body.gif,
      sticker: q.body.anim || q.body.tavi ? { anim: q.body.anim, tavi: q.body.tavi, emoji: q.body.emoji } : null },
    reply_to_id: q.body.reply_to_id || null,
  };
  return {
    ...queueSummary(q, userId, users.get(q.author_id)),
    can_publish: chatService.hasRight(chat, 'post_messages'),
    text: preview.text, poll: preview.poll, meta: preview.meta, reply_to_id: preview.reply_to_id,
    silent: q.body.silent === true,
    media: m ? { ...mediaService.serialize(m, { noThumb: true }),
      url: `/api/chats/${chat.id}/queue/${q.id}/media?revision=${q.revision}`,
      inline: mediaService.isInlineSafe(m) } : null,
    buttons: (q.reply_markup?.inline_keyboard || q.reply_markup?.keyboard || []).map((row) => row.map((button) => ({
      text: typeof button === 'string' ? button : button.text,
      url: button.url || button.web_app?.url || null,
      copy_text: button.copy_text?.text ?? button.copy_text ?? null,
      action: button.callback_data ? 'Bot callback'
        : button.switch_inline_query !== undefined ? 'Inline bot query' : null,
    }))),
  };
}

async function queuedMedia(userId, chatIdRaw, queueIdRaw, revision) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  const q = await queuedPost(chat, userId, queueIdRaw);
  assertRevision(q, revision);
  const media = await draftMedia(q);
  if (!media) throw notFound('media_not_found', 'File not found');
  return media;
}

async function publishQueued(userId, chatIdRaw, queueIdRaw, body = {}) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  chatService.requireRight(chat, 'post_messages');
  const q = await queuedPost(chat, userId, queueIdRaw);
  assertRevision(q, body.revision);
  if (q.status !== 'pending') throw conflict('draft_not_pending', 'The author must resubmit this draft first');
  // Keep the draft author's signature while they are still a channel admin.
  const author = await db.one("SELECT 1 FROM chat_members WHERE chat_id = $1 AND user_id = $2 AND role IN ('owner', 'admin')",
    [chat.id, q.author_id]);
  const senderId = author ? q.author_id : userId;
  const media = senderId !== q.author_id ? await draftMedia(q) : null;
  const message = await sendMessage(senderId, chat.id, q.body, {
    skipQueue: true, skipRateLimit: true, replyMarkup: q.reply_markup, anyMedia: q.any_media || !!media,
    delivery: {
      async lock(c) {
        const locked = (await c.query('SELECT * FROM post_queue WHERE id = $1 FOR UPDATE', [q.id])).rows[0];
        if (!locked || locked.status !== 'pending' || locked.revision !== q.revision) {
          throw conflict('queue_changed', 'This draft changed. Refresh and review it again.');
        }
        chatService.requireRight(await chatService.requireMember(chat.id, userId, c), 'post_messages');
        if (senderId !== userId) {
          const currentAuthor = await chatService.requireMember(chat.id, senderId, c);
          await assertCanSend(senderId, currentAuthor);
        }
      },
      async finish(c) { await c.query('DELETE FROM post_queue WHERE id = $1', [q.id]); },
    },
  });
  await chatService.logEvent(chat.id, userId, 'post_approved', q.author_id, { message_id: message.id });
  await chatService.emitUpdated(chat.id);
  return message;
}

async function reviewQueued(userId, chatIdRaw, queueIdRaw, body) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  chatService.requireRight(chat, 'post_messages');
  const q = await queuedPost(chat, userId, queueIdRaw);
  assertRevision(q, body.revision);
  const status = v.oneOf(body.status, ['returned', 'declined'], 'status');
  const reason = v.str(body.reason, { field: 'reason', min: 1, max: 500, required: true });
  const updated = await db.one(
    `UPDATE post_queue SET status = $2, review_reason = $3, reviewed_by = $4,
       reviewed_at = now(), revision = revision + 1 WHERE id = $1 AND status = 'pending' AND revision = $5 RETURNING id`,
    [q.id, status, reason, userId, q.revision],
  );
  if (!updated) throw conflict('queue_changed', 'This draft changed. Refresh and review it again.');
  await chatService.logEvent(chat.id, userId, status === 'returned' ? 'post_returned' : 'post_declined', q.author_id);
  await chatService.emitUpdated(chat.id);
  return { ok: true };
}

function withPostText(payload, rawText) {
  const text = v.str(rawText, { field: 'text', required: true, max: MAX_TEXT });
  const type = payload.type || 'text';
  if (type === 'poll') return { ...payload, poll: { ...payload.poll, question: text } };
  if (!['text', 'image', 'video', 'file', 'voice', 'gif'].includes(type)) {
    throw badRequest('invalid_input', 'This post type does not support editing text');
  }
  return { ...payload, text };
}

async function reviseQueued(userId, chatIdRaw, queueIdRaw, body) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  const q = await queuedPost(chat, userId, queueIdRaw);
  assertRevision(q, body.revision);
  if (q.author_id !== userId) throw forbidden('not_allowed', 'Only the author can revise this draft');
  if (q.status === 'pending') throw conflict('draft_pending', 'This draft is already waiting for review');
  await assertCanSend(userId, chat);
  const payload = body.text === undefined ? q.body : withPostText(q.body, body.text);
  const preview = draftPreview(await prepareMessage(userId, chat, payload, { anyMedia: q.any_media }));
  const updated = await db.one(
    `UPDATE post_queue SET body = $2, preview = $3, status = 'pending', revision = revision + 1
     WHERE id = $1 AND revision = $4 RETURNING id`, [q.id, payload, preview, q.revision],
  );
  if (!updated) throw conflict('queue_changed', 'This draft changed. Refresh and review it again.');
  await chatService.emitUpdated(chat.id);
  return { ok: true };
}

async function deleteQueued(userId, chatIdRaw, queueIdRaw) {
  const chat = await requireChannelQueue(userId, chatIdRaw);
  const q = await queuedPost(chat, userId, queueIdRaw);
  if (q.author_id !== userId) {
    return reviewQueued(userId, chat.id, q.id, { status: 'declined', reason: 'Declined by a reviewer.', revision: q.revision });
  }
  const removed = await db.one('DELETE FROM post_queue WHERE id = $1 AND revision = $2 RETURNING id', [q.id, q.revision]);
  if (!removed) throw conflict('queue_changed', 'This draft changed. Refresh and review it again.');
  await chatService.emitUpdated(chat.id);
  return { ok: true };
}

// ------------------------------------------------------------------ view once
/** Opens a view-once message: allowed one time per person (the file can be fetched for a few minutes). */
// ------------------------------------------------------------------ read later
async function addBookmark(userId, messageIdRaw) {
  const { m } = await getVisibleMessage(userId, messageIdRaw);
  const n = await db.one('SELECT count(*)::int AS n FROM bookmarks WHERE user_id = $1', [userId]);
  if (n.n >= 1000) throw badRequest('too_many_bookmarks', 'You can keep up to 1000 messages for later');
  await db.query('INSERT INTO bookmarks (user_id, message_id) VALUES ($1, $2) ON CONFLICT DO NOTHING', [userId, m.id]);
  bus.emit('rt:emit', { event: 'bookmarks:changed', payload: { message_id: m.id, saved: true }, userIds: [userId] });
  return { ok: true, saved: true };
}

async function removeBookmark(userId, messageIdRaw) {
  const id = v.id(messageIdRaw, 'message_id');
  await db.query('DELETE FROM bookmarks WHERE user_id = $1 AND message_id = $2', [userId, id]);
  bus.emit('rt:emit', { event: 'bookmarks:changed', payload: { message_id: id, saved: false }, userIds: [userId] });
  return { ok: true, saved: false };
}

/** Messages I saved to read later (newest first), with their chat. Gone / hidden ones drop out. */
async function listBookmarks(userId) {
  const rows = await db.many(
    `SELECT m.*, b.created_at AS saved_at FROM bookmarks b
     JOIN messages m ON m.id = b.message_id AND m.deleted_at IS NULL
     JOIN chat_members cm ON cm.chat_id = m.chat_id AND cm.user_id = $1 AND m.id > cm.cleared_before_id
     WHERE b.user_id = $1 ORDER BY b.created_at DESC LIMIT 300`,
    [userId],
  );
  const messages = await serializeRows(userId, rows);
  const chats = await chatService.getChatsByIds(userId, [...new Set(rows.map((r) => r.chat_id))]);
  const chatMap = new Map(chats.map((c) => [c.id, { id: c.id, type: c.type, title: c.title, avatar_url: c.avatar_url }]));
  return {
    items: messages.map((m, i) => ({ chat: chatMap.get(m.chat_id), message: m, saved_at: iso(rows[i].saved_at) })).filter((x) => x.chat),
  };
}

/** Someone listened to a voice message or audio file, or watched a (round) video: the sender sees it. */
async function markPlayed(userId, messageIdRaw) {
  const { m, chat } = await getVisibleMessage(userId, messageIdRaw);
  if (!['voice', 'video_note', 'video', 'file'].includes(m.type) || m.sender_id === userId || !m.sender_id) return { ok: true };
  // private chats follow the read-receipts setting of both people
  if (chat.type === 'private' && !(await receiptsOn([userId, m.sender_id]))) return { ok: true };
  const r = await db.one(
    'INSERT INTO message_plays (message_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING RETURNING played_at',
    [m.id, userId],
  );
  if (r && chat.type !== 'channel') {
    bus.emit('rt:emit', { event: 'message:played', payload: { chat_id: chat.id, message_id: m.id, user_id: userId }, userIds: [m.sender_id] });
  }
  return { ok: true };
}

async function openOnce(userId, messageIdRaw) {
  const { m, chat } = await getVisibleMessage(userId, messageIdRaw);
  if (!(m.meta && m.meta.view_once)) throw badRequest('invalid_input', 'This is not a view-once message');
  if (m.sender_id === userId) throw forbidden('own_view_once', 'You can’t open your own view-once message');
  const r = await db.one(
    'INSERT INTO message_once_views (message_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING RETURNING opened_at',
    [m.id, userId],
  );
  if (!r) throw forbidden('already_opened', 'You already opened this');
  const [message] = await serializeRows(BROADCAST_VIEWER, [m]);
  bus.emit('message:edited', { chatId: chat.id, message, memberIds: await chatService.memberIds(chat.id) });
  return { ok: true, media: message.media };
}

// ------------------------------------------------------------------ editing / deleting
const uncheck = (t) => String(t || '').replace(/^(\s*)\[[xX]\] /gm, '$1[ ] ');

/** Earlier versions of an edited message, oldest first (plus the current text last). */
async function editHistory(userId, messageIdRaw) {
  const { m } = await getVisibleMessage(userId, messageIdRaw);
  const rows = await db.many('SELECT text, edited_at FROM message_edits WHERE message_id = $1 ORDER BY id', [m.id]);
  return {
    versions: [
      ...rows.map((r) => ({ text: r.text, at: new Date(r.edited_at).toISOString() })),
      { text: m.text, at: new Date(m.edited_at || m.created_at).toISOString(), current: true },
    ],
  };
}
// Only called after the owning bot has presented a matching callback.
async function editInlineResult(botId, m, text, markup) {
  const chat = await chatService.requireMember(m.chat_id, m.sender_id);
  await assertCanSend(m.sender_id, chat);
  await assertGroupRules(m.sender_id, chat, { type: 'text', text });
  const hours = await settings.get('message_edit_window_hours');
  if (hours > 0 && Date.now() - new Date(m.created_at).getTime() > hours * 3600000) {
    throw forbidden('edit_window_passed', 'This message is too old to edit');
  }
  const bot = await db.one('SELECT * FROM users WHERE id = $1', [botId]);
  await moderation.checkOutgoing(bot, [text]);
  const row = await db.tx(async c => {
    const result = await c.query(
      `UPDATE messages SET text = $3, reply_markup = $4, edited_at = now(), link_preview = NULL
       WHERE id = $1 AND via_bot_id = $2 AND deleted_at IS NULL AND text = $5
         AND (expires_at IS NULL OR expires_at > now()) RETURNING *`,
      [m.id, botId, text, markup ? JSON.stringify(markup) : null, m.text],
    );
    if (!result.rowCount) throw badRequest('invalid_inline_id', 'Inline message changed or expired');
    if (text !== m.text) await c.query('INSERT INTO message_edits (message_id, text, edited_at) VALUES ($1,$2,$3)', [m.id, m.text, m.edited_at || m.created_at]);
    return result.rows[0];
  });
  const [message] = await serializeRows(BROADCAST_VIEWER, [row]);
  bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chatService.memberIds(m.chat_id) });
}

async function editMessage(userId, messageIdRaw, body = {}) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m) throw notFound('message_not_found', 'Message not found');
  const chat = await chatService.requireMember(m.chat_id, userId);
  const channelAdmin = chat.type === 'channel' && chatService.hasRight(chat, 'post_messages');
  if (chat.type === 'channel' && !m.thread_id && !channelAdmin) {
    // admins whose posts need approval can't change them afterwards either
    throw forbidden('no_right', 'You need the “publish posts” right to edit channel posts');
  }
  // stickers, gift / giveaway cards and crypto cards have no text of their own to edit
  if ((m.sender_id !== userId && !channelAdmin) || ['system', 'poll', 'location', 'call', 'sticker', 'gift', 'giveaway', 'crypto'].includes(m.type) || m.forwarded_from_name) {
    throw forbidden('cannot_edit', 'You can only edit your own messages');
  }
  const text = cleanText(body.text);
  // ticking a checklist item ([ ] → [x]) is not an edit: no time limit, no "edited" label, no history
  const checkOnly = text !== m.text && uncheck(text) === uncheck(m.text) && /^\s*\[[ xX]\] /m.test(text);
  if (checkOnly) {
    const row = await db.one('UPDATE messages SET via_bot_id = NULL, reply_markup = CASE WHEN via_bot_id IS NULL THEN reply_markup ELSE NULL END, text = $2 WHERE id = $1 RETURNING *', [m.id, text]);
    const [message] = await serializeRows(BROADCAST_VIEWER, [row]);
    bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chatService.memberIds(m.chat_id) });
    return message;
  }
  const hours = await settings.get('message_edit_window_hours');
  if (hours > 0 && Date.now() - new Date(m.created_at).getTime() > hours * 3600 * 1000) {
    throw forbidden('edit_window_passed', 'This message is too old to edit');
  }
  if (m.type === 'text' && !text) throw badRequest('empty_message', 'Message is empty');
  const max = m.type === 'text' ? MAX_TEXT : MAX_CAPTION;
  if (text.length > max) throw badRequest('message_too_long', `At most ${max} characters`);
  if (text === m.text) return (await serializeRows(userId, [m]))[0];
  // a group's rules (links, banned words, muted) apply to an edit as much as to a new message
  if (chat.type === 'group' && !m.thread_id && !chatService.ADMIN_ROLES.includes(chat.my_role)) {
    if (chat.my_restricted_until && new Date(chat.my_restricted_until) > new Date()) throw forbidden('restricted', 'An admin muted you in this group');
    await guarded(userId, chat, async () => {
      const perms = chat.member_perms || {};
      if ((perms.links === false || chat.anti_links) && LINK_RE.test(text)) throw forbidden('no_links', 'Links aren’t allowed in this group');
      const words = Array.isArray(chat.banned_words) ? chat.banned_words : [];
      const low = text.toLowerCase();
      if (words.some((w) => w && low.includes(String(w).toLowerCase()))) throw forbidden('banned_word', 'Your message contains a word that isn’t allowed in this group');
    });
  }
  const flags = await moderation.checkOutgoing(await db.one('SELECT * FROM users WHERE id = $1', [userId]), [text]);

  await db.query('INSERT INTO message_edits (message_id, text, edited_at) VALUES ($1, $2, COALESCE($3::timestamptz, $4::timestamptz))', [m.id, m.text, m.edited_at, m.created_at]);
  const row = await db.one('UPDATE messages SET via_bot_id = NULL, reply_markup = CASE WHEN via_bot_id IS NULL THEN reply_markup ELSE NULL END, text = $2, edited_at = now(), link_preview = NULL WHERE id = $1 RETURNING *', [m.id, text]);
  const [message] = await serializeRows(BROADCAST_VIEWER, [row]);
  bus.emit('message:edited', { chatId: m.chat_id, message, memberIds: await chatService.memberIds(m.chat_id) });
  if (/https?:\/\//i.test(text)) {
    setImmediate(() => require('./link.service').enrichMessage(m.id, text, async () => {
      const fresh = await db.one('SELECT * FROM messages WHERE id = $1', [m.id]);
      const [updated] = await serializeRows(BROADCAST_VIEWER, [fresh]);
      bus.emit('message:edited', { chatId: m.chat_id, message: updated, memberIds: await chatService.memberIds(m.chat_id) });
    }));
  }
  if (flags.flaggedWord) {
    const sender = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
    moderation.afterSend(sender, message, flags).catch(() => {});
  }
  return message;
}

/**
 * Deletes messages. forEveryone: own messages anywhere; in private chats both sides' messages;
 * in groups/channels admins may delete any message. Otherwise "delete for me".
 */
async function deleteMessages(userId, chatIdRaw, body = {}) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const ids = v.idList(body.message_ids, 'message_ids', 100);
  const forEveryone = body.for_everyone === true;
  const rows = await db.many(
    'SELECT id, sender_id, type, created_at FROM messages WHERE chat_id = $1 AND id = ANY($2::bigint[]) AND deleted_at IS NULL',
    [chat.id, ids],
  );
  if (!rows.length) return { deleted: 0 };
  const found = rows.map((r) => r.id);

  if (forEveryone) {
    const isAdmin = chatService.isMulti(chat) && chatService.hasRight(chat, 'delete_messages');
    const hours = await settings.get('message_delete_window_hours');
    for (const r of rows) {
      const own = r.sender_id === userId && r.type !== 'system' && chat.type !== 'channel';
      const allowed = own || isAdmin || (chat.type === 'private' && r.type !== 'system');
      if (!allowed) throw forbidden('cannot_delete', 'You can only delete your own messages for everyone');
      // admins can always clean up; everyone else only within the window
      if (!isAdmin && hours > 0 && Date.now() - new Date(r.created_at).getTime() > hours * 3600 * 1000) {
        throw forbidden('delete_window_passed', `Messages can be deleted for everyone within ${hours} hours. You can still delete it for yourself.`);
      }
    }
    if (isAdmin) {
      for (const r of rows.filter((x) => x.sender_id !== userId && x.type !== 'system')) {
        const full = await db.one('SELECT text, type FROM messages WHERE id = $1', [r.id]);
        await chatService.logEvent(chat.id, userId, 'message_deleted', r.sender_id, { type: full.type, text: cut(full.text, 120) });
      }
    }
    await db.query(
      `UPDATE messages SET deleted_at = now(), text = '', media_id = NULL, meta = NULL
       WHERE id = ANY($1::bigint[])`,
      [found],
    );
    // a deleted message is not pinned any more (the pinned bar and its count move on)
    const unpinned = await db.many('DELETE FROM pinned_messages WHERE chat_id = $1 AND message_id = ANY($2::bigint[]) RETURNING message_id', [chat.id, found]);
    bus.emit('message:deleted', { chatId: chat.id, messageIds: found, userIds: await chatService.memberIds(chat.id) });
    if (unpinned.length) await chatService.emitUpdated(chat.id);
  } else {
    await db.query(
      `INSERT INTO message_hidden (user_id, message_id) SELECT $1, x FROM unnest($2::bigint[]) AS x ON CONFLICT DO NOTHING`,
      [userId, found],
    );
    bus.emit('message:deleted', { chatId: chat.id, messageIds: found, userIds: [userId] });
  }
  return { deleted: found.length };
}

/** Admin moderation delete (no membership required). */
async function adminDeleteMessage(messageId) {
  const m = await db.one(
    `UPDATE messages SET deleted_at = now(), text = '', media_id = NULL, meta = NULL
     WHERE id = $1 AND deleted_at IS NULL RETURNING id, chat_id`,
    [messageId],
  );
  if (m) {
    bus.emit('message:deleted', { chatId: m.chat_id, messageIds: [m.id], userIds: await chatService.memberIds(m.chat_id) });
  }
  return !!m;
}

// ------------------------------------------------------------------ reactions, views, polls
async function react(userId, messageIdRaw, emoji) {
  const { m, chat } = await getVisibleMessage(userId, messageIdRaw);
  if (m.type === 'system') throw badRequest('invalid_input', 'You can’t react to this message');
  rateLimit.enforce(`react:${userId}`, 60, 60 * 1000, 'Slow down');
  if (emoji === null || emoji === undefined || emoji === '') {
    await db.query('DELETE FROM message_reactions WHERE message_id = $1 AND user_id = $2', [m.id, userId]);
  } else {
    v.oneOf(emoji, REACTIONS, 'emoji');
    if (Array.isArray(chat.allowed_reactions) && !chat.allowed_reactions.includes(emoji)) {
      throw forbidden('reaction_not_allowed', chat.allowed_reactions.length ? 'This reaction is turned off here' : 'Reactions are turned off here');
    }
    await db.query(
      `INSERT INTO message_reactions (message_id, user_id, emoji) VALUES ($1, $2, $3)
       ON CONFLICT (message_id, user_id) DO UPDATE SET emoji = EXCLUDED.emoji, created_at = now()`,
      [m.id, userId, emoji],
    );
  }
  const summary = (await loadReactions(userId, [m.id])).get(m.id) || { list: [], mine: null };
  bus.emit('message:reactions', {
    chatId: chat.id,
    messageId: m.id,
    authorId: m.sender_id,
    emoji: emoji || null,
    reactions: summary.list,
    memberIds: await chatService.memberIds(chat.id),
    userId,
  });
  return { reactions: summary.list, my_reaction: summary.mine };
}

/** Counts a view once per user (channel posts and group messages; the sender's own look doesn't count). */
async function recordViews(userId, chatIdRaw, messageIdsRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const ids = v.idList(messageIdsRaw, 'message_ids', 100);
  if (!ids.length) return { views: {} };
  const fresh = await db.many(
    `INSERT INTO message_views (message_id, user_id)
     SELECT m.id, $2::bigint FROM messages m WHERE m.chat_id = $1 AND m.id = ANY($3::bigint[]) AND m.deleted_at IS NULL
       AND m.sender_id IS DISTINCT FROM $2::bigint AND m.type <> 'system'
     ON CONFLICT DO NOTHING RETURNING message_id`,
    [chat.id, userId, ids],
  );
  if (fresh.length) {
    await db.query('UPDATE messages SET views_count = views_count + 1 WHERE id = ANY($1::bigint[])', [fresh.map((r) => r.message_id)]);
    // seeing a forwarded channel post also counts as a view of the original post (once per person)
    const src = await db.many(
      `INSERT INTO message_views (message_id, user_id)
       SELECT DISTINCT o.id, $2::bigint FROM messages f JOIN messages o ON o.id = f.forward_source_id JOIN chats c ON c.id = o.chat_id
       WHERE f.id = ANY($1::bigint[]) AND c.type = 'channel' AND o.deleted_at IS NULL
       ON CONFLICT DO NOTHING RETURNING message_id`,
      [fresh.map((r) => r.message_id), userId],
    );
    if (src.length) await db.query('UPDATE messages SET views_count = views_count + 1 WHERE id = ANY($1::bigint[])', [src.map((r) => r.message_id)]);
  }
  const rows = await db.many(
    `SELECT f.id, COALESCE(CASE WHEN c.type = 'channel' THEN o.views_count END, f.views_count) AS views_count
     FROM messages f LEFT JOIN messages o ON o.id = f.forward_source_id LEFT JOIN chats c ON c.id = o.chat_id
     WHERE f.chat_id = $1 AND f.id = ANY($2::bigint[])`,
    [chat.id, ids],
  );
  return { views: Object.fromEntries(rows.map((r) => [r.id, r.views_count])) };
}

async function pollFor(userId, messageIdRaw) {
  const { m, chat } = await getVisibleMessage(userId, messageIdRaw);
  if (m.type !== 'poll') throw badRequest('not_a_poll', 'This message is not a poll');
  const poll = await db.one('SELECT * FROM polls WHERE message_id = $1', [m.id]);
  if (!poll) throw notFound('poll_not_found', 'Poll not found');
  return { m, chat, poll };
}

async function emitPoll(chat, messageId, answer = null) {
  const summary = (await loadPolls(BROADCAST_VIEWER, [messageId])).get(messageId);
  bus.emit('message:poll', { chatId: chat.id, messageId, poll: summary, memberIds: await chatService.memberIds(chat.id) });
  if (summary) bus.emit('bot:poll', { messageId, summary, answer: summary.anonymous ? null : answer });
}

async function vote(userId, messageIdRaw, optionsRaw) {
  const { m, chat, poll } = await pollFor(userId, messageIdRaw);
  if (poll.closed_at || (poll.close_at && new Date(poll.close_at) <= new Date())) throw forbidden('poll_closed', 'This poll is closed');
  if (!Array.isArray(optionsRaw)) throw badRequest('invalid_input', 'options must be a list');
  const n = (await db.one('SELECT count(*) AS n FROM poll_options WHERE poll_id = $1', [poll.id])).n;
  const options = [...new Set(optionsRaw.map(Number))];
  if (options.some((o) => !Number.isInteger(o) || o < 0 || o >= n)) throw badRequest('invalid_input', 'Invalid option');
  if (!poll.multiple && options.length > 1) throw badRequest('invalid_input', 'Choose one option');
  if (poll.is_quiz && options.length !== 1) throw badRequest('invalid_input', 'Choose one answer');
  await db.tx(async (c) => {
    // one vote at a time per poll: two quick taps can't both count as the first answer of a quiz
    await c.query('SELECT id FROM polls WHERE id = $1 FOR UPDATE', [poll.id]);
    if (poll.is_quiz) {
      const already = (await c.query('SELECT 1 FROM poll_votes WHERE poll_id = $1 AND user_id = $2 LIMIT 1', [poll.id, userId])).rows[0];
      if (already) throw forbidden('already_voted', 'You already answered this quiz');
    }
    await c.query('DELETE FROM poll_votes WHERE poll_id = $1 AND user_id = $2', [poll.id, userId]);
    for (const o of options) {
      await c.query('INSERT INTO poll_votes (poll_id, user_id, option_idx) VALUES ($1, $2, $3)', [poll.id, userId, o]);
    }
  });
  await emitPoll(chat, m.id, { userId, options });
  return (await loadPolls(userId, [m.id])).get(m.id);
}

async function closePoll(userId, messageIdRaw) {
  const { m, chat, poll } = await pollFor(userId, messageIdRaw);
  const isAdmin = chatService.ADMIN_ROLES.includes(chat.my_role);
  if (m.sender_id !== userId && !isAdmin) throw forbidden('not_allowed', 'Only the poll creator or admins can close it');
  if (!poll.closed_at) {
    await db.query('UPDATE polls SET closed_at = now() WHERE id = $1', [poll.id]);
    await emitPoll(chat, m.id);
  }
  return (await loadPolls(userId, [m.id])).get(m.id);
}

/** Scheduler: polls whose deadline passed get closed and everyone sees the final result. */
async function sweepPolls() {
  const rows = await db.many(
    `UPDATE polls SET closed_at = close_at WHERE closed_at IS NULL AND close_at IS NOT NULL AND close_at <= now()
     RETURNING message_id`,
  );
  for (const r of rows) {
    const m = await db.one('SELECT chat_id FROM messages WHERE id = $1', [r.message_id]);
    if (m) await emitPoll({ id: m.chat_id }, r.message_id).catch(() => {});
  }
  return rows.length;
}

async function pollVoters(userId, messageIdRaw, optionRaw) {
  const { poll } = await pollFor(userId, messageIdRaw);
  if (poll.is_anonymous) throw forbidden('anonymous_poll', 'Votes in this poll are anonymous');
  const option = Number(optionRaw);
  if (!Number.isInteger(option) || option < 0) throw badRequest('invalid_input', 'Invalid option');
  const rows = await db.many(
    'SELECT user_id FROM poll_votes WHERE poll_id = $1 AND option_idx = $2 ORDER BY created_at LIMIT 200',
    [poll.id, option],
  );
  const users = await userService.getUsersMap(userId, rows.map((r) => r.user_id));
  return rows.map((r) => users.get(r.user_id)).filter(Boolean);
}

// ------------------------------------------------------------------ scheduled messages
function serializeScheduled(s, canManage = false, author = null) {
  const p = s.payload || {};
  return {
    id: s.id, chat_id: s.chat_id, revision: s.revision, send_at: iso(s.send_at),
    status: s.status, error: s.error || null, type: p.type || 'text',
    text: p.type === 'poll' && p.poll ? p.poll.question : p.text || '',
    author, can_manage: canManage,
    can_edit_text: canManage && ['text', 'poll', 'image', 'video', 'file', 'voice', 'gif'].includes(p.type || 'text'),
    created_at: iso(s.created_at),
  };
}

function scheduledTime(value) {
  const at = new Date(value);
  if (typeof value !== 'string' || Number.isNaN(at.getTime())) throw badRequest('invalid_input', 'schedule_at must be a date');
  if (at.getTime() < Date.now() + 30 * 1000) throw badRequest('invalid_input', 'Pick a time at least 1 minute from now');
  if (at.getTime() > Date.now() + 365 * 24 * 3600 * 1000) throw badRequest('invalid_input', 'You can schedule up to a year ahead');
  return at.toISOString();
}

async function schedule(userId, chat, body, internal = {}) {
  const at = scheduledTime(body.schedule_at);
  const pending = await db.one(`SELECT count(*) AS n FROM scheduled_messages WHERE sender_id = $1 AND status = 'pending'`, [userId]);
  const maxScheduled = (await require('./payment.service').isPremium(userId)) ? 500 : 100;
  if (pending.n >= maxScheduled) throw badRequest('too_many_scheduled', `You can have at most ${maxScheduled} scheduled messages${maxScheduled === 100 ? ' — Hushavia Plus allows 500' : ''}`);
  // Keep the complete send payload while reserving delivery metadata for the server.
  const fields = ['type', 'text', 'media_id', 'reply_to_id', 'poll', 'location', 'silent',
    'view_once', 'waveform', 'sticker_id', 'anim', 'tavi', 'emoji', 'gif', 'contact', 'effect',
    'thread_id', 'topic_id', 'album_id', 'quote_message_id', 'crypto'];
  const payload = Object.fromEntries(fields.filter((key) => body[key] !== undefined).map((key) => [key, body[key]]));
  if (!payload.thread_id) delete payload.thread_id;
  payload.reply_markup = internal.replyMarkup || null;
  payload.any_media = internal.anyMedia === true;
  const row = await db.one(
    'INSERT INTO scheduled_messages (chat_id, sender_id, payload, send_at) VALUES ($1, $2, $3, $4) RETURNING *',
    [chat.id, userId, payload, at],
  );
  return serializeScheduled(row, true);
}

function sharesSchedule(chat) {
  return chat.type === 'channel' && chatService.hasRight(chat, 'post_messages');
}

async function listScheduled(userId, chatIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const shared = sharesSchedule(chat);
  const rows = await db.many(
    `SELECT * FROM scheduled_messages WHERE chat_id = $1 AND status <> 'sent'
       AND (sender_id = $2 OR ($3 AND payload->>'thread_id' IS NULL))
     ORDER BY send_at, id`,
    [chat.id, userId, shared],
  );
  const users = shared ? await userService.getUsersMap(userId, [...new Set(rows.map((s) => s.sender_id))]) : null;
  return rows.map((s) => serializeScheduled(s, true, users?.get(s.sender_id) || null));
}

async function scheduledItem(chat, userId, idRaw) {
  const s = await db.one(`SELECT * FROM scheduled_messages WHERE id = $1 AND chat_id = $2 AND status <> 'sent'`,
    [v.id(idRaw, 'id'), chat.id]);
  if (!s || (s.sender_id !== userId && !(sharesSchedule(chat) && !s.payload.thread_id))) {
    throw notFound('scheduled_not_found', 'Scheduled message not found');
  }
  return s;
}

async function updateScheduled(userId, chatIdRaw, idRaw, body) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const s = await scheduledItem(chat, userId, idRaw);
  assertRevision(s, body.revision);
  const retry = body.retry === true;
  if (retry && s.status !== 'failed') throw conflict('not_failed', 'Only failed posts can be retried');
  if (!retry && s.status === 'failed' && body.schedule_at !== undefined) {
    throw conflict('retry_required', 'Choose a retry time for this failed post');
  }
  if (!retry && body.text === undefined && body.schedule_at === undefined) throw badRequest('invalid_input', 'Choose a change');
  const payload = body.text === undefined ? s.payload : withPostText(s.payload, body.text);
  const at = body.schedule_at === undefined ? (retry ? new Date() : s.send_at) : scheduledTime(body.schedule_at);
  const authorChat = s.sender_id === userId ? chat : await chatService.requireMember(chat.id, s.sender_id);
  await assertCanSend(s.sender_id, authorChat, { comment: !!payload.thread_id });
  if (authorChat.type === 'channel' && !payload.thread_id) chatService.requireRight(authorChat, 'post_messages');
  await prepareMessage(s.sender_id, authorChat, payload, { anyMedia: payload.any_media === true });
  // Editing a failed post leaves it failed until an explicit retry.
  const updated = await db.one(
    `UPDATE scheduled_messages SET payload = $2, send_at = $3, revision = revision + 1,
       status = CASE WHEN $4 THEN 'pending' ELSE status END,
       error = CASE WHEN status = 'pending' OR $4 THEN NULL ELSE error END, retry_after = NULL
       WHERE id = $1 AND revision = $5 AND status = $6 RETURNING *`,
    [s.id, payload, at, retry, s.revision, s.status],
  );
  if (!updated) throw conflict('queue_changed', 'This item changed. Refresh and review it again.');
  return serializeScheduled(updated, true);
}

async function cancelScheduled(userId, idRaw, chatIdRaw) {
  const id = v.id(idRaw, 'id');
  let removed;
  if (chatIdRaw !== undefined) {
    const chat = await chatService.requireMember(chatIdRaw, userId);
    const s = await scheduledItem(chat, userId, id);
    removed = await db.one("DELETE FROM scheduled_messages WHERE id = $1 AND revision = $2 AND status <> 'sent' RETURNING id",
      [id, s.revision]);
  } else {
    removed = await db.one("DELETE FROM scheduled_messages WHERE id = $1 AND sender_id = $2 AND status <> 'sent' RETURNING id",
      [id, userId]);
  }
  if (!removed) throw notFound('scheduled_not_found', 'Scheduled message not found');
  return { ok: true };
}

let scheduledRun = null;
function runDueScheduled(limit = 50) {
  scheduledRun ??= deliverDueScheduled(limit).finally(() => { scheduledRun = null; });
  return scheduledRun;
}

/** Message insertion and queue completion commit together. A stopped worker leaves the row pending. */
async function deliverDueScheduled(limit) {
  const due = await db.many(
    "SELECT * FROM scheduled_messages WHERE status = 'pending' AND send_at <= now() AND (retry_after IS NULL OR retry_after <= now()) ORDER BY send_at, id LIMIT $1", [limit],
  );
  let sent = 0;
  for (const s of due) {
    try {
      const { reply_markup: replyMarkup, any_media: anyMedia, ...payload } = s.payload;
      await sendMessage(s.sender_id, s.chat_id, payload, {
        scheduled: true, skipQueue: true, skipRateLimit: true, replyMarkup, anyMedia: anyMedia === true,
        delivery: {
          async lock(c) {
            const current = (await c.query('SELECT revision, status, (retry_after > now()) AS retry_delayed FROM scheduled_messages WHERE id = $1 FOR UPDATE', [s.id])).rows[0];
            if (!current || current.revision !== s.revision || current.status !== 'pending' || current.retry_delayed) {
              throw conflict('queue_changed', 'Scheduled message changed');
            }
            const chat = await chatService.requireMember(s.chat_id, s.sender_id, c);
            await assertCanSend(s.sender_id, chat, { comment: !!payload.thread_id });
            if (chat.type === 'channel' && !payload.thread_id) chatService.requireRight(chat, 'post_messages');
            const sender = (await c.query('SELECT * FROM users WHERE id = $1 FOR SHARE', [s.sender_id])).rows[0];
            if (sender?.status !== 'active') throw forbidden('sender_inactive', 'The scheduled sender is no longer active');
            moderation.assertNotRestricted(sender);
          },
          async finish(c, messageId) {
            await c.query("UPDATE scheduled_messages SET status = 'sent', message_id = $2, error = NULL, retry_after = NULL WHERE id = $1", [s.id, messageId]);
          },
        },
      });
      sent += 1;
    } catch (err) {
      if (err.code === 'queue_changed') continue;
      if (!(err instanceof AppError) || err.status >= 500) {
        console.error('Scheduled delivery will retry:', s.id, err.code || err.message);
        await db.query(
          `UPDATE scheduled_messages SET retry_after = now() + interval '1 minute',
             error = 'Delivery interrupted. Trying again automatically.'
           WHERE id = $1 AND status = 'pending' AND revision = $2`, [s.id, s.revision],
        );
        continue;
      }
      const error = String(err.message).slice(0, 300);
      const failed = await db.one(
        "UPDATE scheduled_messages SET status = 'failed', error = $2, retry_after = NULL WHERE id = $1 AND status = 'pending' AND revision = $3 RETURNING id",
        [s.id, error, s.revision],
      );
      if (!failed) continue;
      const where = await db.one('SELECT title, type FROM chats WHERE id = $1', [s.chat_id]).catch(() => null);
      await require('./notice.service').notify(s.sender_id, 'message', 'A scheduled message was not sent',
        `${where && where.type !== 'private' && where.title ? `In “${where.title}”: ` : ''}${error.slice(0, 200)}`, { chat_id: s.chat_id }).catch(() => {});
    }
  }
  return sent;
}

// ------------------------------------------------------------------ pinned messages
const MAX_PINS = 50;

function canPin(chat) {
  if (chatService.isMulti(chat)) return chatService.hasRight(chat, 'pin_messages');
  if (chat.type === 'private') return true;
  return chatService.ADMIN_ROLES.includes(chat.my_role);
}

async function pinMessage(userId, chatIdRaw, messageIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  if (!canPin(chat)) throw forbidden('not_admin', 'Only admins can pin messages');
  const m = await db.one(
    `SELECT id FROM messages WHERE id = $1 AND chat_id = $2 AND deleted_at IS NULL AND type <> 'system'`,
    [v.id(messageIdRaw, 'message_id'), chat.id],
  );
  if (!m) throw notFound('message_not_found', 'Message not found');
  await db.query('DELETE FROM pinned_messages p USING messages m WHERE p.chat_id = $1 AND m.id = p.message_id AND m.deleted_at IS NOT NULL', [chat.id]);
  const n = await db.one('SELECT count(*) AS n FROM pinned_messages WHERE chat_id = $1', [chat.id]);
  if (n.n >= MAX_PINS) throw badRequest('too_many_pins', `You can pin up to ${MAX_PINS} messages`);
  const r = await db.one(
    `INSERT INTO pinned_messages (chat_id, message_id, pinned_by) VALUES ($1, $2, $3)
     ON CONFLICT (chat_id, message_id) DO UPDATE SET pinned_at = now() RETURNING (xmax = 0) AS inserted`,
    [chat.id, m.id, userId],
  );
  if (r.inserted && chat.type === 'group') await createSystemMessage(chat.id, userId, { event: 'message_pinned', message_id: m.id });
  if (r.inserted && chatService.isMulti(chat)) await chatService.logEvent(chat.id, userId, 'message_pinned', null, { message_id: m.id });
  if (r.inserted && chat.type !== 'private') bus.emit('message:pinned', { chatId: chat.id, messageId: m.id, userId });
  await chatService.emitUpdated(chat.id);
  return listPins(userId, chat.id);
}

async function unpinMessage(userId, chatIdRaw, messageIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  if (!canPin(chat)) throw forbidden('not_admin', 'Only admins can unpin messages');
  const all = messageIdRaw === 'all';
  await db.query(
    all ? 'DELETE FROM pinned_messages WHERE chat_id = $1' : 'DELETE FROM pinned_messages WHERE chat_id = $1 AND message_id = $2',
    all ? [chat.id] : [chat.id, v.id(messageIdRaw, 'message_id')],
  );
  await chatService.emitUpdated(chat.id);
  return listPins(userId, chat.id);
}

async function listPins(userId, chatIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const rows = await db.many(
    `SELECT m.* FROM pinned_messages p JOIN messages m ON m.id = p.message_id
     WHERE p.chat_id = $1 AND m.deleted_at IS NULL AND m.id > $2
       AND NOT EXISTS (SELECT 1 FROM message_hidden h WHERE h.user_id = $3 AND h.message_id = m.id)
     ORDER BY p.pinned_at DESC`,
    [chat.id, chat.cleared_before_id, userId],
  );
  return serializeRows(userId, rows);
}

// ------------------------------------------------------------------ message search
/** Builds a prefix tsquery from user input: "ali kh" → "ali:* & kh:*" (letters/digits only, any script). */
function tsQuery(q) {
  const tokens = (String(q || '').toLowerCase().match(/[\p{L}\p{N}]+/gu) || []).slice(0, 8);
  return tokens.length ? tokens.map((t) => `${t}:*`).join(' & ') : null;
}

async function searchMessages(userId, query = {}) {
  const tq = tsQuery(query.q);
  if (!tq || String(query.q).trim().length < 2) return { results: [], has_more: false };
  rateLimit.enforce(`search:${userId}`, 30, 60 * 1000, 'Searching too fast, wait a moment');
  const lim = v.limit(query.limit, 30, 50);
  const params = [userId, tq];
  let extra = '';
  if (query.chat_id) {
    params.push(v.id(query.chat_id, 'chat_id'));
    extra += ` AND m.chat_id = $${params.length}`;
  }
  if (query.before) {
    params.push(v.id(query.before, 'before'));
    extra += ` AND m.id < $${params.length}`;
  }
  params.push(lim);
  const rows = await db.many(
    `SELECT m.* FROM messages m
     JOIN chat_members cm ON cm.chat_id = m.chat_id AND cm.user_id = $1
     WHERE to_tsvector('simple', m.text) @@ to_tsquery('simple', $2)
       AND m.deleted_at IS NULL AND m.type <> 'system' AND m.id > cm.cleared_before_id
       AND NOT EXISTS (SELECT 1 FROM message_hidden h WHERE h.user_id = $1 AND h.message_id = m.id)
       ${extra}
     ORDER BY m.id DESC LIMIT $${params.length}`,
    params,
  );
  const messages = await serializeRows(userId, rows);
  const chats = await chatService.getChatsByIds(userId, [...new Set(rows.map((r) => r.chat_id))]);
  const chatMap = new Map(chats.map((c) => [c.id, { id: c.id, type: c.type, title: c.title, avatar_url: c.avatar_url }]));
  return {
    results: messages.map((m) => ({ chat: chatMap.get(m.chat_id), message: m })),
    has_more: rows.length === lim,
  };
}

/**
 * #hashtag search: my chats and every public channel.
 * scope: 'all' (default) | 'mine' | 'channels'.
 */
async function searchHashtag(userId, query = {}) {
  const tag = String(query.tag || query.q || '').trim().replace(/^#+/, '').toLowerCase();
  if (!/^[\p{L}\p{N}_]{2,64}$/u.test(tag)) return { tag, results: [], has_more: false };
  rateLimit.enforce(`hsearch:${userId}`, 30, 60 * 1000, 'Searching too fast, wait a moment');
  const scope = query.scope ? v.oneOf(query.scope, ['all', 'mine', 'channels'], 'scope') : 'all';
  const lim = v.limit(query.limit, 30, 50);
  const tq = (tag.match(/[\p{L}\p{N}]+/gu) || []).join(' & ');
  const params = [userId, tq, `(^|[^[:alnum:]_])#${tag.replace(/[^\p{L}\p{N}_]/gu, '')}($|[^[:alnum:]_])`];
  let before = '';
  if (query.before) {
    params.push(v.id(query.before, 'before'));
    before = ` AND m.id < $${params.length}`;
  }
  const where = {
    mine: 'cm.user_id IS NOT NULL AND m.id > cm.cleared_before_id',
    channels: "c.type = 'channel' AND c.is_public AND NOT c.is_suspended",
    all: "((cm.user_id IS NOT NULL AND m.id > cm.cleared_before_id) OR (c.type = 'channel' AND c.is_public AND NOT c.is_suspended))",
  }[scope];
  params.push(lim);
  const rows = await db.many(
    `SELECT m.* FROM messages m
     JOIN chats c ON c.id = m.chat_id
     LEFT JOIN chat_members cm ON cm.chat_id = m.chat_id AND cm.user_id = $1
     WHERE to_tsvector('simple', m.text) @@ to_tsquery('simple', $2)
       AND m.text ~* $3
       AND m.deleted_at IS NULL AND m.type <> 'system'
       AND NOT EXISTS (SELECT 1 FROM message_hidden h WHERE h.user_id = $1 AND h.message_id = m.id)
       AND ${where}${before}
     ORDER BY m.id DESC LIMIT $${params.length}`,
    params,
  );
  const messages = await serializeRows(userId, rows);
  const chatIds = [...new Set(rows.map((r) => r.chat_id))];
  const chats = chatIds.length
    ? await db.many(
      `SELECT c.*, (SELECT count(*) FROM chat_members x WHERE x.chat_id = c.id) AS n,
              EXISTS (SELECT 1 FROM chat_members me WHERE me.chat_id = c.id AND me.user_id = $2) AS me
       FROM chats c WHERE c.id = ANY($1::bigint[])`,
      [chatIds, userId],
    )
    : [];
  const mine = new Map((await chatService.getChatsByIds(userId, chats.filter((c) => c.me).map((c) => c.id))).map((c) => [c.id, c]));
  const chatMap = new Map(chats.map((c) => {
    const my = mine.get(c.id);
    return [c.id, my
      ? { id: c.id, type: my.type, title: my.title, avatar_url: my.avatar_url, username: c.username || null, is_member: true }
      : { id: c.id, type: c.type, title: c.title, avatar_url: chatService.publicSummary(c, Number(c.n), false).avatar_url, username: c.username, is_member: false, member_count: Number(c.n), count_hidden: !!c.hide_count }];
  }));
  return {
    tag,
    results: messages.map((m) => ({ chat: chatMap.get(m.chat_id), message: m })),
    has_more: rows.length === lim,
  };
}

// ------------------------------------------------------------------ receipts
async function chatMaxMessageId(chatId) {
  const r = await db.one('SELECT COALESCE(max(id), 0) AS id FROM messages WHERE chat_id = $1', [chatId]);
  return r.id;
}

// Read on one device (web, computer, another phone): remove that chat's notifications from the user's
// other devices. A silent push, at most one per chat every 15 s.
const lastClear = new Map();
function clearNotificationsSoon(userId, chatId) {
  const key = `${userId}:${chatId}`;
  const now = Date.now();
  if (now - (lastClear.get(key) || 0) < 15000) return;
  lastClear.set(key, now);
  if (lastClear.size > 5000) for (const [k, t] of lastClear) if (now - t > 60000) lastClear.delete(k);
  require('./push.service') // eslint-disable-line global-require
    .sendToUsers([userId], { title: '', body: '' }, { type: 'read', chat_id: chatId }, { silent: true, dataOnlyAndroid: true })
    .catch(() => {});
}

async function markRead(userId, chatIdRaw, messageIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  await db.query('UPDATE chat_members SET marked_unread = FALSE WHERE chat_id = $1 AND user_id = $2 AND marked_unread', [chat.id, userId]);
  const target = Math.min(v.id(messageIdRaw, 'message_id'), await chatMaxMessageId(chat.id));
  const r = await db.one(
    `UPDATE chat_members SET last_read_message_id = $3,
       last_delivered_message_id = GREATEST(last_delivered_message_id, $3)
     WHERE chat_id = $1 AND user_id = $2 AND last_read_message_id < $3
     RETURNING last_read_message_id`,
    [chat.id, userId, target],
  );
  if (r) clearNotificationsSoon(userId, chat.id);
  // Channels don't show read receipts, so skip the fan-out to every subscriber.
  if (r && chat.type !== 'channel') {
    const memberIds = await chatService.memberIds(chat.id);
    // read receipts turned off (by either person) in a private chat: the sender only sees "delivered"
    const event = chat.type === 'private' && !(await receiptsOn(memberIds)) ? 'receipt:delivered' : 'receipt:read';
    bus.emit(event, { chatId: chat.id, userId, messageId: target, memberIds });
  }
  return { last_read_message_id: r ? r.last_read_message_id : chat.last_read_message_id };
}

async function markDelivered(userId, chatIdRaw, messageIdRaw) {
  const chat = await chatService.requireMember(chatIdRaw, userId);
  const target = Math.min(v.id(messageIdRaw, 'message_id'), await chatMaxMessageId(chat.id));
  const r = await db.one(
    `UPDATE chat_members SET last_delivered_message_id = $3
     WHERE chat_id = $1 AND user_id = $2 AND last_delivered_message_id < $3 RETURNING chat_id`,
    [chat.id, userId, target],
  );
  if (r && chat.type !== 'channel') {
    bus.emit('receipt:delivered', { chatId: chat.id, userId, messageId: target, memberIds: await chatService.memberIds(chat.id) });
  }
  return { ok: true };
}

/** Called when a user's device connects: everything up to now counts as delivered. */
async function markAllDelivered(userId) {
  const rows = await db.many(
    `UPDATE chat_members cm SET last_delivered_message_id = c.last_message_id
     FROM chats c
     WHERE c.id = cm.chat_id AND cm.user_id = $1 AND c.last_message_id > cm.last_delivered_message_id
     RETURNING cm.chat_id, cm.last_delivered_message_id, c.type`,
    [userId],
  );
  for (const r of rows) {
    if (r.type === 'channel') continue;
    bus.emit('receipt:delivered', {
      chatId: r.chat_id,
      userId,
      messageId: r.last_delivered_message_id,
      memberIds: await chatService.memberIds(r.chat_id),
    });
  }
  return rows.length;
}

// Validate each part through the normal send path before opening one transaction.
// Realtime listeners must not see any album item until every insert has committed.
async function publishBotMedia(userId, chatId, items, replyMarkup) {
  const collect = [];
  for (const item of items) {
    const result = await sendMessage(userId, chatId, item.audio ? { ...item, album_id: null } : item, {
      // The mobile album viewer expects visual media. Keep audio tracks playable as files.
      botMedia: true, collect, replyMarkup, meta: item.audio ?
        { bot_audio: true, ...(item.album_id ? { bot_audio_group: item.album_id } : {}) } : null,
    });
    if (result) {
      if (items.length !== 1) throw badRequest('duplicate_album', 'Album already submitted');
      return [await db.one('SELECT * FROM messages WHERE id=$1', [result.id])];
    }
  }
  const publish = [];
  const rows = await db.tx(async client => {
    const saved = [];
    for (const part of collect) saved.push(await insertMessage({ ...part.args, batch: { client, publish } }));
    return saved;
  });
  for (const [index, emit] of publish.entries()) {
    const { sender, flags, chat } = collect[index];
    afterMessage(sender, await emit(), flags, chat);
  }
  return rows;
}

function replaceBotMedia(userId, chatId, old, item, replyMarkup) {
  return sendMessage(userId, chatId, item, {
    botMedia: true, replace: old, replyMarkup, meta: item.audio ?
      { bot_audio: true, ...(old.meta?.bot_audio_group ? { bot_audio_group: old.meta.bot_audio_group } : {}) } : null,
  });
}

module.exports = {
  publishBotMedia,
  replaceBotMedia,
  markPlayed,
  addBookmark,
  removeBookmark,
  listBookmarks,
  liveLocations,
  sweepPolls,
  openOnce,
  messageInfo,
  listQueue,
  publishQueued,
  previewQueued,
  queuedMedia,
  reviewQueued,
  reviseQueued,
  deleteQueued,
  editHistory,
  mediaCounts,
  updateLiveLocation,
  sweepExpired,
  REACTIONS,
  SLOW_MODE_VALUES,
  pinMessage,
  unpinMessage,
  listPins,
  searchMessages,
  searchHashtag,
  serializeRows,
  serializeByIds,
  listMessages,
  sendMessage,
  forwardMessages,
  editMessage,
  editInlineResult,
  deleteMessages,
  adminDeleteMessage,
  createSystemMessage,
  createCallMessage,
  insertMessage,
  assertCanSend,
  prepareMessage,
  react,
  recordViews,
  vote,
  loadPolls,
  closePoll,
  pollVoters,
  listScheduled,
  cancelScheduled,
  updateScheduled,
  runDueScheduled,
  markRead,
  markDelivered,
  markAllDelivered,
};
