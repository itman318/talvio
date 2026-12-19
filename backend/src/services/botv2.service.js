'use strict';

/**
 * Hushavia Bot API v2 — Hushavia's own bot interface.
 *
 *   POST https://<server>/api/bots/v2/<method>        header  X-Bot-Key: <key>   (or Authorization: Bearer <key>)
 *   JSON, form or multipart (field "file")             →  { ok: true, data } | { ok: false, error: { code, message } }
 *
 * Words used everywhere: conversation (`to`), person, message, event, buttons (under a message),
 * keyboard (instead of the phone keyboard), press (a button was tapped), search (inline mode), hook (webhook).
 *
 * Methods
 *   profile.get · profile.update {name, description, app_url}
 *   events.poll {after, wait, max} · hook.set {url, secret?} · hook.remove {drop_pending} · hook.status
 *   message.send {to, text, reply_to, topic, silent, buttons, keyboard, keyboard_once, keyboard_hint, hide_keyboard}
 *   message.photo / message.file (multipart "file", text = caption) · message.edit {to, message, text, buttons}
 *   message.buttons {to, message, buttons} · message.delete · message.pin · message.unpin {to, message}
 *   message.forward {to, from, message} · poll.send {to, question, options, anonymous, multiple, quiz, closes_in}
 *   poll.stop {to, message} · message.edit / message.buttons accept inline_message_id from a press
 *   place.send {to, lat, lng, title} · activity.show {to, activity: typing|photo|video|file|voice|sticker}
 *   button.reply {press, notice, alert, link} · commands.set {commands: [{name, about}]} · commands.get · commands.clear
 *   conversation.get {to} · conversation.member {to, person} · conversation.size {to}
 *   inline.reply {search, results: [{id, title, subtitle, text, image, buttons}]}
 *
 * Events (events.poll / hook): { event_id, kind, at, … }
 *   message      → message: { id, conversation, author, sent_at, text, reply_to, topic, attachment, place }
 *   button_press → press: { id, data, message_id, conversation, author }
 *   inline_search→ search: { id, query, author }
 *   app_data     → app_data: { data, button, conversation, author }
 *   member_joined→ member_joined: { conversation, people }      member_left → member_left: { conversation, person }
 *   join_request → join_request: { conversation, person }        (answer with join.answer)
 * Files: file.get {file} → { file, name, size, mime, url } — download the url with the same X-Bot-Key header.
 * Hooks are signed: X-Hushavia-Signature: sha256=HEX(HMAC_SHA256(secret, raw body)), plus X-Hushavia-Event-Id.
 */
const crypto = require('crypto');
const db = require('../db');
const botService = require('./bot.service');
const { AppError, badRequest } = require('../utils/errors');

// ------------------------------------------------------------------ v1 → v2 shapes
function person(u) {
  if (!u) return null;
  return { id: u.id, name: `${u.first_name || ''} ${u.last_name || ''}`.trim(), username: u.username || null, bot: !!u.is_bot };
}

function conversation(c) {
  if (!c) return null;
  const kind = c.type === 'private' ? 'direct' : c.type;
  return { id: c.id, kind, title: c.title || `${c.first_name || ''} ${c.last_name || ''}`.trim() || (c.username ? `@${c.username}` : '') };
}

const iso = (unixSec) => (unixSec ? new Date(unixSec * 1000).toISOString() : null);
/** An invite link as native v2 shows it. */
const invite = (r) => ({ link: r.invite_link, name: r.name || null, joined: r.joined, limit: r.member_limit ?? null,
  expires_at: iso(r.expire_date), revoked: r.is_revoked, expired: r.is_expired });

