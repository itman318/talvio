'use strict';

/**
 * Hushavia Bot API — Classic.
 *
 * A second doorway into the same bot platform, shaped like the de-facto standard used by most chat-bot
 * libraries (python aiogram / python-telegram-bot, node grammY / telegraf, …), so existing bots run on
 * Hushavia by changing only their server address:
 *
 *   POST {base}/bot<id>:<secret>/<methodName>          base = https://your-server/api/classic
 *   GET  {base}/file/bot<id>:<secret>/<file_path>      (downloads from getFile)
 *   → { ok: true, result } | { ok: false, error_code, description, parameters? }
 *
 * The token is the Hushavia token written as "<id>:<secret>" (hsv_<id>_<secret> works too).
 * Everything here is Hushavia's own code; methods call the regular bot service underneath.
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const db = require('../db');
const v = require('../utils/validate');
const bot = require('./bot.service');
const media = require('./media.service');
const { AppError, badRequest } = require('../utils/errors');

// ------------------------------------------------------------------ token
function toHushaviaToken(raw) {
  const t = String(raw || '').trim();
  const m = /^(\d+):([A-Za-z0-9]{20,})$/.exec(t);
  return m ? `hsv_${m[1]}_${m[2]}` : t;
}
function toClassicToken(hushavia) {
  const m = /^(?:hsv|tlv)_(\d+)_([A-Za-z0-9]+)$/.exec(String(hushavia || ''));
  return m ? `${m[1]}:${m[2]}` : null;
}

// ------------------------------------------------------------------ text formatting → Hushavia marks
const ENT = { '&lt;': '<', '&gt;': '>', '&amp;': '&', '&quot;': '"', '&#39;': "'", '&apos;': "'", '&nbsp;': ' ' };
function decodeEntities(s) {
  return s.replace(/&(lt|gt|amp|quot|apos|nbsp|#39);/g, (m) => ENT[m] || m).replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)));
}

function fromHtml(s) {
  let out = String(s)
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)<\/a>/gi, (_, url, text) => {
      const t = text.replace(/<[^>]+>/g, '');
      if (t.trim() === url.trim()) return url;
      // a link behind words: Hushavia's own [words](address) mark (web addresses only)
      return /^https?:\/\/[^\s)]+$/i.test(url.trim()) && !/[\]\n]/.test(t) ? `[${t}](${url.trim()})` : `${t} (${url})`;
    })
    .replace(/<\/?(b|strong)(\s[^>]*)?>/gi, '**')
    .replace(/<\/?(i|em)(\s[^>]*)?>/gi, '_')
    .replace(/<\/?(u|ins)(\s[^>]*)?>/gi, '++')
    .replace(/<\/?(s|strike|del)(\s[^>]*)?>/gi, '~')
    .replace(/<tg-spoiler>|<\/tg-spoiler>|<span\s+class=["']tg-spoiler["']>/gi, '||')
    .replace(/<blockquote[^>]*>([\s\S]*?)<\/blockquote>/gi, (_, q) => `${q.trim().split('\n').map((l) => `> ${l}`).join('\n')}\n`)
    .replace(/<pre[^>]*>\s*(?:<code[^>]*>)?([\s\S]*?)(?:<\/code>)?\s*<\/pre>/gi, (_, c) => `\n\`\`\`\n${c.replace(/^\n+|\n+$/g, '')}\n\`\`\`\n`)
    .replace(/<code[^>]*>([^<\n]*)<\/code>/gi, '`$1`')
    .replace(/<[^>]+>/g, '');
  out = decodeEntities(out).replace(/^\n+/, '').replace(/\n{3,}/g, '\n\n');
  return out;
}

function fromMarkdown(s, v2) {
  const keep = [];
  let t = String(s);
  if (v2) t = t.replace(/\\([\s\S])/g, (_, c) => `\u0000${keep.push(c) - 1}\u0000`);
  t = t
    .replace(/```[a-zA-Z0-9_+-]*\n?([\s\S]*?)```/g, (_, c) => `\`\`\`\n${c.replace(/\n+$/, '')}\n\`\`\``)
    .replace(/\[([^\]\n]+)\]\(([^)\s]+)\)/g, (_, text, url) => (text === url ? url : /^https?:\/\//i.test(url) ? `[${text}](${url})` : `${text} (${url})`));
  t = v2 ? t.replace(/__([^_\n]+)__/g, '++$1++') : t;
  t = t.replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, '$1**$2**');
  if (v2) t = t.replace(/\u0000(\d+)\u0000/g, (_, i) => keep[Number(i)]);
  return t;
}

function formatText(text, mode) {
  if (text === undefined || text === null) return text;
  const m = String(mode || '').toLowerCase();
  if (m === 'html') return fromHtml(text);
  if (m === 'markdownv2') return fromMarkdown(text, true);
  if (m === 'markdown') return fromMarkdown(text, false);
  return String(text);
}

/** Every flag a classic getMe answer carries; what Hushavia's own answer says wins over these. */
const ME_FLAGS = {
  can_join_groups: true,
  can_read_all_group_messages: false,
  supports_inline_queries: false,
  can_connect_to_business: false,
  has_main_web_app: false,
  supports_guest_queries: false,
  needs_inline_query_location: false,
  has_topics_enabled: false,
  allows_users_to_create_topics: false,
  has_topic_sidebar: false,
  can_manage_bots: false,
  supports_join_request_queries: false,
};