function message(m) {
  if (!m || typeof m !== 'object') return m;
  const file = m.photo || m.video || m.voice || m.audio || m.document || m.video_note;
  const kind = m.photo ? 'photo' : m.video ? 'video' : m.voice ? 'voice' : m.audio ? 'audio' : m.document ? 'file' : m.video_note ? 'round_video' : null;
  return {
    id: m.message_id,
    conversation: conversation(m.chat),
    author: person(m.from),
    sent_at: iso(m.date),
    text: m.text || m.caption || '',
    reply_to: m.reply_to_message ? m.reply_to_message.message_id : null,
    topic: m.message_thread_id || null,
    ...(m.poll ? { poll: m.poll } : {}),
    album: m.media_group_id || null,
    attachment: file ? { kind, file_id: file.file_id, size: file.file_size, mime: file.mime_type, name: file.file_name || null } : null,
    place: m.location ? { lat: m.location.latitude, lng: m.location.longitude,
      ...(m.location.live_period != null ? { live_until: iso(m.date + m.location.live_period) } : {}) } : null,
    ...(m.dice ? { dice: { emoji: m.dice.emoji, value: m.dice.value } } : {}),
    ...(m.sticker ? { sticker: { sticker: m.sticker.file_id, emoji: m.sticker.emoji || null, pack: m.sticker.pack } } : {}),
    ...(m.effect_id ? { effect: m.effect_id } : {}),
    ...(m.paid_media ? { paid: { price: m.paid_media.price, payload: m.paid_media.payload || null } } : {}),
  };
}

/** A stored update (v1 shape) as a v2 event. */
function event(update, at) {
  const base = { event_id: Number(update.update_id), at: at ? new Date(at).toISOString() : new Date().toISOString() };
  if (update.poll) return { ...base, kind: 'poll', poll: update.poll };
  if (update.poll_answer) return { ...base, kind: 'poll_answer', poll_answer: update.poll_answer };
  if (update.callback_query) {
    const q = update.callback_query;
    return {
      ...base,
      kind: 'button_press',
      press: { id: q.id, data: q.data, ...(q.inline_message_id ? { inline_message_id: q.inline_message_id } : {}), message_id: q.message ? q.message.message_id : null, conversation: q.message ? conversation(q.message.chat) : null, author: person(q.from) },
    };
  }
  if (update.inline_query) {
    const q = update.inline_query;
    return { ...base, kind: 'inline_search', search: { id: q.id, query: q.query, author: person(q.from) } };
  }
  if (update.chat_join_request) {
    const r = update.chat_join_request;
    return { ...base, kind: 'join_request', join_request: { conversation: conversation(r.chat), person: person(r.from) } };
  }
  if (update.message && update.message.new_chat_members) {
    return { ...base, kind: 'member_joined', member_joined: { conversation: conversation(update.message.chat), people: update.message.new_chat_members.map(person) } };
  }
  if (update.message && update.message.left_chat_member) {
    return { ...base, kind: 'member_left', member_left: { conversation: conversation(update.message.chat), person: person(update.message.left_chat_member) } };
  }
  if (update.message && update.message.web_app_data) {
    const m = update.message;
    return { ...base, kind: 'app_data', app_data: { data: m.web_app_data.data, button: m.web_app_data.button_text || '', conversation: conversation(m.chat), author: person(m.from) } };
  }
  if (update.message) return { ...base, kind: 'message', message: message(update.message) };
  if (update.chat_boost) return { ...base, kind: 'boost', boost: { conversation: conversation(update.chat_boost.chat), ...boost(update.chat_boost.boost) } };
  if (update.purchased_paid_media) {
    const x = update.purchased_paid_media;
    return { ...base, kind: 'paid_purchase', paid_purchase: { person: person(x.from), payload: x.paid_media_payload || null, message: x.message_id, amount: x.amount } };
  }
  if (update.business_connection) return { ...base, kind: 'business_connection', business_connection: businessConnection(update.business_connection) };
  if (update.business_message) {
    return { ...base, kind: 'business_message', business_message: { connection: update.business_message.business_connection_id, message: message(update.business_message) } };
  }
  return { ...base, kind: 'unknown' };
}

/** A channel promotion as native v2 shows it. */
function boost(b) {
  return { id: b.boost_id, by: b.source && b.source.user ? person(b.source.user) : null, days: b.days, coins: b.coins, added_at: iso(b.add_date), ends_at: iso(b.expiration_date) };
}

/** A business connection as native v2 shows it. */
function businessConnection(c) {
  return { id: c.id, person: person(c.user), private_chat: c.user_chat_id, can_reply: !!c.can_reply, can_post_stories: !!c.can_post_stories,
    enabled: c.is_enabled !== false, since: iso(c.date) };
}

/** Body + headers for a v2 hook delivery. */
function hookRequest(update, secret) {
  const body = JSON.stringify(event(update));
  const sig = crypto.createHmac('sha256', String(secret || '')).update(body).digest('hex');
  return { body, headers: { 'X-Hushavia-Signature': `sha256=${sig}`, 'X-Hushavia-Event-Id': String(update.update_id) } };
}

// ------------------------------------------------------------------ v2 → v1 params
function parseJson(x) {
  if (typeof x !== 'string') return x;
  try {
    return JSON.parse(x);
  } catch (_) {
    throw badRequest('invalid_input', 'buttons / keyboard / results must be JSON');
  }
}

/** [[{label, data | link | app | copy}]] → inline keyboard */
function buttons(raw) {
  const rows = parseJson(raw);
  if (rows === null || rows === undefined) return undefined;
  if (!Array.isArray(rows)) throw badRequest('invalid_buttons', 'buttons must be rows: [[{label, data}]]');
  return {
    inline_keyboard: rows.map((row) => (Array.isArray(row) ? row : [row]).map((b) => {
      const out = { text: b && b.label };
      if (b && b.data !== undefined) out.callback_data = String(b.data);
      else if (b && b.inline !== undefined) out[b.current_chat ? 'switch_inline_query_current_chat' : 'switch_inline_query'] = String(b.inline);
      else if (b && b.link) out.url = b.link;
      else if (b && b.app) out.web_app = { url: b.app };
      else if (b && b.copy !== undefined) out.copy_text = { text: String(b.copy) };
      return out;
    })),
  };
}

/** [["Yes", "No"], [{label: "Send my place", share_location: true}]] → reply keyboard */
function keyboard(raw, p) {
  const rows = parseJson(raw);
  if (!Array.isArray(rows)) throw badRequest('invalid_keyboard', 'keyboard must be rows of labels');
  return {
    keyboard: rows.map((row) => (Array.isArray(row) ? row : [row]).map((b) => (typeof b === 'string' ? { text: b } : { text: b && b.label, request_location: !!(b && b.share_location) }))),
    one_time_keyboard: p.keyboard_once === true || p.keyboard_once === 'true',
    ...(p.keyboard_hint ? { input_field_placeholder: p.keyboard_hint } : {}),
  };
}

function markup(p) {
  if (p.hide_keyboard === true || p.hide_keyboard === 'true') return { remove_keyboard: true };
  if (p.keyboard !== undefined) return keyboard(p.keyboard, p);
  return buttons(p.buttons);
}

const ACTIVITIES = { typing: 'typing', photo: 'uploading_photo', video: 'uploading_video', file: 'uploading_file', voice: 'recording_voice', sticker: 'choosing_sticker' };

const yes = (x) => x === true || x === 'true';