// ------------------------------------------------------------------ objects → classic shapes
const uniq = (id) => crypto.createHash('sha1').update(`tlv-file-${id}`).digest('base64url').slice(0, 16);

async function fileFields(f) {
  if (!f || !f.file_id) return f;
  if (f.width != null && f.height != null && f.duration != null) {
    return { ...f, file_unique_id: uniq(f.file_id) };
  }
  // Older queued updates did not include the media dimensions.
  const row = await db.one('SELECT width, height, duration_sec FROM media WHERE id = $1', [Number(f.file_id)]).catch(() => null);
  return { ...f, file_unique_id: uniq(f.file_id), width: (row && row.width) || 0, height: (row && row.height) || 0, duration: (row && row.duration_sec) || 0 };
}

/** Telegram's can_send_* fields → Hushavia's five switches (only the ones given). */
function classicLimits(c) {
  const pick = (...keys) => { const given = keys.filter((k) => typeof c[k] === 'boolean'); return given.length ? given.every((k) => c[k]) : undefined; };
  const out = {
    media: pick('can_send_photos', 'can_send_videos', 'can_send_documents', 'can_send_audios', 'can_send_media_messages'),
    voice: pick('can_send_voice_notes', 'can_send_video_notes', 'can_send_media_messages'),
    polls: pick('can_send_polls'),
    stickers: pick('can_send_other_messages'),
    links: pick('can_add_web_page_previews'),
  };
  for (const k of Object.keys(out)) if (out[k] === undefined) delete out[k];
  return out;
}

/** Hushavia's five member switches in Telegram's ChatPermissions fields. */
function classicPerms(x) {
  return {
    can_send_messages: true, can_send_audios: x.media, can_send_documents: x.media, can_send_photos: x.media, can_send_videos: x.media,
    can_send_video_notes: x.voice, can_send_voice_notes: x.voice, can_send_polls: x.polls, can_send_other_messages: x.stickers,
    can_add_web_page_previews: x.links, can_change_info: false, can_invite_users: true, can_pin_messages: false, can_manage_topics: false,
  };
}

/** One InputSticker: the image from an upload (attach://name or the field "sticker") and its first emoji. */
async function addClassicSticker(t, pack, s, files) {
  if (!s || typeof s !== 'object') throw badRequest('invalid_input', 'sticker: {sticker, emoji_list}');
  const ref = typeof s.sticker === 'string' && s.sticker.startsWith('attach://') ? s.sticker.slice(9) : 'sticker';
  const upload = files[ref];
  if (!upload) throw badRequest('invalid_input', 'Upload the sticker image (a file_id or URL is not supported yet)');
  const emoji = Array.isArray(s.emoji_list) && s.emoji_list[0] ? s.emoji_list[0] : '🙂';
  return bot.callMethod(t, 'stickers.add', { pack, emoji }, upload);
}

async function inviteShape(t, r) {
  const me = await bot.callMethod(t, 'me', {});
  return {
    invite_link: r.invite_link, creator: { id: me.id, is_bot: true, first_name: me.first_name, username: me.username },
    creates_join_request: false, is_primary: false, is_revoked: r.is_revoked, name: r.name,
    expire_date: r.expire_date, member_limit: r.member_limit,
  };
}

async function message(m) {
  if (!m || typeof m !== 'object') return m;
  const out = { ...m };
  if (!out.date) out.date = Math.floor(Date.now() / 1000);
  if (out.from) out.from = { language_code: 'en', ...out.from };
  // CommandHandler and filters.COMMAND inspect MessageEntity, not just text.
  for (const [field, key] of [['text', 'entities'], ['caption', 'caption_entities']]) {
    if (!out[field] || out[key]) continue;
    const command = /^\/[A-Za-z0-9_]{1,32}(?:@[A-Za-z0-9_]{1,32})?(?=\s|$)/.exec(out[field]);
    if (command) out[key] = [{ type: 'bot_command', offset: 0, length: command[0].length }];
  }
  if (out.photo && !Array.isArray(out.photo)) {
    const f = await fileFields(out.photo);
    out.photo = [{ file_id: f.file_id, file_unique_id: f.file_unique_id, width: f.width, height: f.height, file_size: f.file_size }];
  }
  if (out.video_note) out.video_note = { ...out.video_note, file_unique_id: uniq(out.video_note.file_id) };
  for (const k of ['document', 'video', 'voice', 'audio']) {
    if (out[k]) {
      const f = await fileFields(out[k]);
      out[k] = k === 'document'
        ? { file_id: f.file_id, file_unique_id: f.file_unique_id, file_name: f.file_name, mime_type: f.mime_type, file_size: f.file_size }
        : { file_id: f.file_id, file_unique_id: f.file_unique_id, width: f.width, height: f.height, duration: f.duration, mime_type: f.mime_type, file_size: f.file_size };
    }
  }
  if (out.reply_to_message) out.reply_to_message = { date: out.date, chat: out.chat, ...out.reply_to_message };
  return out;
}

async function updateShape(u) {
  const out = { ...u };
  if (out.message) out.message = await message(out.message);
  if (out.edited_message) out.edited_message = await message(out.edited_message);
  if (out.callback_query) {
    out.callback_query = { chat_instance: '0', ...out.callback_query };
    if (out.callback_query.message) out.callback_query.message = await message(out.callback_query.message);
  }
  return out;
}

// ------------------------------------------------------------------ files: upload, by id, by URL
const MAX_URL_BYTES = 20 * 1024 * 1024;

/** A file the bot downloads from a public http(s) URL, saved like a normal upload. */
async function download(url) {
  let u;
  try {
    u = new URL(String(url));
  } catch (_) {
    throw badRequest('invalid_file', 'wrong file identifier/HTTP URL specified');
  }
  if (!['http:', 'https:'].includes(u.protocol)) throw badRequest('invalid_file', 'wrong HTTP URL specified');
  let res;
  try {
    // never the server itself or its private network; read at most 20 MB
    res = await require('../utils/safeFetch').safeFetch(u.toString(), { timeoutMs: 20000, maxBytes: MAX_URL_BYTES, redirects: 3 }); // eslint-disable-line global-require
  } catch (err) {
    if (err && err.code === 'too_big') throw badRequest('file_too_large', 'file is too big');
    throw badRequest('invalid_file', 'wrong HTTP URL specified');
  }
  if (res.status < 200 || res.status >= 300) throw badRequest('invalid_file', `failed to get HTTP URL content (${res.status})`);
  const buf = res.body;
  const config = require('../config'); // eslint-disable-line global-require
  const d = new Date();
  const dir = path.join(config.uploadDir, String(d.getUTCFullYear()), String(d.getUTCMonth() + 1).padStart(2, '0'));
  fs.mkdirSync(dir, { recursive: true });
  const name = path.basename(u.pathname) || 'file';
  const ext = path.extname(name).toLowerCase();
  const file = path.join(dir, `${crypto.randomBytes(16).toString('hex')}${/^\.[a-z0-9]{1,8}$/.test(ext) ? ext : ''}`);
  fs.writeFileSync(file, buf);
  return { path: file, size: buf.length, mimetype: String(res.headers['content-type'] || 'application/octet-stream').split(';')[0].trim().toLowerCase(), originalname: name };
}

/**
 * The file a send* method should carry: an uploaded part, an earlier file_id, or an http(s) URL.
 * Returns { file } (a multer-like upload) or { mediaId }.
 */