/** v2 method → [v1 method, v1 params, convert(result)] */
function translate(method, p) {
  const msg = (r) => message(r);
  const send = () => ({
    chat_id: p.to,
    client_id: p.client_id,
    text: p.text,
    caption: p.text,
    reply_to_message_id: p.reply_to,
    message_thread_id: p.topic,
    disable_notification: yes(p.silent),
    reply_markup: markup(p),
    business_connection_id: p.business,
    effect: p.effect,
  });
  switch (method) {
    case 'business.get':
      return ['business.get', { business_connection_id: p.connection }, businessConnection];
    case 'story.post':
      return ['stories.post', { business_connection_id: p.business, caption: p.caption, everyone: yes(p.everyone) }, (r) => r];
    case 'profile.get':
      return ['me', {}, (r) => ({ ...person(r), groups: r.can_join_groups, sees_all_group_messages: r.can_read_all_group_messages, inline: r.supports_inline_queries })];
    case 'profile.update':
      return ['me.set', { name: p.name, description: p.description, menu_url: p.app_url }, () => true];
    case 'events.poll':
      if (p.after !== undefined && (!/^\d+$/.test(String(p.after)) || !Number.isSafeInteger(Number(p.after) + 1))) {
        throw badRequest('invalid_cursor', 'after must be a non-negative integer');
      }
      return ['updates', { offset: p.after !== undefined ? Number(p.after) + 1 : undefined, timeout: p.wait, limit: p.max, allowed_updates: p.allowed_updates }, null];
    case 'hook.remove':
      return ['webhook.delete', { drop_pending_updates: yes(p.drop_pending) }, () => true];
    case 'hook.failed':
      return ['webhook.failed', {}, (r) => r];
    case 'hook.retry':
      return ['webhook.retry', { id: p.id }, (r) => ({ event_id: r.update_id })];
    case 'hook.status':
      return ['webhook.info', {}, (r) => ({ url: r.url || null, pending: r.pending_update_count, allowed_updates: r.allowed_updates, last_error: r.last_error_message || null, last_error_at: iso(r.last_error_date) })];
    case 'message.send':
      return ['messages.send', send(), msg];
    case 'message.photo':
      return ['photos.send', send(), msg];
    case 'message.file':
      return ['files.send', send(), msg];
    case 'message.edit':
      return ['messages.edit', { inline_message_id: p.inline_message_id, chat_id: p.to, message_id: p.message, text: p.text, reply_markup: p.buttons === undefined ? undefined : buttons(p.buttons) || '' }, msg];
    case 'message.buttons':
      return ['messages.edit-buttons', { inline_message_id: p.inline_message_id, chat_id: p.to, message_id: p.message, reply_markup: buttons(p.buttons) || '' }, msg];
    case 'message.delete':
      return ['messages.delete', { chat_id: p.to, message_id: p.message }, () => true];
    case 'message.pin':
      return ['messages.pin', { chat_id: p.to, message_id: p.message }, () => true];
    case 'message.unpin':
      return ['messages.unpin', { chat_id: p.to, message_id: p.message }, () => true];
    case 'message.forward':
      return ['messages.forward', { message_thread_id: p.topic, chat_id: p.to, from_chat_id: p.from, message_id: p.message }, msg];
    case 'poll.stop':
      return ['polls.stop', { chat_id: p.to, message_id: p.message }, null];
    case 'poll.send': {
      const quiz = parseJson(p.quiz);
      return ['polls.send', {
        chat_id: p.to,
        message_thread_id: p.topic,
        reply_to_message_id: p.reply_to,
        disable_notification: yes(p.silent),
        question: p.question,
        options: parseJson(p.options),
        is_anonymous: p.anonymous === undefined ? undefined : yes(p.anonymous),
        allows_multiple_answers: yes(p.multiple),
        type: quiz ? 'quiz' : undefined,
        correct_option_id: quiz ? quiz.correct : undefined,
        explanation: quiz ? quiz.explanation : undefined,
        open_period: p.closes_in,
        reply_markup: buttons(p.buttons),
      }, msg];
    }
    case 'place.send':
      return ['locations.send', { message_thread_id: p.topic, disable_notification: yes(p.silent), chat_id: p.to, latitude: p.lat, longitude: p.lng, title: p.title, live_minutes: p.live_minutes, reply_to_message_id: p.reply_to, reply_markup: markup(p), client_id: p.client_id }, msg];
    case 'place.update':
      return ['locations.live.edit', { chat_id: p.to, message_id: p.message, latitude: p.lat, longitude: p.lng, heading: p.heading, horizontal_accuracy: p.accuracy }, msg];
    case 'place.stop':
      return ['locations.live.stop', { chat_id: p.to, message_id: p.message }, msg];
    case 'dice.send':
      return ['dice.send', { chat_id: p.to, emoji: p.emoji, message_thread_id: p.topic, disable_notification: yes(p.silent), reply_to_message_id: p.reply_to, reply_markup: markup(p), client_id: p.client_id }, msg];
    case 'conversation.title':
      return ['chats.title', { chat_id: p.to, title: p.title }, () => true];
    case 'conversation.description':
      return ['chats.description', { chat_id: p.to, description: p.description }, () => true];
    case 'conversation.photo':
      return ['chats.photo', { chat_id: p.to, remove: yes(p.remove) }, () => true];
    case 'conversation.permissions':
      return ['chats.permissions', { chat_id: p.to, permissions: parseJson(p.permissions) }, (r) => r];
    case 'member.limit': {
      const limits = {};
      for (const k of ['media', 'voice', 'polls', 'stickers', 'links']) if (p[k] !== undefined) limits[k] = yes(p[k]);
      return ['chats.limit', { chat_id: p.to, user_id: p.person, limits, minutes: p.minutes }, (r) => r];
    }
    case 'gift.send':
      return ['gifts.send', { user_id: p.person, amount: p.amount, note: p.note }, (r) => ({ id: r.gift_id, person: r.user_id, amount: r.amount, sent_at: iso(r.date), budget_left: r.budget_left })];
    case 'gift.budget':
      return ['gifts.budget', {}, (r) => r];
    case 'paid.send':
      return ['paid.send', { chat_id: p.to, file_id: p.file_id, price: p.price, payload: p.payload, caption: p.text, message_thread_id: p.topic, disable_notification: yes(p.silent), reply_to_message_id: p.reply_to, reply_markup: markup(p) }, msg];
    case 'paid.buyers':
      return ['paid.buyers', { message_id: p.message }, (r) => ({ buyers: r.map((b) => ({ person: person(b.user), amount: b.amount, paid_at: iso(b.date) })) })];
    case 'conversation.boosts':
      return ['chats.boosts', { chat_id: p.to }, (r) => ({ promoted_until: iso(r.promoted_until), boosts: r.boosts.map(boost) })];
    case 'person.photos':
      return ['users.photos', { user_id: p.person }, (r) => r];
    case 'sticker.pack.create':
      return ['stickers.pack.create', { title: p.title, name: p.name }, (r) => r];
    case 'sticker.pack.get':
      return ['stickers.pack.get', { pack: p.pack }, (r) => r];
    case 'sticker.pack.delete':
      return ['stickers.pack.delete', { pack: p.pack }, () => true];
    case 'sticker.add':
      return ['stickers.add', { pack: p.pack, emoji: p.emoji }, (r) => r];
    case 'sticker.remove':
      return ['stickers.remove', { sticker: p.sticker }, () => true];
    case 'sticker.send':
      return ['stickers.send', { chat_id: p.to, sticker: p.sticker, message_thread_id: p.topic, disable_notification: yes(p.silent), reply_to_message_id: p.reply_to, reply_markup: markup(p), client_id: p.client_id }, msg];
    case 'invite.create':
      return ['chats.invite.create', { chat_id: p.to, name: p.name, expire_hours: p.expire_hours, usage_limit: p.limit }, invite];
    case 'invite.list':
      return ['chats.invite.list', { chat_id: p.to }, (r) => ({ primary: r.primary, links: r.links.map(invite) })];
    case 'invite.revoke':
      return ['chats.invite.revoke', { chat_id: p.to, invite_link: p.link }, invite];
    case 'invite.primary':
      return ['chats.invite.primary', { chat_id: p.to }, (link) => ({ link })];
    case 'activity.show':
      return ['chat.action', { chat_id: p.to, action: ACTIVITIES[p.activity] || 'typing', business_connection_id: p.business }, () => true];
    case 'button.reply':
      return ['buttons.answer', { callback_query_id: p.press, text: p.notice, show_alert: yes(p.alert), url: p.link }, () => true];
    case 'commands.set': {
      const list = parseJson(p.commands);
      if (!Array.isArray(list)) throw badRequest('invalid_commands', 'commands: [{name, about}]');
      return ['commands.set', { commands: list.map((c) => ({ command: c && c.name, description: c && c.about })) }, () => true];
    }
    case 'commands.get':
      return ['commands.get', {}, (r) => r.map((c) => ({ name: c.command, about: c.description }))];
    case 'commands.clear':
      return ['commands.delete', {}, () => true];
    case 'conversation.get':
      return ['chats.get', { chat_id: p.to }, (r) => ({ ...conversation(r), description: r.description || '', ...(r.permissions ? { permissions: r.permissions } : {}), ...(r.invite_link ? { invite_link: r.invite_link } : {}) })];
    case 'conversation.member':
      return ['chats.member', { chat_id: p.to, user_id: p.person }, (r) => ({ role: { creator: 'owner', administrator: 'admin', member: 'member' }[r.status] || 'not_member', person: person(r.user), ...(r.rights ? { rights: r.rights, editable: r.can_be_edited } : {}), ...(r.limits ? { limits: r.limits } : {}) })];
    case 'conversation.size':
      return ['chats.member-count', { chat_id: p.to }, (n) => ({ members: n })];
    case 'member.promote': {
      const { RIGHTS } = require('./chat.service');
      const requested = parseJson(p.rights);
      if (!requested || typeof requested !== 'object' || Array.isArray(requested) ||
          !Object.values(requested).includes(true) ||
          Object.entries(requested).some(([k, value]) => !RIGHTS.includes(k) || typeof value !== 'boolean')) {
        throw badRequest('invalid_rights', 'Specify named boolean permissions with at least one enabled');
      }
      // setMemberRole historically defaults missing permissions to true.
      const rights = Object.fromEntries(RIGHTS.map(k => [k, requested[k] === true]));
      return ['chats.promote', { chat_id: p.to, user_id: p.person, role: 'admin', rights }, () => true];
    }
    case 'member.demote':
      return ['chats.promote', { chat_id: p.to, user_id: p.person, role: 'member' }, () => true];
    case 'member.remove':
      return ['chats.ban', { chat_id: p.to, user_id: p.person }, () => true];
    case 'member.allow-back':
      return ['chats.unban', { chat_id: p.to, user_id: p.person }, () => true];
    case 'member.mute':
      if (p.minutes !== undefined && !/^(0|[1-9][0-9]{0,5})$/.test(String(p.minutes))) {
        throw badRequest('invalid_minutes', 'Use a non-negative integer, 0 to unmute');
      }
      return ['chats.restrict', { chat_id: p.to, user_id: p.person, minutes: p.minutes === undefined ? 60 : p.minutes }, () => true];
    case 'conversation.leave':
      return ['chats.leave', { chat_id: p.to }, () => true];
    case 'conversation.admins':
      return ['chats.admins', { chat_id: p.to }, (r) => ({ admins: r.map((a) => ({ role: a.status === 'creator' ? 'owner' : 'admin', person: person(a.user), ...(a.rights ? { rights: a.rights, editable: a.can_be_edited } : {}) })) })];
    case 'join.answer':
      return ['chats.join-request', { chat_id: p.to, user_id: p.person, approve: yes(p.approve) }, () => true];
    case 'message.react':
      return ['messages.react', { chat_id: p.to, message_id: p.message, emoji: p.emoji || null }, () => true];
    case 'contact.send':
      return ['contacts.send', { chat_id: p.to, name: p.name, phone: p.phone, email: p.email, reply_to_message_id: p.reply_to }, msg];
    case 'inline.reply': {
      const results = parseJson(p.results);
      if (!Array.isArray(results)) throw badRequest('invalid_results', 'results: [{id, title, text}]');
      return ['inline.answer', {
        inline_query_id: p.search,
        results: results.map((r) => ({ id: r && r.id, title: r && r.title, description: r && r.subtitle, text: r && r.text, thumb_url: r && r.image, reply_markup: r && r.buttons ? buttons(r.buttons) : undefined })),
      }, () => true];
    }
    default:
      return null;
  }
}