async function resolveFile(value, uploaded) {
  if (uploaded) return { file: uploaded };
  if (value === undefined || value === null || value === '') throw badRequest('file_required', 'there is no file in the request');
  const s = String(value);
  if (/^\d+$/.test(s)) return { mediaId: Number(s) };
  if (/^attach:\/\//.test(s)) throw badRequest('file_required', 'attached file not found in the request');
  return { file: await download(s) };
}

// ------------------------------------------------------------------ parameters
function json(x) {
  if (typeof x !== 'string') return x;
  try {
    return JSON.parse(x);
  } catch (_) {
    return x;
  }
}

function common(p) {
  const out = { ...p };
  const rp = json(p.reply_parameters);
  if (rp && typeof rp === 'object' && rp.message_id) out.reply_to_message_id = rp.message_id;
  if (p.reply_markup !== undefined) {
    const m = json(p.reply_markup);
    // force_reply / empty markup: nothing to show
    out.reply_markup = m && (m.inline_keyboard || m.keyboard || m.remove_keyboard) ? m : undefined;
  }
  if (out.chat_id !== undefined) out.chat_id = String(out.chat_id);
  return out;
}

// ------------------------------------------------------------------ IDs the classic way
const GROUP_BASE = 1000000000000;
/** Group/channel chat → the ID bots use: "-100" followed by the chat number (e.g. -1001000004321). */
const toGroupId = (chatId) => -(GROUP_BASE + Math.abs(Number(chatId)));
const fromGroupId = (n) => {
  const m = Math.abs(Number(n));
  return m > GROUP_BASE ? m - GROUP_BASE : m; // a plain -<id> still works
};
// Private chats are addressed by the other person's user ID; groups and channels by a negative ID.
// (Inside Hushavia every chat has its own positive ID — this maps between the two.)
async function resolveChatId(raw, botId) {
  const s = String(raw || '').trim();
  if (s.startsWith('@')) {
    const r = await db.one('SELECT id FROM chats WHERE lower(username) = lower($1)', [s.slice(1)]).catch(() => null);
    if (!r) throw badRequest('chat_not_found', 'chat not found');
    return String(r.id);
  }
  const n = Number(s);
  if (!Number.isSafeInteger(n) || n === 0) throw badRequest('chat_not_found', 'chat not found');
  if (n < 0) return String(fromGroupId(n));
  const r = await db.one(
    `SELECT c.id FROM chats c
     JOIN chat_members a ON a.chat_id = c.id AND a.user_id = $1
     JOIN chat_members b ON b.chat_id = c.id AND b.user_id = $2
     WHERE c.type = 'private' LIMIT 1`,
    [botId, n],
  );
  if (!r) throw badRequest('chat_not_found', 'chat not found (the user has to start the bot first)');
  return String(r.id);
}

async function classicChat(chat, botId, cache) {
  if (!chat || chat.id === undefined || !chat.type) return chat;
  const key = `${chat.id}`;
  // mapIds walks arrays concurrently. Share the pending lookup within this response.
  if (!cache.has(key)) cache.set(key, resolveClassicChat(chat, botId));
  return cache.get(key);
}

async function resolveClassicChat(chat, botId) {
  let out;
  if (chat.type === 'private') {
    const peer = await db.one(
      `SELECT u.id, u.first_name, u.last_name, u.username FROM chat_members m JOIN users u ON u.id = m.user_id
       WHERE m.chat_id = $1 AND m.user_id <> $2 ORDER BY (m.user_id = $3) LIMIT 1`,
      // a business chat is shown as the customer (not the owner the bot works for)
      [Number(chat.id), botId, Number(chat.business_owner) || 0],
    );
    out = peer
      ? { id: Number(peer.id), type: 'private', first_name: peer.first_name || '', ...(peer.last_name ? { last_name: peer.last_name } : {}), ...(peer.username ? { username: peer.username } : {}) }
      : chat;
  } else {
    out = { ...chat, id: toGroupId(chat.id), type: chat.type === 'group' ? 'supergroup' : chat.type };
  }
  return out;
}

/** Walks a result and rewrites every chat object (and top-level chat results) to classic IDs. */
async function mapIds(x, botId, cache = new Map()) {
  if (Array.isArray(x)) return Promise.all(x.map((y) => mapIds(y, botId, cache)));
  if (!x || typeof x !== 'object') return x;
  const out = {};
  for (const [k, val] of Object.entries(x)) {
    out[k] = k === 'chat' && val && typeof val === 'object' && val.type ? await classicChat(val, botId, cache) : await mapIds(val, botId, cache);
  }
  return out;
}

async function update(u, botId) {
  const shaped = await updateShape(u);
  return botId ? mapIds(shaped, botId) : shaped;
}

// ------------------------------------------------------------------ methods
const kinds = new Map([
  ['photo', 'image'], ['video', 'video'], ['voice', 'voice'], ['audio', 'file'],
  ['document', 'file'], ['animation', 'file'], ['sticker', 'image'], ['video_note', 'video_note'],
]);

async function resolvePart(owner, part, files, direct, cache) {
  const type = kinds.get(part.type);
  if (!type) throw badRequest('invalid_media', 'Unsupported media type');
  const value = part.media;
  const ref = typeof value === 'string' && value.startsWith('attach://') ? value.slice(9) : null;
  const upload = ref !== null ? (Object.hasOwn(files, ref) ? files[ref] : undefined)
    : direct ? files[part.type] || files.file : undefined;
  let md = upload && cache.get(upload);
  if (!md) {
    const resolved = await resolveFile(value, upload);
    if (resolved.file) {
      const f = resolved.file;
      if (part.type === 'audio' && !/^audio\//i.test(f.mimetype)) {
        if (!upload) await fs.promises.unlink(f.path).catch(() => {});
        throw badRequest('invalid_audio', 'Expected an audio file');
      }
      // a round video is stored as a video; only the message is a "video_note"
      md = await media.registerUpload(owner, f, { kind: type === 'video_note' ? 'video' : type, duration: part.duration, width: part.width ?? part.length, height: part.height ?? part.length });
      if (upload) {
        upload.registered = true;
        cache.set(upload, md);
      }
    } else {
      md = await media.getAccessible(owner, resolved.mediaId);
    }
  }
  if (part.type === 'audio' && !/^audio\//i.test(md.mime)) throw badRequest('invalid_audio', 'Expected an audio file');
  return { type, media_id: md.id, audio: part.type === 'audio', text: formatText(part.caption, part.parse_mode) || '' };
}

async function publish(token, p, files, field, native = false) {
  const group = field === 'album';
  const replace = field === 'replace';
  const parts = group ? json(p.media) : [replace ? json(p.media) : { ...p, type: field, media: p[field] }];
  if (!Array.isArray(parts) || (group && (parts.length < 2 || parts.length > 10))) {
    throw badRequest('invalid_album', 'An album needs 2 to 10 photos/videos or 2 to 10 audio tracks');
  }
  for (const part of parts) {
    if (!part || !kinds.has(part.type) || (group && (parts[0].type === 'audio' ? part.type !== 'audio' : !['photo','video'].includes(part.type)))) {
      throw badRequest('invalid_media', 'Unsupported media type');
    }
  }
  const result = await bot.callMethod(token, replace ? 'media.replace' : 'media.publish', p, async b => {
    const cache = new Map();
    const items = [];
    for (const part of parts) items.push(await resolvePart(b.user_id, part, files, !group && !replace, cache));
    return items;
  });
  if (native) return group || replace ? result : result[0];
  if (group) return Promise.all(result.map(message));
  return message(replace ? result : result[0]);
}

const topicColors = [0x6FB9F0, 0xFFD67E, 0xCB86DB, 0x8EEE98, 0xFF93B2, 0xFB6F5F];
const adminFields = {
  change_info: 'can_change_info', delete_messages: 'can_delete_messages',
  ban_users: 'can_restrict_members', invite_users: 'can_invite_users',
  pin_messages: 'can_pin_messages', post_messages: 'can_post_messages',
  manage_voice_chats: 'can_manage_video_chats', add_admins: 'can_promote_members',
};

function member(r, id) {
  const user = r.user || { id: Number(id), is_bot: false, first_name: '' };
  const base = { user, status: r.status };
  if (r.status === 'creator') return { ...base, is_anonymous: false };
  if (r.status === 'member' && r.limits) {
    // muted or limited: Telegram's "restricted" member
    const l = r.limits;
    const muted = !!l.muted_until;
    const ends = [l.muted_until, l.until].filter(Boolean).map((x) => Date.parse(x));
    return { ...base, status: 'restricted', is_member: true, can_send_messages: !muted,
      can_send_audios: !muted && l.media, can_send_documents: !muted && l.media, can_send_photos: !muted && l.media, can_send_videos: !muted && l.media,
      can_send_video_notes: !muted && l.voice, can_send_voice_notes: !muted && l.voice, can_send_polls: !muted && l.polls,
      can_send_other_messages: !muted && l.stickers, can_add_web_page_previews: !muted && l.links,
      can_change_info: false, can_invite_users: true, can_pin_messages: false, can_manage_topics: false,
      until_date: ends.length ? Math.floor(Math.max(...ends) / 1000) : 0 };
  }
  if (r.status !== 'administrator') return base;
  const rights = Object.fromEntries(Object.entries(adminFields).map(([k, field]) => [field, !!r.rights?.[k]]));
  return { ...base, ...rights, is_anonymous: false, can_be_edited: !!r.can_be_edited,
    can_manage_chat: true, can_manage_topics: rights.can_change_info, can_post_stories: false,
    can_edit_stories: false, can_delete_stories: false, can_send_welcome_messages: false,
    ...(r.custom_title ? { custom_title: r.custom_title } : {}) };
}

function promote(t, p) {
  const fields = [...Object.values(adminFields), 'can_manage_chat'];
  const provided = fields.filter(k => p[k] != null);
  if (!provided.length || provided.some(k => ![true, false, 'true', 'false'].includes(p[k]))) {
    throw badRequest('invalid_rights', 'Specify administrator permissions as booleans');
  }
  const enabled = k => p[k] === true || p[k] === 'true';
  for (const k of Object.keys(p)) {
    if ((k.startsWith('can_') || k === 'is_anonymous') && !fields.includes(k) && enabled(k)) {
      throw badRequest('invalid_rights', 'Unsupported permission: ' + k);
    }
  }
  const rights = Object.fromEntries(Object.entries(adminFields).map(([k, field]) => [k, enabled(field)]));
  return bot.callMethod(t, 'chats.promote', { chat_id: p.chat_id, user_id: p.user_id,
    role: fields.some(enabled) ? 'admin' : 'member', rights });
}

function checkTopic(p) {
  if (p.icon_custom_emoji_id) throw badRequest('invalid_icon', 'Custom emoji icons are unavailable');
}

const MAP = {
  getMyName: async t => ({ name: (await bot.callMethod(t, 'profile.get')).name }),
  getMyDescription: async t => ({ description: (await bot.callMethod(t, 'profile.get')).description }),
  getMyShortDescription: async t => ({ short_description: (await bot.callMethod(t, 'profile.get')).short_description }),
  getChatMenuButton: async t => {
    const { menu_url: url } = await bot.callMethod(t, 'profile.get');
    return url ? { type: 'web_app', text: 'Open', web_app: { url } } : { type: 'default' };
  },
  setChatTitle: (t, p) => bot.callMethod(t, 'chats.title', p),
  setChatDescription: (t, p) => bot.callMethod(t, 'chats.description', p),
  promoteChatMember: promote,
  createForumTopic: async (t, p) => {
    checkTopic(p);
    const color = topicColors.indexOf(Number(p.icon_color ?? topicColors[0]));
    if (color < 0) throw badRequest('invalid_color', 'Invalid topic color');
    const topic = await bot.callMethod(t, 'topics.create', { ...p, icon_color: color });
    return { message_thread_id: Number(topic.id), name: topic.title, icon_color: topicColors[topic.icon_color], is_name_implicit: false };
  },
  editForumTopic: (t, p) => {
    checkTopic(p);
    return bot.callMethod(t, 'topics.edit', p);
  },
  closeForumTopic: (t, p) => bot.callMethod(t, 'topics.close', p),
  reopenForumTopic: (t, p) => bot.callMethod(t, 'topics.reopen', p),
  deleteForumTopic: (t, p) => bot.callMethod(t, 'topics.delete', p),
  getForumTopicIconStickers: async () => [],
  stopPoll: (t, p) => bot.callMethod(t, 'polls.stop', p),
  unpinAllForumTopicMessages: (t, p) => bot.callMethod(t, 'topics.unpin', p),
  unpinAllGeneralForumTopicMessages: (t, p) => bot.callMethod(t, 'topics.unpinGeneral', p),
  unpinAllChatMessages: (t, p) => bot.callMethod(t, 'messages.unpin', { chat_id: p.chat_id, message_id: 'all' }),
  copyMessages: (t, p) => bot.callMethod(t, 'messages.copyMany', { ...p, message_ids: json(p.message_ids) }),
  forwardMessages: (t, p) => bot.callMethod(t, 'messages.forwardMany', { ...p, message_ids: json(p.message_ids) }),
  // newer classic libraries (aiogram 3.2x+) treat every "can_/has_/supports_" flag of the bot as required
  getMe: async (t) => ({ ...ME_FLAGS, ...(await bot.callMethod(t, 'me', {})) }),
  logOut: async () => true,
  close: async () => true,
  getUpdates: async (t, p) => Promise.all((await bot.callMethod(t, 'updates', p)).map((u) => updateShape(u))),
  setWebhook: (t, p) => bot.callMethod(t, 'webhook.set', { ...p, api_version: 'cls' }),
  deleteWebhook: (t, p) => bot.callMethod(t, 'webhook.delete', p),
  getWebhookInfo: async (t) => ({ has_custom_certificate: false, max_connections: 1, ...(await bot.callMethod(t, 'webhook.info', {})) }),
  // message_effect_id: one of confetti, hearts, balloons, fireworks
  sendMessage: async (t, p) => message(await bot.callMethod(t, 'messages.send', { ...p, effect: p.message_effect_id, text: formatText(p.text, p.parse_mode) })),
  sendPhoto: (t, p, f) => publish(t, p, f, 'photo'),
  sendDocument: (t, p, f) => publish(t, p, f, 'document'),
  sendVideo: (t, p, f) => publish(t, p, f, 'video'),
  sendAudio: (t, p, f) => publish(t, p, f, 'audio'),
  sendVoice: (t, p, f) => publish(t, p, f, 'voice'),
  sendAnimation: (t, p, f) => publish(t, p, f, 'animation'),
  // a sticker from a pack (file_id "sticker:<id>"); anything else is sent as an image, as before
  sendSticker: async (t, p, f) => (typeof p.sticker === 'string' && /^sticker:\d+$/.test(p.sticker)
    ? message(await bot.callMethod(t, 'stickers.send', p)) : publish(t, p, f, 'sticker')),
  createNewStickerSet: async (t, p, f) => {
    const list = json(p.stickers);
    if (!Array.isArray(list) || !list.length || list.length > 50) throw badRequest('invalid_input', 'stickers: 1 to 50 stickers');
    const pack = await bot.callMethod(t, 'stickers.pack.create', { title: p.title, name: p.name });
    for (const s of list) await addClassicSticker(t, pack.pack, s, f);
    return true;
  },
  addStickerToSet: async (t, p, f) => {
    await addClassicSticker(t, p.name, json(p.sticker), f);
    return true;
  },
  deleteStickerFromSet: (t, p) => bot.callMethod(t, 'stickers.remove', { sticker: p.sticker }),
  deleteStickerSet: (t, p) => bot.callMethod(t, 'stickers.pack.delete', { pack: p.name }),
  getStickerSet: async (t, p) => {
    const r = await bot.callMethod(t, 'stickers.pack.get', { pack: p.name });
    return { name: r.name || String(r.pack), title: r.title, sticker_type: 'regular', stickers: r.stickers.map((s) => ({
      file_id: s.sticker, file_unique_id: uniq(s.sticker), type: 'regular', width: 512, height: 512, is_animated: false, is_video: false,
      emoji: s.emoji, set_name: r.name || String(r.pack) })) };
  },
  getUserProfilePhotos: async (t, p) => {
    const r = await bot.callMethod(t, 'users.photos', { user_id: p.user_id });
    return { total_count: r.total, photos: r.photos.map((ph) => [{ file_id: ph.file_id, file_unique_id: uniq(ph.file_id), width: ph.width, height: ph.height, file_size: ph.file_size }]) };
  },
  sendMediaGroup: (t, p, f) => publish(t, p, f, 'album'),
  editMessageMedia: (t, p, f) => publish(t, p, f, 'replace'),
  editMessageText: async (t, p) => message(await bot.callMethod(t, 'messages.edit', { ...p, text: formatText(p.text, p.parse_mode) })),
  editMessageReplyMarkup: async (t, p) => message(await bot.callMethod(t, 'messages.edit-buttons', { ...p, reply_markup: p.reply_markup ?? null })),
  deleteMessage: (t, p) => bot.callMethod(t, 'messages.delete', p),
  deleteMessages: (t, p) => bot.callMethod(t, 'messages.deleteMany', { ...p, message_ids: json(p.message_ids) }),
  answerCallbackQuery: (t, p) => bot.callMethod(t, 'buttons.answer', p),
  answerInlineQuery: (t, p) => {
    const list = json(p.results);
    if (!Array.isArray(list)) throw badRequest('invalid_results', 'Expected a list of results');
    const results = list.map(r => {
      if (!r || (r.type && r.type !== 'article')) throw badRequest('invalid_results', 'Only text articles are supported');
      const content = r.input_message_content || r;
      return { ...r, text: formatText(content.message_text ?? content.text, content.parse_mode), thumb_url: r.thumbnail_url || r.thumb_url };
    });
    return bot.callMethod(t, 'inline.answer', { ...p, results });
  },
  setMyCommands: (t, p) => bot.callMethod(t, 'commands.set', { commands: json(p.commands) }),
  getMyCommands: (t) => bot.callMethod(t, 'commands.get', {}),
  deleteMyCommands: (t) => bot.callMethod(t, 'commands.delete', {}),
  setMyDescription: (t, p) => bot.callMethod(t, 'me.set', { description: p.description || '' }),
  setMyShortDescription: (t, p) => bot.callMethod(t, 'me.set', { short_description: p.short_description || '' }),
  setMyName: (t, p) => bot.callMethod(t, 'me.set', { name: p.name }),
  setChatMenuButton: async (t, p) => {
    const mb = json(p.menu_button);
    return bot.callMethod(t, 'me.set', { menu_url: mb && mb.web_app ? mb.web_app.url : null });
  },
  sendChatAction: (t, p) => bot.callMethod(t, 'chat.action', { ...p, action: String(p.action || 'typing').replace('upload_photo', 'uploading_photo').replace('upload_document', 'uploading_file').replace('upload_video', 'uploading_video').replace('record_voice', 'recording_voice') }),
  sendPoll: async (t, p) => {
    const options = json(p.options);
    if (!Array.isArray(options)) throw badRequest('invalid_poll', 'Expected an array of poll options');
    const correct = json(p.correct_option_ids);
    if (correct != null && (!Array.isArray(correct) || correct.length !== 1)) throw badRequest('invalid_poll', 'A quiz needs one correct answer');
    return message(await bot.callMethod(t, 'polls.send', { ...p, correct_option_id: correct?.[0] ?? p.correct_option_id, options: options.map(o => typeof o === 'string' ? o : o?.text || '') }));
  },
  sendLocation: async (t, p) => message(await bot.callMethod(t, 'locations.send', p)),
  editMessageLiveLocation: async (t, p) => message(await bot.callMethod(t, 'locations.live.edit', p)),
  stopMessageLiveLocation: async (t, p) => message(await bot.callMethod(t, 'locations.live.stop', p)),
  sendDice: async (t, p) => message(await bot.callMethod(t, 'dice.send', p)),
  // business bots
  getBusinessConnection: (t, p) => bot.callMethod(t, 'business.get', p),
  postStory: async (t, p, f) => {
    const content = json(p.content) || {};
    const ref = typeof (content.photo || content.video) === 'string' ? String(content.photo || content.video).replace(/^attach:\/\//, '') : null;
    const upload = (ref && f[ref]) || f.photo || f.video;
    if (!upload) throw badRequest('invalid_input', 'content: {type: "photo", photo: "attach://name"} with the file uploaded');
    const r = await bot.callMethod(t, 'stories.post', { business_connection_id: p.business_connection_id, caption: p.caption, everyone: true }, upload);
    return { chat: { id: 0, type: 'private' }, id: r.id };
  },
  sendVideoNote: (t, p, f) => publish(t, p, f, 'video_note'),
  // a photo or video behind a price in coins (star_count = the price); one item per post
  sendPaidMedia: async (t, p, f) => {
    const media = json(p.media);
    const item = Array.isArray(media) ? media[0] : media;
    if (!item || !['photo', 'video'].includes(item.type) || (Array.isArray(media) && media.length !== 1)) {
      throw badRequest('invalid_input', 'media: one {type: "photo" | "video", media: file_id or "attach://name"}');
    }
    const ref = String(item.media || '');
    const upload = ref.startsWith('attach://') ? f[ref.slice(9)] : null;
    if (ref.startsWith('attach://') && !upload) throw badRequest('file_required', 'attached file not found in the request');
    return message(await bot.callMethod(t, 'paid.send', {
      ...p, price: Number(p.star_count), file_id: upload ? undefined : ref, caption: formatText(p.caption, p.parse_mode),
    }, upload));
  },
  // channel promotions (Hushavia's boosts): what this person paid for in the chat
  getUserChatBoosts: async (t, p) => {
    const r = await bot.callMethod(t, 'chats.boosts', { chat_id: p.chat_id });
    return { boosts: r.boosts.filter((b) => b.source.user && Number(b.source.user.id) === Number(p.user_id)) };
  },
  // coins from the owner's monthly gift budget (Hushavia)
  sendCoinGift: (t, p) => bot.callMethod(t, 'gifts.send', { user_id: p.user_id, amount: Number(p.amount), note: p.text }),
  // invite links
  createChatInviteLink: async (t, p) => inviteShape(t, await bot.callMethod(t, 'chats.invite.create', p)),
  revokeChatInviteLink: async (t, p) => inviteShape(t, await bot.callMethod(t, 'chats.invite.revoke', p)),
  exportChatInviteLink: (t, p) => bot.callMethod(t, 'chats.invite.primary', p),
  // group settings
  setChatPhoto: (t, p, f) => bot.callMethod(t, 'chats.photo', p, f.photo),
  deleteChatPhoto: (t, p) => bot.callMethod(t, 'chats.photo', { ...p, remove: true }),
  setChatPermissions: async (t, p) => {
    // Hushavia's switches: media, voice, polls, stickers, links. Each one follows the Classic fields that belong to it
    const perms = classicLimits(json(p.permissions) || {});
    await bot.callMethod(t, 'chats.permissions', { chat_id: p.chat_id, permissions: perms });
    return true;
  },
  forwardMessage: async (t, p) => message(await bot.callMethod(t, 'messages.forward', p)),
  copyMessage: (t, p) => bot.callMethod(t, 'messages.copy', p),
  pinChatMessage: (t, p) => bot.callMethod(t, 'messages.pin', p),
  unpinChatMessage: (t, p) => bot.callMethod(t, 'messages.unpin', p),
  getChat: async (t, p) => ({
    ...(await bot.callMethod(t, 'chats.get', p).then(async (c) => (c.type === 'private' ? { ...c, ...(await classicChat(c, botIdOf(t), new Map())) }
      : { ...c, id: toGroupId(c.id), type: c.type === 'group' ? 'supergroup' : c.type, permissions: c.permissions ? classicPerms(c.permissions) : undefined }))),
    accent_color_id: 0,
    max_reaction_count: 11,
    accepted_gift_types: { unlimited_gifts: false, limited_gifts: false, unique_gifts: false, premium_subscription: false, gifts_from_channels: false },
  }),
  getChatMember: async (t, p) => member(await bot.callMethod(t, 'chats.member', p), p.user_id),
  getChatMemberCount: (t, p) => bot.callMethod(t, 'chats.member-count', p),
  banChatMember: (t, p) => bot.callMethod(t, 'chats.ban', p),
  kickChatMember: (t, p) => bot.callMethod(t, 'chats.ban', p),
  unbanChatMember: (t, p) => bot.callMethod(t, 'chats.unban', p),
  restrictChatMember: async (t, p) => {
    // can_send_messages false = muted until until_date (none = for good). Otherwise the other fields limit
    // what they may send (media, voice, polls, stickers, links); everything allowed lifts mute and limits.
    const perms = json(p.permissions) || {};
    const limits = classicLimits(perms);
    if (typeof perms.can_send_messages !== 'boolean' && !Object.keys(limits).length) {
      throw badRequest('invalid_permissions', 'Set can_send_messages or the can_send_* fields');
    }
    const until = Number(p.until_date) || 0;
    const left = until ? Math.max(1, Math.ceil((until * 1000 - Date.now()) / 60000)) : 0;
    const mute = perms.can_send_messages === false;
    if (mute) return bot.callMethod(t, 'chats.restrict', { chat_id: p.chat_id, user_id: p.user_id, minutes: left || 525600 });
    if (perms.can_send_messages === true) await bot.callMethod(t, 'chats.restrict', { chat_id: p.chat_id, user_id: p.user_id, minutes: 0 });
    await bot.callMethod(t, 'chats.limit', { chat_id: p.chat_id, user_id: p.user_id, limits: Object.keys(limits).length ? limits : { media: true, voice: true, polls: true, stickers: true, links: true }, minutes: left > 525600 ? 0 : left });
    return true;
  },
  leaveChat: (t, p) => bot.callMethod(t, 'chats.leave', p),
  getChatAdministrators: async (t, p) => (await bot.callMethod(t, 'chats.admins', p)).map(r => member(r)),
  approveChatJoinRequest: (t, p) => bot.callMethod(t, 'chats.join-request', { ...p, approve: true }),
  declineChatJoinRequest: (t, p) => bot.callMethod(t, 'chats.join-request', { ...p, approve: false }),
  setMessageReaction: (t, p) => {
    const r = json(p.reaction);
    const first = Array.isArray(r) && r[0] ? r[0].emoji : null;
    return bot.callMethod(t, 'messages.react', { chat_id: p.chat_id, message_id: p.message_id, emoji: first });
  },
  editMessageCaption: async (t, p) => message(await bot.callMethod(t, 'messages.edit-caption', { ...p, text: formatText(p.caption, p.parse_mode) })),
  sendContact: async (t, p) => message(await bot.callMethod(t, 'contacts.send', p)),
  getChatMembersCount: (t, p) => bot.callMethod(t, 'chats.member-count', p),
  getFile: async (t, p) => {
    const b = await bot.authenticate(t);
    const m = await media.getAccessible(b.user_id, p.file_id);
    return { file_id: String(m.id), file_unique_id: uniq(m.id), file_size: Number(m.size_bytes), file_path: `media/${m.id}/${encodeURIComponent(m.original_name || 'file')}` };
  },
};

const methodNames = new Map(Object.keys(MAP).map((name) => [name.toLowerCase(), name]));

const botIdOf = (token) => Number((/^(?:hsv|tlv)_(\d+)_/.exec(token) || [])[1] || 0);

/** Checks a token before anything else is read from the request (used before file uploads). */
async function checkToken(rawToken) {
  await bot.authenticate(toHushaviaToken(rawToken));
}

async function call(rawToken, method, params = {}, files = {}) {
  const token = toHushaviaToken(rawToken);
  const canonical = methodNames.get(String(method).toLowerCase());
  const fn = canonical && MAP[canonical];
  if (!fn) throw new AppError(404, 'method_not_found', `Not Found: method ${method} is not available on Hushavia yet`);
  const botId = botIdOf(token);
  await bot.authenticate(token); // a bad token is "Unauthorized" before anything else
  const p = common(params);
  // a business reply names the customer (or the chat); the business connection checks it, not the bot's own chats
  if (p.chat_id !== undefined && !p.business_connection_id) p.chat_id = await resolveChatId(p.chat_id, botId);
  if (p.from_chat_id !== undefined) p.from_chat_id = await resolveChatId(p.from_chat_id, botId);
  const result = await fn(token, p, files || {});
  return canonical === 'getChat' ? result : mapIds(result, botId);
}

/** For GET {base}/file/bot<token>/media/<id>/<name>: the media row the bot may download. */
async function fileFor(rawToken, filePath) {
  const b = await bot.authenticate(toHushaviaToken(rawToken));
  const id = /^media\/(\d+)/.exec(String(filePath || ''));
  if (!id) throw new AppError(404, 'not_found', 'Not Found');
  const m = await media.getAccessible(b.user_id, id[1]);
  return m;
}

/** Error → classic error body. */
function errorBody(err) {
  const status = err instanceof AppError ? err.status : err.code === 'LIMIT_FILE_SIZE' ? 413 : 500;
  const label = { 400: 'Bad Request', 401: 'Unauthorized', 403: 'Forbidden', 404: 'Not Found', 409: 'Conflict', 413: 'Request Entity Too Large', 429: 'Too Many Requests' }[status] || 'Internal Server Error';
  const msg = status === 500 ? 'Internal Server Error' : `${label}: ${err.message}`;
  const body = { ok: false, error_code: status, description: msg };
  if (err.extra && err.extra.retry_after) body.parameters = { retry_after: err.extra.retry_after };
  return { status, body };
}

module.exports = { publish, toGroupId, fromGroupId, call, fileFor, errorBody, update, message, formatText, toHushaviaToken, toClassicToken, tmpDir: os.tmpdir(), v, checkToken };