/** Runs a v2 method for the bot with this key. */
async function call(key, method, params = {}, file = null) {
  if (method === 'invoice.create' || method === 'invoice.get' || method === 'invoice.refund') {
    const bot = await botService.authenticate(key);
    return require('./botplatform.service').invoice(bot, method, params);
  }
  if (method === 'login.exchange') {
    const bot = await botService.authenticate(key);
    return require('./login.service').exchange(bot, params); // eslint-disable-line global-require
  }
  if (method === 'file.get') {
    const b = await botService.authenticate(key);
    const m = await require('./media.service').getAccessible(b.user_id, params.file); // eslint-disable-line global-require
    const base = require('../config').publicUrl || ''; // eslint-disable-line global-require
    return { file: String(m.id), name: m.original_name || null, size: Number(m.size_bytes), mime: m.mime, url: `${base}/api/bots/v2/file/${m.id}` };
  }
  if (method === 'hook.set') {
    // own handling: v2 hooks are signed, so a secret always exists
    await botService.authenticate(key);
    const secret = params.secret ? String(params.secret) : crypto.randomBytes(24).toString('hex');
    await botService.callMethod(key, 'webhook.set', { url: params.url, secret_token: secret, allowed_updates: params.allowed_updates, drop_pending_updates: yes(params.drop_pending), api_version: 'v2' });
    return { url: params.url || null, secret };
  }
  if (['message.video', 'message.audio', 'message.voice', 'message.album', 'message.replace', 'message.round_video'].includes(method)) {
    const field = method === 'message.round_video' ? 'video_note' : method.slice(8);
    const { publish } = require('./botclassic.service');
    const p = {
      chat_id: params.to, message_id: params.message, caption: params.text, duration: params.duration,
      client_id: params.client_id, reply_to_message_id: params.reply_to, message_thread_id: params.topic,
      disable_notification: yes(params.silent), reply_markup: markup(params), media: params.media,
    };
    if (field === 'replace' && file) {
      const part = parseJson(params.media);
      p.media = { ...part, media: 'attach://file' };
    } else if (field !== 'album' && field !== 'replace') {
      p[field] = params.file_id;
    }
    const files = field === 'album' ? file || {} : file ? { file } : {};
    const result = await publish(key, p, files, field, true);
    return field === 'album' ? result.map(message) : message(result);
  }
  const t = translate(method, params);
  if (!t) throw new AppError(404, 'unknown_method', `Unknown method "${method}" — see the Hushavia Bot API v2 docs`);
  const [v1, p1, convert] = t;
  for (const k of Object.keys(p1)) if (p1[k] === undefined) delete p1[k];
  const result = await botService.callMethod(key, v1, p1, file);
  if (method === 'events.poll') {
    const rows = await db.many('SELECT id, created_at FROM bot_updates WHERE id = ANY($1::bigint[])', [result.map((u) => u.update_id)]);
    const at = new Map(rows.map((r) => [Number(r.id), r.created_at]));
    return { events: result.map((u) => event(u, at.get(Number(u.update_id)))) };
  }
  return convert ? convert(result) : result;
}

module.exports = { call, event, message, hookRequest };
