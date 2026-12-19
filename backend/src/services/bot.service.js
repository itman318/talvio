'use strict';

/**
 * Bots & mini apps — the Hushavia Bot API (POST /api/bot/v1/<method>, token in the Authorization header).
 *
 *   POST https://your-server/api/bot/v1/<method>   Authorization: Bearer <TOKEN>   (JSON, form or multipart)
 *   → { ok: true, data } | { ok: false, error: { code, message } }
 *
 * Methods: me, updates (long polling), webhook.set, webhook.delete, webhook.info,
 * messages.send, photos.send, files.send, messages.edit, messages.edit-buttons, messages.delete,
 * buttons.answer, commands.set, commands.get, commands.delete, chats.get.
 *
 * Updates: message (private chats; groups → commands, @mentions and replies unless privacy is off),
 * callback_query (inline buttons), web_app_data (mini app sent data).
 *
 * Mini apps: a web_app button opens the URL inside the app with `#hushaviaData=<init data>`.
 * Verify it on your server:  secret = HMAC_SHA256(key="HushaviaMiniApp", msg=SHA256_HEX(bot_token))
 *                           hash   = HEX(HMAC_SHA256(key=secret, msg=data_check_string))
 * where data_check_string = all fields except hash, sorted, "key=value" joined by "\n".
 */
const crypto = require('crypto');
const { cut } = require('../utils/text');
const { EventEmitter } = require('events');
const db = require('../db');
const bus = require('../bus');
const settings = require('./settings.service');
const userService = require('./user.service');
const chatService = require('./chat.service');
const rateLimit = require('../utils/rateLimit');
const v = require('../utils/validate');
const { randomToken, sha256 } = require('../utils/crypto');
const { AppError, badRequest, forbidden, notFound, conflict, unauthorized, tooMany } = require('../utils/errors');

const USERNAME_RE = /^[A-Za-z][A-Za-z0-9_]{1,28}bot$/i;
const MAX_UPDATES_KEPT = 1000;
const waiters = new EventEmitter();
waiters.setMaxListeners(0);

function iso(d) {
  return d ? new Date(d).toISOString() : null;
}
const unix = (d) => Math.floor(new Date(d).getTime() / 1000);

// ------------------------------------------------------------------ bot management (owner side)
function serializeBot(u, b, { pending = 0 } = {}) {
  return {
    id: u.id,
    name: u.first_name,
    username: u.username,
    about: b.about,
    commands: b.commands || [],
    menu_url: b.menu_url,
    inline_placeholder: b.inline_placeholder || null,
    group_privacy: b.group_privacy,
    login_origins: b.login_origins || [],
    status: b.status,
    disabled_reason: b.disabled_reason,
    webhook_url: b.webhook_url,
    webhook_error: b.webhook_error,
    pending_updates: pending,
    avatar_url: userService.avatarUrl(u.avatar_media_id),
    created_at: iso(b.created_at),
    last_used_at: iso(b.last_used_at),
  };
}

/** The same token written "<id>:<secret>" — what classic bot libraries expect (Hushavia Bot API — Classic). */
function classicToken(token) {
  const m = /^(?:hsv|tlv)_(\d+)_([A-Za-z0-9]+)$/.exec(String(token || ''));
  return m ? `${m[1]}:${m[2]}` : null;
}

function newToken(botId) {
  return `hsv_${botId}_${randomToken(24).replace(/[^A-Za-z0-9]/g, '').slice(0, 32)}`;
}

async function createBot(ownerId, body = {}) {
  await settings.requireFeature('feature_bots', 'Bots');
  const name = v.str(body.name, { field: 'name', min: 1, max: 64, required: true });
  const username = String(body.username || '').trim().replace(/^@/, '');
  if (!USERNAME_RE.test(username)) throw badRequest('invalid_username', 'Bot username must be 3–32 letters/numbers and end with "bot", e.g. weather_bot');
  await chatService.assertNotReserved(username);
  if (await chatService.usernameTaken(username)) throw conflict('username_taken', 'This username is taken');
  const max = await settings.get('max_bots_per_user');
  const n = await db.one('SELECT count(*)::int AS n FROM bots WHERE owner_id = $1', [ownerId]);
  if (n.n >= max) throw forbidden('too_many_bots', `You can have up to ${max} bots`);
  rateLimit.enforce(`bot:new:${ownerId}`, 5, 60 * 60 * 1000, 'You created too many bots. Try again later.');
  const { user, token } = await db.tx(async (c) => {
    const u = (await c.query(
      `INSERT INTO users (phone, first_name, username, is_bot, privacy_phone, privacy_group_add, privacy_calls)
       VALUES (NULL, $1, $2, TRUE, 'nobody', 'everyone', 'nobody') RETURNING *`,
      [name, username],
    )).rows[0];
    const t = newToken(u.id);
    await c.query(`INSERT INTO bots (user_id, owner_id, token_hash, about, api_version) VALUES ($1, $2, $3, $4, 'v2')`, [
      u.id,
      ownerId,
      sha256(t),
      v.str(body.about, { field: 'about', max: 512 }) || '',
    ]);
    return { user: u, token: t };
  });
  const b = await db.one('SELECT * FROM bots WHERE user_id = $1', [user.id]);
  return { bot: serializeBot(user, b), token, classic_token: classicToken(token) };
}

async function ownedBot(ownerId, botIdRaw) {
  const row = await db.one(
    `SELECT u.*, b.* FROM bots b JOIN users u ON u.id = b.user_id WHERE b.user_id = $1 AND b.owner_id = $2 AND u.status <> 'deleted'`,
    [v.id(botIdRaw, 'bot_id'), ownerId],
  );
  if (!row) throw notFound('bot_not_found', 'Bot not found');
  return row;
}

async function listMyBots(ownerId) {
  const rows = await db.many(
    `SELECT u.*, b.*, (SELECT count(*)::int FROM bot_updates x WHERE x.bot_id = b.user_id) AS pending
     FROM bots b JOIN users u ON u.id = b.user_id WHERE b.owner_id = $1 AND u.status <> 'deleted' ORDER BY b.created_at DESC`,
    [ownerId],
  );
  return rows.map((r) => serializeBot(r, r, { pending: r.pending }));
}

// Owner console returns aggregate counts and delivery metadata only.
async function consoleStats(ownerId, rawId) {
  const bot = await ownedBot(ownerId, rawId);
  const id = bot.user_id;
  rateLimit.enforce(`bot:stats:${ownerId}`, 60, 60000, 'Please wait before refreshing');
  const [audience, daily, delivery, failures] = await Promise.all([
    db.one(`SELECT count(*) FILTER (WHERE c.type='private')::int AS direct,
      count(*) FILTER (WHERE c.type='group')::int AS groups,
      count(*) FILTER (WHERE c.type='channel')::int AS channels
      FROM chat_members cm JOIN chats c ON c.id=cm.chat_id WHERE cm.user_id=$1`, [id]),
    db.many(`WITH days AS (
        SELECT (now() AT TIME ZONE 'UTC')::date - i AS day FROM generate_series(0,6) i
      ), sent AS (
        SELECT (created_at AT TIME ZONE 'UTC')::date AS day, count(*)::int AS n
        FROM messages WHERE sender_id=$1 AND type <> 'system'
          AND created_at >= (((now() AT TIME ZONE 'UTC')::date - 6) AT TIME ZONE 'UTC')
        GROUP BY 1
      ) SELECT to_char(days.day,'YYYY-MM-DD') AS day, coalesce(sent.n,0) AS sent
        FROM days LEFT JOIN sent USING(day) ORDER BY days.day`, [id]),
    db.one(`SELECT (SELECT count(*)::int FROM bot_updates WHERE bot_id=$1) AS pending,
      (SELECT count(*)::int FROM bot_failed_updates WHERE bot_id=$1) AS failed,
      (SELECT min(next_attempt_at) FROM bot_updates WHERE bot_id=$1 AND attempts>0) AS retry_at`, [id]),
    db.many(`SELECT id, attempts, reason, failed_at FROM bot_failed_updates
      WHERE bot_id=$1 ORDER BY id DESC LIMIT 100`, [id]),
  ]);
  return { audience, daily, delivery, failures, status: bot.status, webhook: !!bot.webhook_url,
    last_used_at: bot.last_used_at, error: bot.webhook_error, error_at: bot.webhook_error_at };
}

/** The owner's API log (Console → Logs): counts and timings per method, recent errors. No contents. */
async function consoleLogs(ownerId, rawId) {
  const bot = await ownedBot(ownerId, rawId);
  rateLimit.enforce(`bot:logs:${ownerId}`, 60, 60000, 'Please wait before refreshing');
  return require('./botlog.service').forOwner(bot.user_id); // eslint-disable-line global-require
}

async function consoleRetry(ownerId, rawId, rawEvent) {
  const id = v.id(rawId, 'bot_id');
  const event = v.id(rawEvent, 'event_id');
  rateLimit.enforce(`bot:retry:${ownerId}`, 20, 60000, 'Please wait before retrying');
  const result = await db.tx(async c => {
    const bot = (await c.query(`SELECT b.webhook_url FROM bots b JOIN users u ON u.id=b.user_id
      WHERE b.user_id=$1 AND b.owner_id=$2 AND b.status='active' AND u.status='active'
      FOR UPDATE OF b`, [id, ownerId])).rows[0];
    if (!bot) throw notFound('bot_not_found', 'Active bot not found');
    const moved = await restoreEvent(c, id, event);
    return { update_id: moved.id, webhook: !!bot.webhook_url };
  });
  waiters.emit(`bot:${id}`);
  if (result.webhook) deliverWebhook(id).catch(() => {});
  return { update_id: result.update_id };
}

async function restoreEvent(client, botId, eventId) {
  const restored = (await client.query(`WITH moved AS (
      DELETE FROM bot_failed_updates WHERE bot_id=$1 AND id=$2 RETURNING payload,bot_id)
    INSERT INTO bot_updates(bot_id,payload) SELECT bot_id,payload FROM moved RETURNING id`, [botId, eventId])).rows[0];
  if (!restored) throw notFound('event_not_found', 'Failed event not found');
  return restored;
}

function parseCommands(raw) {
  if (!Array.isArray(raw) || raw.length > 100) throw badRequest('invalid_commands', 'commands must be a list of up to 100 items');
  return raw.map((c) => {
    const command = String((c && c.command) || '').trim().replace(/^\//, '').toLowerCase();
    if (!/^[a-z0-9_]{1,32}$/.test(command)) throw badRequest('invalid_commands', `Invalid command "${command}"`);
    const description = v.str(String((c && c.description) || ''), { field: 'description', min: 1, max: 256 });
    return { command, description };
  });
}

function parseHttpsUrl(raw, field) {
  if (raw === null || raw === '') return null;
  let u;
  try {
    u = new URL(String(raw));
  } catch (_) {
    throw badRequest('invalid_url', `${field} must be a valid https:// URL`);
  }
  if (u.protocol !== 'https:' && !(process.env.NODE_ENV !== 'production' && u.protocol === 'http:')) {
    throw badRequest('invalid_url', `${field} must start with https://`);
  }
  return u.toString().slice(0, 500);
}

async function updateBot(ownerId, botIdRaw, body = {}) {
  const bot = await ownedBot(ownerId, botIdRaw);
  if (body.name !== undefined) {
    await db.query('UPDATE users SET first_name = $2, updated_at = now() WHERE id = $1', [bot.user_id, v.str(body.name, { field: 'name', min: 1, max: 64 })]);
  }
  const about = body.about === undefined ? null : v.str(body.about, { field: 'about', max: 512 }) || '';
  const commands = body.commands === undefined ? null : JSON.stringify(parseCommands(body.commands));
  const menu = body.menu_url === undefined ? undefined : parseHttpsUrl(body.menu_url, 'menu_url');
  const privacy = body.group_privacy === undefined ? null : v.bool(body.group_privacy, 'group_privacy');
  if (body.inline_placeholder !== undefined) {
    // null / '' = inline mode off
    const ph = body.inline_placeholder === null ? null : v.str(String(body.inline_placeholder), { field: 'inline_placeholder', max: 64 }) || null;
    await db.query('UPDATE bots SET inline_placeholder = $2 WHERE user_id = $1', [bot.user_id, ph]);
  }
  await db.query(
    `UPDATE bots SET about = COALESCE($2, about), commands = COALESCE($3::jsonb, commands),
       menu_url = CASE WHEN $4 THEN $5 ELSE menu_url END, group_privacy = COALESCE($6, group_privacy) WHERE user_id = $1`,
    [bot.user_id, about, commands, menu !== undefined, menu === undefined ? null : menu, privacy],
  );
  if (body.avatar_media_id !== undefined) {
    if (body.avatar_media_id === null) {
      await db.query('UPDATE users SET avatar_media_id = NULL, updated_at = now() WHERE id = $1', [bot.user_id]);
    } else {
      // the owner uploads the photo, then gives it to the bot
      const media = await db.one('SELECT * FROM media WHERE id = $1', [v.id(body.avatar_media_id, 'avatar_media_id')]);
      if (!media || Number(media.uploader_id) !== Number(ownerId)) throw notFound('media_not_found', 'Media not found');
      if (!['avatar', 'image'].includes(media.kind)) throw badRequest('invalid_media', 'The bot photo must be an image');
      await db.query('UPDATE media SET is_public = TRUE WHERE id = $1', [media.id]);
      await db.query('UPDATE users SET avatar_media_id = $2, updated_at = now() WHERE id = $1', [bot.user_id, media.id]);
    }
  }
  if (body.login_origins !== undefined) {
    // websites that may use Login with Hushavia through this bot
    await db.query('UPDATE bots SET login_origins = $2 WHERE user_id = $1', [bot.user_id, require('./login.service').parseOrigins(body.login_origins)]); // eslint-disable-line global-require
  }
  if (body.remove_webhook === true) {
    await db.query('UPDATE bots SET webhook_url = NULL, webhook_secret = NULL, webhook_error = NULL WHERE user_id = $1', [bot.user_id]);
  }
  bus.emit('user:updated', { userId: bot.user_id });
  const r = await ownedBot(ownerId, bot.user_id);
  return serializeBot(r, r);
}

async function regenerateToken(ownerId, botIdRaw, { disconnect = false } = {}) {
  const bot = await ownedBot(ownerId, botIdRaw);
  const token = newToken(bot.user_id);
  const changed = await db.one(`UPDATE bots SET token_hash = $2,
    webhook_url = CASE WHEN $4 THEN NULL ELSE webhook_url END,
    webhook_secret = CASE WHEN $4 THEN NULL ELSE webhook_secret END,
    webhook_error = CASE WHEN $4 THEN NULL ELSE webhook_error END,
    webhook_error_at = CASE WHEN $4 THEN NULL ELSE webhook_error_at END
    WHERE user_id = $1 AND owner_id = $3 RETURNING user_id`, [bot.user_id, sha256(token), ownerId, disconnect]);
  if (!changed) throw notFound('bot_not_found', 'Bot not found');
  waiters.emit(`bot:${bot.user_id}`);
  return { token, classic_token: classicToken(token) };
}

async function transferBot(ownerId, botId, targetId) {
  const max = await settings.get('max_bots_per_user');
  await db.tx(async (c) => {
    const target = (await c.query("SELECT id FROM users WHERE id = $1 AND status = 'active' AND NOT is_bot FOR UPDATE", [targetId])).rows[0];
    if (!target || targetId === ownerId) throw badRequest('invalid_owner', 'Choose another active user');
    const { n } = (await c.query('SELECT count(*) AS n FROM bots WHERE owner_id = $1', [targetId])).rows[0];
    if (n >= max) throw badRequest('bot_limit', `The new owner already has ${max} bots`);
    const changed = (await c.query(`UPDATE bots SET owner_id = $2, token_hash = $4, store_category=NULL, accept_coins=false, ownership_version=ownership_version+1, allowed_updates = '{}',
      webhook_url = NULL, webhook_secret = NULL, webhook_error = NULL, webhook_error_at = NULL
      WHERE user_id = $1 AND owner_id = $3 AND user_id <> owner_id RETURNING user_id`,
    [botId, targetId, ownerId, sha256(randomToken(32))])).rows[0];
    if (!changed) throw notFound('bot_not_found', 'Bot not found');
    await c.query('UPDATE users SET is_verified=false WHERE id=$1',[botId]);
    await c.query("UPDATE verify_requests SET status='withdrawn',decided_at=now() WHERE bot_id=$1 AND status='open'",[botId]);
  });
  waiters.emit(`bot:${botId}`);
}

async function checkPolling(bot, client) {
  const sql = 'SELECT webhook_url, status FROM bots WHERE user_id = $1 AND token_hash = $2';
  const args = [bot.user_id, bot.token_hash];
  const row = client ? (await client.query(sql + ' FOR UPDATE', args)).rows[0] : await db.one(sql, args);
  if (!row) throw unauthorized('invalid_token', 'Invalid bot token');
  if (row.status !== 'active') throw forbidden('bot_disabled', 'This bot is disabled');
  if (row.webhook_url) throw new AppError(409, 'webhook_active', 'Webhook active, call deleteWebhook first');
}

async function deleteBot(ownerId, botIdRaw) {
  const bot = await ownedBot(ownerId, botIdRaw);
  await db.tx(async (c) => {
    await c.query(`UPDATE users SET status = 'deleted', username = NULL, first_name = 'Deleted Bot', updated_at = now() WHERE id = $1`, [bot.user_id]);
    await c.query(`UPDATE bots SET status = 'disabled', token_hash = $2, webhook_url = NULL WHERE user_id = $1`, [bot.user_id, sha256(randomToken(32))]);
    await c.query('DELETE FROM bot_updates WHERE bot_id = $1', [bot.user_id]);
  });
  return { ok: true };
}

// ------------------------------------------------------------------ auth for the Bot API
// Short-lived capabilities are bound to the current master key and owner.
// Never accept a capability at file, upload or Classic authentication entry points.
function signCapability(bot, prefix) {
  return crypto.createHmac('sha256', bot.token_hash)
    .update('HushaviaCapability/v1:' + bot.owner_id + ':' + prefix).digest('hex');
}

async function issueLimitedKey(ownerId, id, { scope, minutes } = {}) {
  rateLimit.enforce('bot:cap:' + ownerId, 20, 60000, 'Please wait before creating another key');
  if (!['inspect', 'send'].includes(scope) || ![15, 60, 1440].includes(minutes)) {
    throw badRequest('invalid_scope', 'Choose a supported permission and lifetime');
  }
  const bot = await ownedBot(ownerId, id);
  if (bot.status !== 'active') throw forbidden('bot_disabled', 'This bot is disabled');
  const expires = Math.floor(Date.now() / 1000) + minutes * 60;
  const prefix = ['hcap', bot.user_id, scope, expires, crypto.randomBytes(16).toString('hex')].join('_');
  return { token: prefix + '_' + signCapability(bot, prefix), expires_at: new Date(expires * 1000).toISOString() };
}

async function authenticate(token, method) {
  const invalid = () => unauthorized('invalid_token', 'Invalid bot token');
  if (typeof token !== 'string') throw invalid();
  const cap = /^hcap_([1-9]\d{0,15})_(inspect|send)_(\d{10})_[a-f0-9]{32}_([a-f0-9]{64})$/.exec(token);
  if (!cap && !/^(?:hsv|tlv)_\d+_[A-Za-z0-9]{20,}$/.test(token)) throw invalid();
  const tail = token.slice(4);
  const sql = `SELECT u.*, b.*, u.status AS user_status, o.status AS owner_status
     FROM bots b JOIN users u ON u.id = b.user_id JOIN users o ON o.id = b.owner_id`;
  const row = cap ? await db.one(sql + ' WHERE b.user_id = $1', [cap[1]]) :
    await db.one(sql + ' WHERE b.token_hash = ANY($1::text[]) AND b.user_id = $2',
      [[sha256(`hsv_${tail}`), sha256(`tlv_${tail}`)], Number(tail.split('_')[0])]);
  if (cap) {
    if (!row || Number(cap[3]) <= Date.now() / 1000 ||
        !crypto.timingSafeEqual(Buffer.from(cap[4]), Buffer.from(signCapability(row, token.slice(0, -65))))) throw invalid();
    if (!['me', 'commands.get'].includes(method) && !(cap[2] === 'send' && method === 'messages.send')) {
      throw forbidden('insufficient_scope', 'This key does not allow that operation');
    }
  }
  if (!row || row.user_status === 'deleted') throw unauthorized('invalid_token', 'Invalid bot token');
  if (row.status !== 'active' || row.owner_status !== 'active') {
    throw forbidden('bot_disabled', row.disabled_reason ? `Bot disabled: ${row.disabled_reason}` : 'This bot is disabled');
  }
  // (row.status is the bots.status column — b.* comes after u.*)
  if (!(await settings.get('feature_bots'))) throw forbidden('feature_disabled', 'Bots are turned off right now');
  db.query('UPDATE bots SET last_used_at = now() WHERE user_id = $1', [row.user_id]).catch(() => {});
  require('./botlog.service').authenticated(row.user_id); // eslint-disable-line global-require — the owner's log
  return row;
}

// ------------------------------------------------------------------ updates queue
function botUser(u) {
  return { id: u.id, is_bot: !!u.is_bot, first_name: u.first_name || '', last_name: u.last_name || '', username: u.username || null };
}

function updateFilter(raw) {
  if (raw === undefined) return null;
  let list = raw;
  if (typeof list === 'string') {
    try { list = JSON.parse(list); } catch { list = null; }
  }
  if (!Array.isArray(list) || list.length > 64 || list.some(k => typeof k !== 'string' || !/^[a-z_]{1,64}$/.test(k))) {
    throw badRequest('invalid_updates', 'allowed_updates must be an array of update names');
  }
  return [...new Set(list)];
}

async function enqueue(botId, payload) {
  // Filter only new events, including webhook deliveries. Already queued events stay readable.
  const keys = Object.keys(payload);
  if (payload.callback_query) keys.push('button_press');
  if (payload.inline_query) keys.push('inline_search');
  if (payload.chat_join_request) keys.push('join_request');
  if (payload.message?.web_app_data) keys.push('app_data');
  if (payload.message?.new_chat_members) keys.push('member_joined');
  if (payload.message?.left_chat_member) keys.push('member_left');
  if (payload.chat_boost) keys.push('boost');
  if (payload.purchased_paid_media) keys.push('paid_purchase');
  const r = await db.one(`INSERT INTO bot_updates (bot_id, payload)
    SELECT user_id, $2::jsonb FROM bots WHERE user_id = $1
    AND (cardinality(allowed_updates) = 0 OR allowed_updates && $3::text[]) RETURNING id`,
    [botId, JSON.stringify(payload), keys]);
  if (!r) return null;
  // keep the queue bounded for bots that never read it
  await archiveUpdates('bot_id = $1 AND id <= (SELECT id FROM bot_updates WHERE bot_id = $1 ORDER BY id DESC OFFSET $2 LIMIT 1)', [botId, MAX_UPDATES_KEPT], 'queue_limit');
  waiters.emit(`bot:${botId}`);
  const b = await db.one('SELECT webhook_url FROM bots WHERE user_id = $1', [botId]);
  if (b && b.webhook_url) deliverWebhook(botId).catch(() => {});
  return r.id;
}

async function archiveUpdates(where, args, reason) {
  await db.query(`WITH moved AS (DELETE FROM bot_updates WHERE ${where} RETURNING id,bot_id,payload,attempts,created_at)
    INSERT INTO bot_failed_updates(id,bot_id,payload,attempts,created_at,reason)
    SELECT id,bot_id,payload,attempts,created_at,$${args.length + 1} FROM moved ON CONFLICT(id) DO NOTHING`, [...args,reason]);
}
const delivering = new Set();
/** POSTs queued updates to the bot's webhook one by one; stops at the first failure (retried by the scheduler). */
async function deliverWebhook(botId) {
  if (delivering.has(botId)) return;
  delivering.add(botId);
  try {
    for (;;) {
      const b = await db.one('SELECT webhook_url, webhook_secret, api_version, token_hash FROM bots WHERE user_id = $1 AND status = $2', [botId, 'active']);
      if (!b || !b.webhook_url) return;
      const u = await db.one('SELECT * FROM bot_updates WHERE bot_id = $1 ORDER BY id LIMIT 1', [botId]);
      if (!u || new Date(u.next_attempt_at).getTime() > Date.now()) return;
      try {
        const update = { update_id: Number(u.id), ...u.payload };
        // v2 bots get Hushavia events, signed with their hook secret
        const v2 = b.api_version === 'v2' ? require('./botv2.service').hookRequest({ ...update }, b.webhook_secret) : null; // eslint-disable-line global-require
        // Classic bots get the classic update shape; the secret goes in the header their libraries check
        const cls = b.api_version === 'cls' ? await require('./botclassic.service').update(update, botId) : null; // eslint-disable-line global-require
        const secretHeaders = b.webhook_secret
          ? { 'X-Hushavia-Webhook-Secret': b.webhook_secret, ...(cls ? { 'X-Telegram-Bot-Api-Secret-Token': b.webhook_secret } : {}) }
          : {};
        // the hook address is chosen by the bot's owner: never the server itself or its private network
        if (!(await db.one('SELECT 1 FROM bots WHERE user_id = $1 AND token_hash = $2 AND webhook_url = $3', [botId, b.token_hash, b.webhook_url]))) return;
        const res = await require('../utils/safeFetch').safeFetch(b.webhook_url, { // eslint-disable-line global-require
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            ...(v2 ? v2.headers : secretHeaders),
          },
          body: v2 ? v2.body : JSON.stringify(cls || update),
          timeoutMs: 10000,
          maxBytes: 256 * 1024,
          httpsOnly: true,
        });
        if (res.status < 200 || res.status >= 300) throw new Error(`HTTP ${res.status}`);
        await db.query('DELETE FROM bot_updates WHERE id = $1', [u.id]);
        await db.query('UPDATE bots SET webhook_error = NULL WHERE user_id = $1 AND token_hash = $2 AND webhook_error IS NOT NULL', [botId, b.token_hash]);
      } catch (err) {
        await db.query('UPDATE bot_updates SET attempts = attempts + 1, next_attempt_at = now() + make_interval(secs => LEAST(3600, 5 * power(2, LEAST(attempts, 10)))::int) WHERE id = $1', [u.id]);
        await db.query('UPDATE bots SET webhook_error = $2, webhook_error_at = now() WHERE user_id = $1 AND token_hash = $3', [botId, String(err.message).slice(0, 300), b.token_hash]);
        if (u.attempts + 1 >= 20) await archiveUpdates('id = $1', [u.id], 'delivery_failed'); // give up on this one
        return;
      }
    }
  } finally {
    delivering.delete(botId);
  }
}

/** Scheduler: retry webhooks that failed, drop updates nobody read for a day. */
async function sweep() {
  await archiveUpdates("created_at < now() - interval '24 hours'", [], 'expired');
  await db.query("DELETE FROM bot_failed_updates WHERE failed_at < now() - interval '30 days'");
  await db.query(`DELETE FROM bot_callback_queries WHERE created_at < now() - interval '1 hour'`);
  const rows = await db.many(
    `SELECT DISTINCT b.user_id FROM bots b JOIN bot_updates u ON u.bot_id = b.user_id WHERE b.webhook_url IS NOT NULL AND b.status = 'active'`,
  );
  for (const r of rows) await deliverWebhook(r.user_id);
}

const senderSql = 'SELECT id, is_bot, first_name, last_name, username, phone FROM users WHERE id = $1';

async function toBotMessage(m, chatRow, extra = {}, sender = null) {
  const from = sender && Number(sender.id) === Number(m.sender_id)
    ? sender : (m.sender_id ? await db.one(senderSql, [m.sender_id]) : null);
  const chat = { id: chatRow.id, type: chatRow.type };
  if (chatRow.type !== 'private') chat.title = chatRow.title;
  else if (from) Object.assign(chat, { first_name: from.first_name, last_name: from.last_name, username: from.username });
  const out = {
    message_id: Number(m.id),
    from: from ? botUser(from) : undefined,
    chat,
    date: unix(m.created_at),
    ...extra,
  };
  if (m.text && m.type !== 'poll') out[m.type === 'text' ? 'text' : 'caption'] = m.text;
  if (m.reply_markup?.inline_keyboard) out.reply_markup = m.reply_markup;
  if (m.reply_to_id) out.reply_to_message = { message_id: Number(m.reply_to_id) };
  if (m.album_id || m.meta?.bot_audio_group) out.media_group_id = m.album_id || m.meta.bot_audio_group;
  if (m.topic_id) {
    out.message_thread_id = Number(m.topic_id);
    out.is_topic_message = true;
    chat.is_forum = true;
  }
  if (m.type === 'poll') {
    const poll = (await require('./message.service').loadPolls(null, [m.id])).get(m.id);
    if (poll) out.poll = classicPoll(poll);
  }
  if (m.media_id && m.type === 'video_note') {
    const md = await db.one('SELECT id, size_bytes, width, duration_sec FROM media WHERE id = $1', [m.media_id]);
    if (md) out.video_note = { file_id: String(md.id), file_size: Number(md.size_bytes), length: md.width || 0, duration: md.duration_sec || 0 };
  }
  if (m.meta?.dice) out.dice = { emoji: m.meta.dice.emoji, value: m.meta.dice.value };
  if (m.meta?.effect) out.effect_id = m.meta.effect;
  // a photo or video behind a price (price in coins; star_count is the same number, for Classic code)
  if (m.meta?.paid) out.paid_media = { price: m.meta.paid.price, star_count: m.meta.paid.price, ...(m.meta.paid.payload ? { payload: m.meta.paid.payload } : {}) };
  if (m.type === 'sticker' && m.meta?.sticker?.id) {
    const st = m.meta.sticker;
    const pack = st.pack_id ? await db.one('SELECT slug FROM sticker_packs WHERE id = $1', [st.pack_id]) : null;
    out.sticker = { file_id: `sticker:${st.id}`, emoji: st.emoji || undefined, set_name: pack?.slug || (st.pack_id ? `pack${st.pack_id}` : undefined),
      pack: st.pack_id || null, type: 'regular', width: 512, height: 512, is_animated: false, is_video: false };
  }
  if (m.media_id && ['image', 'video', 'voice', 'file'].includes(m.type)) {
    const md = await db.one('SELECT id, mime, size_bytes, original_name, width, height, duration_sec FROM media WHERE id = $1', [m.media_id]);
    if (md) {
      const file = { file_id: String(md.id), file_size: Number(md.size_bytes), mime_type: md.mime, file_name: md.original_name,
        width: md.width || 0, height: md.height || 0, duration: md.duration_sec || 0 };
      const audio = m.type === 'file' && (m.meta?.bot_audio || md.mime.startsWith('audio/'));
      out[audio ? 'audio' : { image: 'photo', video: 'video', voice: 'voice', file: 'document' }[m.type]] = file;
    }
  }
  if (m.type === 'location' && m.meta && m.meta.location) {
    out.location = { latitude: m.meta.location.lat, longitude: m.meta.location.lng };
    if (m.meta.live) {
      out.location.live_period = Math.max(0, Math.round((new Date(m.meta.live.until) - new Date(m.created_at)) / 1000));
      if (m.meta.live.heading != null) out.location.heading = m.meta.live.heading;
      if (m.meta.live.accuracy != null) out.location.horizontal_accuracy = m.meta.live.accuracy;
    }
  }
  if (m.type === 'contact' && m.meta && m.meta.contact) {
    const c = m.meta.contact;
    // the sender's own card (a "share my phone number" button): the number comes from their account,
    // never from what the app sent — so a bot can trust contact.user_id === from.id
    const own = from && c.user_id && Number(c.user_id) === Number(from.id);
    out.contact = own
      ? { phone_number: from.phone || '', first_name: from.first_name || c.name, last_name: from.last_name || undefined, user_id: Number(from.id) }
      : { phone_number: c.phone || '', first_name: c.name || 'Contact', ...(c.user_id ? { user_id: Number(c.user_id) } : {}) };
    delete out.text;
  }
  return out;
}

/** bus message:new → updates for bots that are members of the chat. */
/** Ordinary (owner-made) bots in this chat: not the built-in Hushavia bots. */
async function ownerBotsIn(chatId, onlyAdmins = false) {
  const rows = await db.many(
    `SELECT u.id FROM chat_members cm JOIN users u ON u.id = cm.user_id JOIN bots b ON b.user_id = u.id
     WHERE cm.chat_id = $1 AND u.is_bot AND b.status = 'active' ${onlyAdmins ? "AND cm.role IN ('owner', 'admin')" : ''}`,
    [chatId],
  );
  const sysbots = require('./sysbots.service'); // eslint-disable-line global-require
  const forge = require('./botforge.service'); // eslint-disable-line global-require
  const idbot = require('./idbot.service'); // eslint-disable-line global-require
  return rows.map((r) => Number(r.id)).filter((id) => !sysbots.which(id) && !forge.isBotForge(id) && !idbot.isIdBot(id));
}

/** People joining or leaving a group → updates for the bots in it (welcome and moderation bots need these). */
async function onMemberChange(chatId, message) {
  const meta = message.meta || {};
  const joined = meta.event === 'member_joined' ? [meta.user_id] : meta.event === 'members_added' ? meta.user_ids || [] : [];
  const left = ['member_left', 'member_removed'].includes(meta.event) ? meta.user_id : null;
  if (!joined.length && !left) return;
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [chatId]);
  if (!chat || chat.type !== 'group') return;
  const ids = await ownerBotsIn(chatId);
  if (!ids.length) return;
  const users = await db.many('SELECT * FROM users WHERE id = ANY($1::bigint[])', [[...joined, left].filter(Boolean)]);
  const byId = new Map(users.map((u) => [Number(u.id), botUser(u)]));
  const row = await db.one('SELECT * FROM messages WHERE id = $1', [message.id]);
  for (const id of ids) {
    const base = await toBotMessage(row, chat);
    if (joined.length) {
      const people = joined.map((x) => byId.get(Number(x))).filter((u) => u && u.id !== id);
      if (people.length) await enqueue(id, { message: { ...base, new_chat_members: people } });
    }
    if (left && byId.get(Number(left)) && Number(left) !== id) await enqueue(id, { message: { ...base, left_chat_member: byId.get(Number(left)) } });
  }
}

/** Someone asked to join a group or channel that needs approval → its admin bots can decide. */
async function onJoinRequest({ chatId, userId }) {
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [chatId]);
  const u = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  if (!chat || !u) return;
  for (const id of await ownerBotsIn(chatId, true)) {
    await enqueue(id, { chat_join_request: { chat: { id: chat.id, type: chat.type, title: chat.title }, from: botUser(u), user_chat_id: Number(u.id), date: unix(new Date()) } });
  }
}

/**
 * Group privacy mode: in a group, a bot with privacy on sees only its own messages,
 * commands, messages that @mention it and replies to it.
 */
async function privacyLets(botId, username, row) {
  if (!row) return false;
  if (Number(row.sender_id) === Number(botId)) return true;
  const text = String(row.text || '');
  const command = /^\/[A-Za-z0-9_]{1,32}(?:@([A-Za-z0-9_]{1,32}))?(?=\s|$)/.exec(text);
  const handle = String(username || '').toLowerCase();
  if (command) return !command[1] || command[1].toLowerCase() === handle;
  if (handle && [...text.matchAll(/(?:^|[^A-Za-z0-9_])@([A-Za-z0-9_]+)/g)].some(m => m[1].toLowerCase() === handle)) return true;
  if (row.reply_to_id) {
    const r = await db.one('SELECT sender_id FROM messages WHERE id = $1', [row.reply_to_id]);
    if (r && Number(r.sender_id) === Number(botId)) return true;
  }
  return false;
}

async function onNewMessage({ chatId, message, memberIds, senderId }) {
  if (message && message.type === 'system') return onMemberChange(chatId, message);
  if (!message || ['system', 'call'].includes(message.type) || message.thread_id) return;
  const bots = await db.many(
    `SELECT u.id, u.username, b.group_privacy FROM users u JOIN bots b ON b.user_id = u.id
     WHERE u.id = ANY($1::bigint[]) AND u.is_bot AND b.status = 'active' AND u.id <> $2`,
    [memberIds, senderId || 0],
  );
  if (!bots.length) return;
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [chatId]);
  if (!chat || chat.type === 'channel') return;
  const sender = senderId ? await db.one(senderSql, [senderId]) : null;
  if (sender && sender.is_bot) return; // bots don't see each other's messages
  const row = await db.one('SELECT * FROM messages WHERE id = $1', [message.id]);
  if (!row) return; // deleted before this asynchronous listener read it
  let sharedMessage;
  const text = String(row.text || '');
  const botfather = require('./botforge.service'); // eslint-disable-line global-require
  const idbot = require('./idbot.service'); // eslint-disable-line global-require
  const sysbots = require('./sysbots.service'); // eslint-disable-line global-require
  for (const b of bots) {
    if (sysbots.which(b.id)) {
      await sysbots.onMessage(b.id, senderId, chat, row);
      continue;
    }
    if (botfather.isBotForge(b.id)) {
      if (chat.type === 'private' && senderId) await botfather.onMessage(senderId, chat.id, row);
      continue;
    }
    if (idbot.isIdBot(b.id)) {
      const asked = chat.type === 'private' || /^\/id\b/i.test(text) || text.toLowerCase().includes(`@${idbot.USERNAME.toLowerCase()}`);
      if (senderId && asked) await idbot.onMessage(senderId, chat.id, row);
      continue;
    }
    if (chat.type === 'group' && b.group_privacy && !(await privacyLets(b.id, b.username, row))) continue;
    // The serialized message is identical for all eligible recipients.
    sharedMessage ??= await toBotMessage(row, chat, {}, sender);
    await enqueue(b.id, { message: sharedMessage });
  }
}

bus.on('message:new', (e) => {
  onNewMessage(e).catch((err) => console.error('bot update error', err)); // eslint-disable-line no-console
});
bus.on('chat:join_request', (e) => {
  onJoinRequest(e).catch((err) => console.error('bot join request error', err)); // eslint-disable-line no-console
});

async function getUpdates(bot, q = {}) {
  if (bot.webhook_url) throw new AppError(409, 'webhook_active', 'can’t use getUpdates while a webhook is set; call deleteWebhook first');
  const raw = q.offset ?? 0;
  const offset = Number(raw);
  if (!/^-?\d+$/.test(String(raw)) || !Number.isSafeInteger(offset)) throw badRequest('invalid_offset', 'offset must be an integer');
  const limit = Math.min(100, Math.max(1, parseInt(q.limit, 10) || 100));
  const timeout = Math.min(50, Math.max(0, parseInt(q.timeout, 10) || 0));
  const filter = updateFilter(q.allowed_updates);
  if (offset !== 0 || filter) {
    // Serialize acknowledgements with key rotation and changes of delivery mode.
    await db.tx(async (c) => {
      await checkPolling(bot, c);
      if (filter) await c.query('UPDATE bots SET allowed_updates = $2 WHERE user_id = $1', [bot.user_id, filter]);
      if (offset > 0) {
        await c.query('DELETE FROM bot_updates WHERE bot_id = $1 AND id < $2', [bot.user_id, offset]);
      } else if (offset < 0) {
        await c.query(`DELETE FROM bot_updates WHERE bot_id = $1 AND id < (
          SELECT id FROM bot_updates WHERE bot_id = $1 ORDER BY id DESC OFFSET $2 LIMIT 1
        )`, [bot.user_id, -offset - 1]);
      }
    });
  }
  const read = () => db.many('SELECT id, payload FROM bot_updates WHERE bot_id = $1 AND id >= $2 ORDER BY id LIMIT $3', [bot.user_id, Math.max(0, offset), limit]);
  // Subscribe before reading so an enqueue during the SELECT cannot be missed.
  const event = `bot:${bot.user_id}`;
  let wake, timer, rows;
  const signal = new Promise((resolve) => { wake = resolve; });
  if (timeout) waiters.once(event, wake);
  try {
    rows = await read();
    if (!rows.length && timeout) {
      await checkPolling(bot);
      timer = setTimeout(wake, timeout * 1000);
      await signal;
      rows = await read();
    }
  } finally {
    clearTimeout(timer);
    if (timeout) waiters.removeListener(event, wake);
  }
  await checkPolling(bot);
  return rows.map((r) => ({ update_id: Number(r.id), ...r.payload }));
}

// ------------------------------------------------------------------ inline keyboards
function parseReplyMarkup(raw, botUsername) {
  if (raw === undefined || raw === null || raw === '') return null;
  let m = raw;
  if (typeof m === 'string') {
    try {
      m = JSON.parse(m);
    } catch (_) {
      throw badRequest('invalid_markup', 'reply_markup must be JSON');
    }
  }
  if (m && m.remove_keyboard === true) return { remove_keyboard: true };
  if (m && Array.isArray(m.keyboard)) return parseReplyKeyboard(m);
  if (!m || !Array.isArray(m.inline_keyboard)) throw badRequest('invalid_markup', 'reply_markup needs inline_keyboard, keyboard or remove_keyboard');
  // up to 100 buttons, 8 in a row
  const total = m.inline_keyboard.reduce((n, row) => n + (Array.isArray(row) ? row.length : 0), 0);
  if (total > 100) throw badRequest('invalid_markup', 'At most 100 buttons');
  const rows = m.inline_keyboard.filter((row) => !Array.isArray(row) || row.length > 0).map((row) => {
    if (!Array.isArray(row) || row.length > 8) throw badRequest('invalid_markup', 'Each row needs 1–8 buttons');
    return row.map((btn) => {
      const text = v.str(String((btn && btn.text) || ''), { field: 'button text', min: 1, max: 128 });
      if (btn.callback_data !== undefined) {
        const data = String(btn.callback_data);
        if (!data || Buffer.byteLength(data) > 64) throw badRequest('invalid_markup', 'callback_data must be 1–64 bytes');
        return { text, callback_data: data };
      }
      if (btn.url !== undefined) {
        let u;
        try {
          u = new URL(String(btn.url));
        } catch (_) {
          throw badRequest('invalid_markup', 'Invalid button url');
        }
        if (!['http:', 'https:', 'tg:'].includes(u.protocol)) throw badRequest('invalid_markup', 'Button url must be http(s)');
        return { text, url: u.toString() };
      }
      if (btn.login_url && btn.login_url.url) return { text, url: parseHttpsUrl(btn.login_url.url, 'login_url.url') };
      if (btn.switch_inline_query !== undefined || btn.switch_inline_query_current_chat !== undefined) {
        // "share via this bot": the app puts "@bot query" in the message box
        const q = String(btn.switch_inline_query_current_chat ?? btn.switch_inline_query ?? '').slice(0, 256);
        return { text, ...(botUsername ? { bot_username: botUsername } : {}), switch_inline_query: q, current_chat: btn.switch_inline_query_current_chat !== undefined };
      }
      if (btn.web_app && btn.web_app.url) return { text, web_app: { url: parseHttpsUrl(btn.web_app.url, 'web_app.url') } };
      if (btn.copy_text && btn.copy_text.text !== undefined) {
        // tap → the text goes to the clipboard
        return { text, copy_text: { text: v.str(String(btn.copy_text.text), { field: 'copy_text', min: 1, max: 256 }) } };
      }
      throw badRequest('invalid_markup', 'Each button needs callback_data, url, web_app or copy_text');
    });
  });
  return { inline_keyboard: rows };
}

/** Reply keyboard: big text buttons that replace the phone keyboard. */
function parseReplyKeyboard(m) {
  const rowsIn = m.keyboard.filter((row) => !Array.isArray(row) || row.length > 0);
  if (rowsIn.length === 0 || rowsIn.length > 100) throw badRequest('invalid_markup', 'A keyboard needs 1–100 rows');
  const rows = rowsIn.map((row) => {
    if (!Array.isArray(row) || row.length > 12) throw badRequest('invalid_markup', 'Each row needs 1–12 buttons');
    return row.map((btn) => {
      const raw = typeof btn === 'string' ? { text: btn } : btn || {};
      const text = v.str(String(raw.text || ''), { field: 'button text', min: 1, max: 128 });
      const out = { text };
      if (raw.request_contact === true) out.request_contact = true;
      else if (raw.request_location === true) out.request_location = true;
      return out;
    });
  });
  const out = { keyboard: rows, resize_keyboard: m.resize_keyboard !== false, one_time_keyboard: m.one_time_keyboard === true };
  if (m.input_field_placeholder) out.input_field_placeholder = v.str(String(m.input_field_placeholder), { field: 'input_field_placeholder', max: 64 });
  if (m.is_persistent === true) out.is_persistent = true;
  return out;
}

const CHAT_ACTIONS = ['typing', 'uploading_photo', 'uploading_video', 'uploading_file', 'recording_voice', 'choosing_sticker'];

/** Business replies: text and "typing…" in the person's private chats, and stories for them. */
async function businessCall(bot, method, p, file) {
  const business = require('./businessbot.service'); // eslint-disable-line global-require
  const messageService = require('./message.service'); // eslint-disable-line global-require
  if (method === 'stories.post') {
    const ownerId = await business.storyOwner(bot.user_id, p.business_connection_id);
    if (!file) throw badRequest('file_required', 'upload the photo or video as multipart field "file"');
    const kind = /^video\//i.test(file.mimetype || '') ? 'video' : 'image';
    const media = await require('./media.service').registerUpload(ownerId, file, { kind }); // eslint-disable-line global-require
    const story = await require('./story.service').create(ownerId, { media_id: media.id, caption: p.caption, privacy: p.everyone === true || p.everyone === 'true' ? 'everyone' : 'contacts' }); // eslint-disable-line global-require
    return { id: Number(story.id), expires_at: story.expires_at };
  }
  const { ownerId, chatId } = await business.replyTarget(bot.user_id, p.business_connection_id, p.chat_id);
  if (method === 'chat.action') {
    const action = CHAT_ACTIONS.includes(p.action) ? p.action : 'typing';
    if (!rateLimit.hit(`botaction:${bot.user_id}:${chatId}`, 1, 2000).allowed) return true;
    const ids = (await chatService.memberIds(chatId)).filter((id) => id !== ownerId);
    bus.emit('rt:emit', { event: 'typing', payload: { chat_id: chatId, user_id: ownerId, action }, userIds: ids });
    return true;
  }
  if (method !== 'messages.send') throw badRequest('business_unsupported', 'Business bots can send text and "typing…", and post stories');
  if (p.reply_markup) throw badRequest('business_unsupported', 'Buttons can’t be sent in business chats');
  rateLimit.enforce(`bizbot:${bot.user_id}:${chatId}`, 20, 60 * 1000, 'Too many replies in this chat — slow down');
  const body = { type: 'text', text: p.text };
  if (p.client_id) body.client_id = sha256(`biz:${chatId}:${String(p.client_id)}`);
  if (p.reply_to_message_id) body.reply_to_id = p.reply_to_message_id;
  const msg = await messageService.sendMessage(ownerId, chatId, body, { viaBotId: bot.user_id }); // shown "via @bot" to both
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [chatId]);
  const out = await toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
  return { ...out, chat: { ...out.chat, business_owner: ownerId }, business_connection_id: String(p.business_connection_id) };
}

async function sendChatAction(bot, p) {
  const chat = await botChat(bot, p.chat_id);
  const action = CHAT_ACTIONS.includes(p.action) ? p.action : 'typing';
  if (!rateLimit.hit(`botaction:${bot.user_id}:${chat.id}`, 1, 2000).allowed) return true;
  const ids = (await chatService.memberIds(chat.id)).filter((id) => id !== bot.user_id);
  bus.emit('rt:emit', { event: 'typing', payload: { chat_id: chat.id, user_id: bot.user_id, action }, userIds: ids });
  return true;
}

function bool(x) {
  return x === true || x === 'true';
}

function classicPoll(p) {
  return {
    id: String(p.id), question: p.question, total_voter_count: Number(p.total_voters),
    is_anonymous: p.anonymous, is_closed: p.closed, allows_multiple_answers: p.multiple,
    type: p.quiz ? 'quiz' : 'regular', allows_revoting: !p.quiz, members_only: false,
    options: p.options.map((o, i) => ({ text: o.text, voter_count: Number(o.votes), persistent_id: String(i) })),
    ...(p.correct_option != null ? { correct_option_id: Number(p.correct_option), correct_option_ids: [Number(p.correct_option)] } : {}),
    ...(p.explanation ? { explanation: p.explanation } : {}),
    ...(p.close_at ? { close_date: unix(new Date(p.close_at)) } : {}),
  };
}

async function pollUpdates({ messageId, summary, answer }) {
  const owner = await db.one(
    `SELECT b.user_id FROM messages m JOIN bots b ON b.user_id=m.sender_id
     JOIN chat_members cm ON cm.chat_id=m.chat_id AND cm.user_id=b.user_id
     WHERE m.id=$1 AND m.deleted_at IS NULL AND b.status='active'`, [messageId]);
  if (!owner) return;
  if (!summary.anonymous && answer) {
    const voter = await db.one(senderSql, [answer.userId]);
    if (voter) await enqueue(owner.user_id, { poll_answer: {
      poll_id: String(summary.id), user: botUser(voter), option_ids: answer.options,
      option_persistent_ids: answer.options.map(String),
    } });
  }
  await enqueue(owner.user_id, { poll: classicPoll(summary) });
}
bus.on('bot:poll', event => pollUpdates(event).catch(err => console.error('bot poll error', err)));

async function sendPoll(bot, p) {
  const messageService = require('./message.service');
  const chat = await botChat(bot, p.chat_id);
  let options = p.options;
  if (typeof options === 'string') options = JSON.parse(options);
  const poll = {
    question: p.question,
    options,
    anonymous: p.is_anonymous === undefined ? true : bool(p.is_anonymous),
    multiple: bool(p.allows_multiple_answers),
    quiz: p.type === 'quiz',
    correct_option: p.correct_option_id === undefined ? undefined : Number(p.correct_option_id),
    explanation: p.explanation,
  };
  if (p.open_period) poll.close_in_sec = Number(p.open_period);
  const msg = await messageService.sendMessage(bot.user_id, chat.id, { type: 'poll', poll, topic_id: p.message_thread_id, reply_to_id: p.reply_to_message_id, silent: bool(p.disable_notification) }, { botPoll: true, replyMarkup: parseReplyMarkup(p.reply_markup, bot.username) });
  return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
}

/** sticker:<id> (what bots get) or a plain id → the sticker id. */
function stickerIdOf(x) {
  const m = /^(?:sticker:)?(\d{1,18})$/.exec(String(x ?? '').trim());
  if (!m) throw badRequest('invalid_input', 'sticker: the sticker id, such as sticker:123');
  return Number(m[1]);
}
/** One of the bot's packs by id or name. owned=false: any public pack (to read it). */
async function botPack(bot, ref, owned = true) {
  const s = String(ref ?? '').trim();
  const p = /^\d+$/.test(s) ? await db.one('SELECT * FROM sticker_packs WHERE id = $1', [Number(s)])
    : await db.one('SELECT * FROM sticker_packs WHERE slug = $1', [s.toLowerCase()]);
  if (!p || p.is_disabled || (owned ? Number(p.owner_id) !== Number(bot.user_id) : !(p.is_public || p.is_official || Number(p.owner_id) === Number(bot.user_id)))) {
    throw badRequest('pack_not_found', owned ? 'Not one of this bot’s sticker packs' : 'Sticker pack not found');
  }
  return p;
}
async function stickerPackOut(bot, id) {
  const p = await db.one('SELECT * FROM sticker_packs WHERE id = $1', [id]);
  const rows = await db.many('SELECT * FROM stickers WHERE pack_id = $1 ORDER BY position, id', [id]);
  const userService = require('./user.service'); // eslint-disable-line global-require
  return {
    pack: Number(p.id), name: p.slug || null, title: p.title, mine: Number(p.owner_id) === Number(bot.user_id),
    stickers: rows.map((r) => ({ sticker: `sticker:${r.id}`, emoji: r.emoji, url: userService.avatarUrl(r.media_id) })),
  };
}

// a game emoji and how many values it has (Telegram's sizes, so Classic bots work unchanged)
const DICE = { '🎲': 6, '🎯': 6, '🎳': 6, '🏀': 5, '⚽': 5, '🎰': 64 };

const inviteLink = (code) => `${require('../config').publicUrl}/i/${code}`; // eslint-disable-line global-require
/** A link or a bare code → the code. */
function inviteCodeOf(x) {
  const s = String(x || '').trim();
  const code = s.includes('/') ? s.slice(s.lastIndexOf('/') + 1) : s;
  if (!/^[A-Za-z0-9_-]{8,32}$/.test(code)) throw badRequest('invalid_input', 'invite_link: the link or its code');
  return code;
}
function inviteOut(r) {
  const expired = !!(r.revoked || (r.expires_at && new Date(r.expires_at) <= new Date()) || (r.usage_limit != null && r.usage_count >= r.usage_limit));
  return {
    invite_link: inviteLink(r.code), name: r.name || undefined, is_revoked: !!r.revoked, is_expired: expired,
    expire_date: r.expires_at ? Math.floor(new Date(r.expires_at).getTime() / 1000) : undefined,
    member_limit: r.usage_limit ?? undefined, joined: r.usage_count || 0,
  };
}
/** What ordinary members may send (everything unless an admin turned it off). */
function memberPerms(p) {
  const x = p || {};
  return { media: x.media !== false, links: x.links !== false, polls: x.polls !== false, stickers: x.stickers !== false, voice: x.voice !== false };
}

async function sendLocation(bot, p) {
  const messageService = require('./message.service');
  const chat = await botChat(bot, p.chat_id);
  const body = { type: 'location', topic_id: p.message_thread_id, silent: bool(p.disable_notification), location: { lat: Number(p.latitude), lng: Number(p.longitude), title: p.title || '' } };
  // live: Hushavia shares for 15 minutes, 1 hour or 8 hours; Classic's live_period (seconds) is rounded up to one of them
  const live = p.live_minutes ?? (p.live_period != null ? Math.ceil(Number(p.live_period) / 60) : null);
  if (live != null && live !== '') {
    const want = Number(live);
    if (!(want > 0)) throw badRequest('invalid_input', 'live_minutes: 15, 60 or 480');
    body.location.live_minutes = [15, 60, 480].find((m) => m >= want) || 480;
  }
  if (p.client_id) body.client_id = sha256(`${chat.id}:${String(p.client_id)}`);
  if (p.reply_to_message_id) body.reply_to_id = p.reply_to_message_id;
  const msg = await messageService.sendMessage(bot.user_id, chat.id, body, { replyMarkup: parseReplyMarkup(p.reply_markup, bot.username) });
  return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
}

async function forwardMessage(bot, p, copy = false, batch = false) {
  const service = require('./message.service');
  const from = await botChat(bot, p.from_chat_id);
  const to = await botChat(bot, p.chat_id);
  const ids = batch ? v.idList(p.message_ids, 'message_ids', 50) : [v.id(p.message_id, 'message_id')]; // 50 a call (spam)
  if (!ids.length || (batch && ids.length !== p.message_ids.length) || ids.some((id, i) => i && id <= ids[i - 1])) {
    throw badRequest('invalid_input', 'Expected increasing message IDs');
  }
  if (from.type === 'group' && bot.group_privacy) {
    const rows = await db.many('SELECT id, sender_id, text, reply_to_id FROM messages WHERE id = ANY($1::bigint[]) AND chat_id = $2', [ids, from.id]);
    if (rows.length !== ids.length) throw badRequest('message_not_found', 'message to forward not found');
    for (const row of rows) {
      if (!(await privacyLets(bot.user_id, bot.username, row))) throw badRequest('message_not_found', 'message to forward not found');
    }
  }
  let topicId = null;
  if (p.message_thread_id != null) {
    const topic = await db.one('SELECT id, is_closed FROM chat_topics WHERE id=$1 AND chat_id=$2', [v.id(p.message_thread_id, 'message_thread_id'), to.id]);
    if (!to.is_forum || !topic || (topic.is_closed && !chatService.ADMIN_ROLES.includes(to.my_role))) {
      throw badRequest('invalid_topic', 'Topic not available');
    }
    topicId = topic.id;
  }
  const sent = await service.forwardMessages(bot.user_id, { from_chat_id: from.id, message_ids: ids, to_chat_ids: [to.id] },
    { copy, collectIds: true, topicId });
  if (batch) return sent.map(message_id => ({ message_id }));
  if (copy) return { message_id: sent[0] };
  const row = await db.one('SELECT * FROM messages WHERE id = $1 AND chat_id = $2', [sent[0], to.id]);
  if (!row) throw badRequest('message_not_found', 'forwarded message unavailable');
  return toBotMessage(row, to);
}

function memberInfo(row, chat, actor) {
  const status = row.role === 'owner' ? 'creator' : row.role === 'admin' ? 'administrator' : 'member';
  const result = { status, user: botUser(row) };
  if (status === 'administrator') {
    result.rights = Object.fromEntries(chatService.RIGHTS.map(k =>
      [k, chatService.hasRight({ my_role: row.role, my_rights: row.admin_rights }, k)]));
    result.can_be_edited = chat.my_role === 'owner' ||
      (chatService.hasRight(chat, 'add_admins') && Number(row.promoted_by) === Number(actor) && Number(row.id) !== Number(actor));
    if (row.admin_title) result.custom_title = row.admin_title;
  }
  if (status === 'member' && chat.type === 'group') {
    const limits = chatService.memberLimits(row);
    const muted = row.restricted_until && new Date(row.restricted_until) > new Date() ? new Date(row.restricted_until).toISOString() : null;
    if (muted || Object.keys(limits).some((k) => limits[k] === false)) result.limits = { ...limits, muted_until: muted };
  }
  return result;
}

async function getChatMember(bot, p) {
  const chat = await botChat(bot, p.chat_id);
  const row = await db.one(
    `SELECT u.*, cm.role, cm.admin_rights, cm.admin_title, cm.promoted_by, cm.member_limits, cm.member_limits_until, cm.restricted_until
     FROM chat_members cm JOIN users u ON u.id = cm.user_id WHERE cm.chat_id = $1 AND cm.user_id = $2`,
    [chat.id, v.id(p.user_id, 'user_id')],
  );
  if (!row) return { status: 'left' };
  return memberInfo(row, chat, bot.user_id);
}

async function setProfile(bot, p) {
  const sets = [];
  const vals = [bot.user_id];
  if (p.description !== undefined) {
    vals.push(v.str(String(p.description), { field: 'description', max: 512 }) || '');
    sets.push(`about = $${vals.length}`);
  }
  if (p.short_description !== undefined) {
    const bio = v.str(p.short_description, { field: 'short_description', max: 120 }) || '';
    await db.query('UPDATE users SET bio = $2, updated_at = now() WHERE id = $1', [bot.user_id, bio]);
  }
  if (p.menu_url !== undefined) {
    vals.push(p.menu_url ? parseHttpsUrl(p.menu_url, 'menu_url') : null);
    sets.push(`menu_url = $${vals.length}`);
  }
  if (sets.length) await db.query(`UPDATE bots SET ${sets.join(', ')} WHERE user_id = $1`, vals);
  if (p.name !== undefined) {
    const name = v.str(String(p.name), { field: 'name', min: 1, max: 64 });
    await db.query('UPDATE users SET first_name = $2 WHERE id = $1', [bot.user_id, name]);
  }
  bus.emit('user:updated', { userId: bot.user_id });
  return true;
}

// ------------------------------------------------------------------ Bot API methods
async function botChat(bot, chatIdRaw) {
  try {
    return await chatService.requireMember(chatIdRaw, bot.user_id);
  } catch (_) {
    throw badRequest('chat_not_found', 'chat not found (the user must start the bot first, or add it to the group)');
  }
}

async function sendMessage(bot, p, kind = 'text', file = null) {
  const messageService = require('./message.service');
  const chat = await botChat(bot, p.chat_id);
  const body = { type: kind, text: kind === 'text' ? p.text : p.caption || '' };
  if (p.client_id) body.client_id = sha256(`${chat.id}:${String(p.client_id)}`);
  if (p.reply_to_message_id) body.reply_to_id = p.reply_to_message_id;
  if (p.message_thread_id) body.topic_id = p.message_thread_id;
  if (p.disable_notification === true || p.disable_notification === 'true') body.silent = true;
  // a full-screen animation when the message arrives (text only): confetti, hearts, balloons, fireworks
  if (kind === 'text' && p.effect !== undefined && p.effect !== null && p.effect !== '') body.effect = String(p.effect);
  if (file) {
    const media = await require('./media.service').registerUpload(bot.user_id, file, { kind: kind === 'image' ? 'image' : 'file' });
    body.media_id = media.id;
  }
  const msg = await messageService.sendMessage(bot.user_id, chat.id, body, { replyMarkup: parseReplyMarkup(p.reply_markup, bot.username) });
  const row = await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]);
  return toBotMessage(row, chat);
}

/** Sends a file the bot already has (by media id) — used for "send again by file_id". */
async function sendMessageWithMedia(bot, p, kind, mediaId) {
  const messageService = require('./message.service');
  const chat = await botChat(bot, p.chat_id);
  const body = { type: kind, text: p.caption || '', media_id: mediaId };
  if (p.client_id) body.client_id = sha256(`${chat.id}:${String(p.client_id)}`);
  if (p.reply_to_message_id) body.reply_to_id = p.reply_to_message_id;
  if (p.message_thread_id) body.topic_id = p.message_thread_id;
  if (p.disable_notification === true || p.disable_notification === 'true') body.silent = true;
  const msg = await messageService.sendMessage(bot.user_id, chat.id, body, { replyMarkup: parseReplyMarkup(p.reply_markup, bot.username) });
  return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
}

async function botMessage(bot, p) {
  const chat = await botChat(bot, p.chat_id);
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND chat_id = $2 AND deleted_at IS NULL', [v.id(p.message_id, 'message_id'), chat.id]);
  if (!m) throw badRequest('message_not_found', 'message to edit not found');
  if (m.sender_id !== bot.user_id) throw badRequest('cannot_edit', 'message can’t be edited');
  return { chat, m };
}

async function emitEdited(chat, messageId) {
  const messageService = require('./message.service');
  const map = await messageService.serializeByIds(0, [messageId]);
  bus.emit('message:edited', { chatId: chat.id, message: map.get(messageId), memberIds: await chatService.memberIds(chat.id) });
}

// A callback is scoped to one bot and one inline result. Never expose the
// conversation ID or the original sender to a bot outside that conversation.
async function editInline(bot, p, markupOnly) {
  const m = await db.one(
    `SELECT m.* FROM bot_callback_queries q JOIN messages m ON m.id = q.message_id
     WHERE q.id = $1 AND q.bot_id = $2 AND m.via_bot_id = $2 AND m.type = 'text'
       AND m.deleted_at IS NULL AND q.created_at > now() - interval '1 hour'`,
    [String(p.inline_message_id), bot.user_id],
  );
  if (!m || !m.sender_id) throw badRequest('invalid_inline_id', 'Invalid or expired inline message');
  const markup = p.reply_markup === undefined && !markupOnly ? m.reply_markup : parseReplyMarkup(p.reply_markup, bot.username);
  if (markup && !markup.inline_keyboard) throw badRequest('invalid_markup', 'Inline keyboard required');
  const text = markupOnly ? m.text : v.str(p.text, { field: 'text', min: 1, max: 4096, required: true });
  await require('./message.service').editInlineResult(bot.user_id, m, text, markup);
  return true;
}

async function editMessageText(bot, p, caption = false) {
  if (!caption && p.inline_message_id) return editInline(bot, p, false);
  const { chat, m } = await botMessage(bot, p);
  if (caption && !m.media_id) throw badRequest('no_media', 'Message has no media caption');
  const text = caption
    ? v.str(p.text ?? '', { field: 'caption', max: 4096 })
    : v.str(p.text, { field: 'text', min: 1, max: 4096, required: true });
  const markup = p.reply_markup === undefined ? m.reply_markup : parseReplyMarkup(p.reply_markup, bot.username);
  const r = await db.one('UPDATE messages SET text = $2, reply_markup = $3, edited_at = now() WHERE id = $1 RETURNING *', [
    m.id,
    text,
    markup ? JSON.stringify(markup) : null,
  ]);
  await emitEdited(chat, m.id);
  return toBotMessage(r, chat);
}

async function editMessageReplyMarkup(bot, p) {
  if (p.inline_message_id) return editInline(bot, p, true);
  const { chat, m } = await botMessage(bot, p);
  const markup = parseReplyMarkup(p.reply_markup, bot.username);
  const r = await db.one('UPDATE messages SET reply_markup = $2 WHERE id = $1 RETURNING *', [m.id, markup ? JSON.stringify(markup) : null]);
  await emitEdited(chat, m.id);
  return toBotMessage(r, chat);
}

async function deleteMessage(bot, p) {
  const chat = await botChat(bot, p.chat_id);
  await require('./message.service').deleteMessages(bot.user_id, chat.id, { message_ids: [v.id(p.message_id, 'message_id')], for_everyone: true });
  return true;
}

async function answerCallbackQuery(bot, p) {
  const id = String(p.callback_query_id || '');
  const q = await db.one('SELECT * FROM bot_callback_queries WHERE id = $1 AND bot_id = $2', [id, bot.user_id]);
  if (!q) throw badRequest('query_not_found', 'query is too old or invalid');
  if (q.answered) return true;
  await db.query('UPDATE bot_callback_queries SET answered = TRUE WHERE id = $1', [id]);
  const text = p.text === undefined ? '' : v.str(String(p.text), { field: 'text', max: 200 }) || '';
  let url = null;
  if (p.url) url = parseHttpsUrl(p.url, 'url');
  bus.emit('rt:emit', {
    event: 'bot:callback_answer',
    payload: { callback_query_id: id, message_id: q.message_id, text, show_alert: p.show_alert === true || p.show_alert === 'true', url },
    userIds: [q.user_id],
  });
  return true;
}

async function setWebhook(bot, p) {
  const url = p.url ? parseHttpsUrl(p.url, 'url') : null;
  const secret = p.secret_token ? String(p.secret_token) : null;
  if (secret && !/^[A-Za-z0-9_-]{1,256}$/.test(secret)) throw badRequest('invalid_secret', 'secret_token: 1–256 characters A-Z a-z 0-9 _ -');
  // which event format the hook gets: v1 updates, or (set through API v2) signed Hushavia events
  await db.tx(async (c) => {
    const changed = await c.query(`UPDATE bots SET webhook_url = $2, webhook_secret = $3, webhook_error = NULL,
      webhook_error_at = NULL, api_version = $4, allowed_updates = COALESCE($6::text[], allowed_updates) WHERE user_id = $1 AND token_hash = $5 RETURNING user_id`, [
      bot.user_id, url, url ? secret : null, ['v2', 'cls'].includes(p.api_version) ? p.api_version : 'v1', bot.token_hash, updateFilter(p.allowed_updates),
    ]);
    if (!changed.rowCount) throw unauthorized('invalid_token', 'Invalid bot token');
    if (bool(p.drop_pending_updates)) await c.query('DELETE FROM bot_updates WHERE bot_id = $1', [bot.user_id]);
  });
  waiters.emit(`bot:${bot.user_id}`);
  if (url) deliverWebhook(bot.user_id).catch(() => {});
  return true;
}

async function getWebhookInfo(bot) {
  const b = await db.one('SELECT webhook_url, webhook_error, webhook_error_at, allowed_updates FROM bots WHERE user_id = $1', [bot.user_id]);
  const n = await db.one('SELECT count(*)::int AS n FROM bot_updates WHERE bot_id = $1', [bot.user_id]);
  return {
    url: b.webhook_url || '',
    pending_update_count: n.n,
    allowed_updates: b.allowed_updates,
    ...(b.webhook_error ? { last_error_message: b.webhook_error, last_error_date: unix(b.webhook_error_at) } : {}),
  };
}

/** Runs a Bot API method. `file` = multer upload for sendPhoto / sendDocument. */
async function callMethod(token, method, params = {}, file = null) {
  const bot = await authenticate(token, method);
  const limit = await db.one(`INSERT INTO bot_api_limits(bot_id,hits,expires_at) VALUES ($1,1,now()+interval '10 seconds')
    ON CONFLICT(bot_id) DO UPDATE SET hits=CASE WHEN bot_api_limits.expires_at<=now() THEN 1 ELSE bot_api_limits.hits+1 END,
    expires_at=CASE WHEN bot_api_limits.expires_at<=now() THEN now()+interval '10 seconds' ELSE bot_api_limits.expires_at END
    RETURNING hits, GREATEST(1,ceil(extract(epoch FROM expires_at-now()))) AS retry`, [bot.user_id]);
  if (limit.hits > 120) throw tooMany(Number(limit.retry), 'Too many requests — slow down');
  // a business bot answering as the person who connected it
  if (params.business_connection_id != null && params.business_connection_id !== '' && method !== 'business.get') return businessCall(bot, method, params, file);
  switch (method) {
    case 'business.get':
      return require('./businessbot.service').forBot(bot.user_id, params.business_connection_id); // eslint-disable-line global-require
    case 'profile.get':
      return { name: bot.first_name || '', description: bot.about || '', short_description: bot.bio || '', menu_url: bot.menu_url || null };
    case 'topics.unpin':
    case 'topics.unpinGeneral': {
      const chat = await botChat(bot, params.chat_id);
      if (chat.type !== 'group' || !chat.is_forum) throw badRequest('not_a_forum', 'Topics are not enabled');
      chatService.requireRight(chat, 'pin_messages');
      const id = method === 'topics.unpin' ? v.id(params.message_thread_id, 'message_thread_id') : null;
      if (id && !await db.one('SELECT id FROM chat_topics WHERE chat_id=$1 AND id=$2', [chat.id, id])) {
        throw badRequest('topic_not_found', 'Topic not found');
      }
      await db.query('DELETE FROM pinned_messages p USING messages m WHERE p.chat_id=$1 AND m.chat_id=$1 AND m.id=p.message_id AND m.topic_id IS NOT DISTINCT FROM $2::bigint', [chat.id, id]);
      await chatService.emitUpdated(chat.id);
      return true;
    }
    case 'topics.create':
    case 'topics.edit':
    case 'topics.close':
    case 'topics.reopen':
    case 'topics.delete': {
      const topics = require('./topic.service');
      const chat = await botChat(bot, params.chat_id);
      chatService.requireRight(chat, method === 'topics.delete' ? 'delete_messages' : 'change_info');
      if (method === 'topics.create') return topics.create(bot.user_id, chat.id, { title: params.name, icon_color: params.icon_color });
      const id = v.id(params.message_thread_id, 'message_thread_id');
      if (method === 'topics.delete') await topics.remove(bot.user_id, chat.id, id);
      else await topics.update(bot.user_id, chat.id, id, method === 'topics.edit' ?
        { title: params.name || undefined } : { is_closed: method === 'topics.close' });
      return true;
    }
    case 'chats.promote':
      await chatService.setMemberRole(bot.user_id, params.chat_id, params.user_id, params.role, { rights: params.rights });
      return true;
    case 'chats.title':
    case 'chats.description': {
      const patch = method === 'chats.title' ? { title: v.str(params.title, { field: 'title', min: 1, max: 128, required: true }) }
        : { description: params.description || '' };
      await chatService.updateGroup(bot.user_id, params.chat_id, patch);
      return true;
    }
    case 'polls.stop': {
      const chat = await botChat(bot, params.chat_id);
      const id = v.id(params.message_id, 'message_id');
      const owned = await db.one("SELECT id FROM messages WHERE id=$1 AND chat_id=$2 AND sender_id=$3 AND type='poll' AND deleted_at IS NULL", [id, chat.id, bot.user_id]);
      if (!owned) throw badRequest('invalid_poll', 'Poll not found or not sent by this bot');
      return classicPoll(await require('./message.service').closePoll(bot.user_id, id));
    }
    case 'messages.copy':
    case 'messages.copyMany':
    case 'messages.forwardMany':
      return forwardMessage(bot, params, method !== 'messages.forwardMany', method !== 'messages.copy');
    case 'me':
      return { ...botUser(bot), can_join_groups: true, can_read_all_group_messages: !bot.group_privacy, supports_inline_queries: !!bot.inline_placeholder };
    case 'updates':
      return getUpdates(bot, params);
    case 'webhook.set':
      return setWebhook(bot, params);
    case 'webhook.delete':
      return setWebhook(bot, { url: '', drop_pending_updates: params.drop_pending_updates });
    case 'webhook.info':
      return getWebhookInfo(bot);
    case 'webhook.failed':
      return db.many('SELECT id, attempts, reason, failed_at FROM bot_failed_updates WHERE bot_id=$1 ORDER BY id DESC LIMIT 100', [bot.user_id]);
    case 'webhook.retry': {
      const id = v.id(params.id, 'id');
      const restored = await db.tx(c => restoreEvent(c, bot.user_id, id));
      waiters.emit(`bot:${bot.user_id}`);
      if (bot.webhook_url) deliverWebhook(bot.user_id).catch(() => {});
      return { update_id: restored.id };
    }
    case 'media.publish':
    case 'media.replace': {
      // Classic passes a lazy resolver as a server argument, never from request JSON.
      if (typeof file !== 'function') throw badRequest('invalid_media', 'Use the Classic media endpoint');
      const chat = await botChat(bot, params.chat_id);
      const service = require('./message.service');
      const markup = parseReplyMarkup(params.reply_markup, bot.username);
      if (method === 'media.replace') {
        const { m } = await botMessage(bot, params);
        if (!['image','video','voice','file','text'].includes(m.type) || m.meta?.view_once) throw badRequest('invalid_media', 'Cannot replace this message');
        const [item] = await file(bot);
        if (m.album_id && !['image','video'].includes(item.type)) throw badRequest('invalid_media', 'Albums require a photo or video');
        if (m.meta?.bot_audio_group && !item.audio) throw badRequest('invalid_media', 'An audio album requires audio');
        const row = await service.replaceBotMedia(bot.user_id, chat.id, m, item, params.reply_markup === undefined ? m.reply_markup : markup);
        await emitEdited(chat, row.id);
        return toBotMessage(row, chat);
      }
      const items = await file(bot);
      const group = items.length > 1 ? crypto.randomUUID() : null;
      const messages = await service.publishBotMedia(bot.user_id, chat.id, items.map((item, index) => ({
        ...item, album_id: group, silent: bool(params.disable_notification),
        reply_to_id: params.reply_to_message_id, topic_id: params.message_thread_id,
        client_id: params.client_id ? sha256(`${chat.id}:${String(params.client_id)}${group ? ':' + index : ''}`) : null,
      })), markup);
      return Promise.all(messages.map(row => toBotMessage(row, chat)));
    }
    case 'messages.send':
      return sendMessage(bot, params);
    case 'gifts.send':
      return require('./botextras.service').sendGift(bot, params); // eslint-disable-line global-require
    case 'gifts.budget': {
      const extras = require('./botextras.service'); // eslint-disable-line global-require
      return extras.gifts(bot.user_id, Number(bot.gift_budget_month) || 0);
    }
    case 'paid.send':
      return require('./botextras.service').sendPaid(bot, params, file, { botChat, toBotMessage, parseReplyMarkup }); // eslint-disable-line global-require
    case 'paid.buyers':
      return require('./botextras.service').paidBuyers(bot, params); // eslint-disable-line global-require
    case 'chats.boosts':
      return require('./botextras.service').boosts(bot, await botChat(bot, params.chat_id)); // eslint-disable-line global-require
    case 'photos.send':
      if (!file) throw badRequest('file_required', 'upload the photo as multipart field "photo"');
      return sendMessage(bot, params, 'image', file);
    case 'files.send':
      if (!file) throw badRequest('file_required', 'upload the file as multipart field "document"');
      return sendMessage(bot, params, 'file', file);
    case 'messages.edit':
      return editMessageText(bot, params);
    case 'messages.edit-caption':
      return editMessageText(bot, params, true);
    case 'messages.edit-buttons':
      return editMessageReplyMarkup(bot, params);
    case 'messages.deleteMany': {
      const chat = await botChat(bot, params.chat_id);
      const ids = v.idList(params.message_ids, 'message_ids', 100);
      if (!ids.length) throw badRequest('invalid_input', 'At least one message ID required');
      await require('./message.service').deleteMessages(bot.user_id, chat.id, { message_ids: ids, for_everyone: true });
      return true;
    }
    case 'messages.delete':
      return deleteMessage(bot, params);
    case 'buttons.answer':
      return answerCallbackQuery(bot, params);
    case 'commands.set': {
      let cmds = params.commands;
      if (typeof cmds === 'string') cmds = JSON.parse(cmds);
      await db.query('UPDATE bots SET commands = $2 WHERE user_id = $1', [bot.user_id, JSON.stringify(parseCommands(cmds))]);
      bus.emit('user:updated', { userId: bot.user_id });
      return true;
    }
    case 'commands.get':
      return (await db.one('SELECT commands FROM bots WHERE user_id = $1', [bot.user_id])).commands || [];
    case 'commands.delete':
      await db.query(`UPDATE bots SET commands = '[]' WHERE user_id = $1`, [bot.user_id]);
      return true;
    case 'inline.answer':
      return answerInlineQuery(bot, params);
    case 'chat.action':
      return sendChatAction(bot, params);
    case 'polls.send':
      return sendPoll(bot, params);
    case 'locations.send':
      return sendLocation(bot, params);
    case 'messages.forward':
      return forwardMessage(bot, params);
    case 'messages.pin': {
      const chat = await botChat(bot, params.chat_id);
      await require('./message.service').pinMessage(bot.user_id, chat.id, params.message_id);
      return true;
    }
    case 'messages.unpin': {
      const chat = await botChat(bot, params.chat_id);
      let id = params.message_id;
      if (id == null) {
        if (chat.type !== 'private') chatService.requireRight(chat, 'pin_messages');
        const pin = await db.one('SELECT message_id FROM pinned_messages WHERE chat_id=$1 ORDER BY pinned_at DESC LIMIT 1', [chat.id]);
        if (!pin) return true;
        id = pin.message_id;
      }
      await require('./message.service').unpinMessage(bot.user_id, chat.id, id);
      return true;
    }
    case 'chats.member':
      return getChatMember(bot, params);
    case 'chats.member-count': {
      const chat = await botChat(bot, params.chat_id);
      return (await db.one('SELECT count(*)::int AS n FROM chat_members WHERE chat_id = $1', [chat.id])).n;
    }
    case 'me.set':
      return setProfile(bot, params);
    case 'chats.get': {
      const chat = await botChat(bot, params.chat_id);
      return { id: chat.id, type: chat.type, is_forum: !!chat.is_forum, title: chat.title || undefined, description: chat.description || undefined,
        ...(chat.type === 'group' ? { permissions: memberPerms(chat.member_perms) } : {}),
        ...(chatService.ADMIN_ROLES.includes(chat.my_role) && chat.invite_code ? { invite_link: inviteLink(chat.invite_code) } : {}) };
    }
    // ---- group management (the bot needs to be an admin with the right to do it, like a person)
    case 'chats.ban': {
      const chat = await botChat(bot, params.chat_id);
      await chatService.removeMember(bot.user_id, chat.id, params.user_id);
      return true;
    }
    case 'chats.unban': {
      const chat = await botChat(bot, params.chat_id);
      await chatService.unbanMember(bot.user_id, chat.id, params.user_id).catch((e) => {
        if (e.code !== 'not_banned') throw e; // already allowed back: nothing to do
      });
      return true;
    }
    case 'chats.restrict': {
      // minutes: 0 lifts it; anything else is rounded up to 1 hour, 1 day, 1 week or 1 year
      const chat = await botChat(bot, params.chat_id);
      const want = Math.max(0, Number(params.minutes) || 0);
      const minutes = want === 0 ? 0 : [60, 1440, 10080, 525600].find((m) => m >= want) || 525600;
      await chatService.restrictMember(bot.user_id, chat.id, params.user_id, minutes);
      return true;
    }
    // ---- what one member may send (needs the right to remove members)
    case 'chats.limit': {
      const chat = await botChat(bot, params.chat_id);
      let limits = params.limits;
      if (typeof limits === 'string') limits = JSON.parse(limits);
      return chatService.limitMember(bot.user_id, chat.id, params.user_id, limits, params.minutes);
    }
    // ---- sticker packs the bot owns
    case 'stickers.pack.create': {
      const sticker = require('./sticker.service'); // eslint-disable-line global-require
      let slug = null;
      if (params.name != null) {
        slug = String(params.name).toLowerCase();
        if (!/^[a-z0-9_]{1,64}$/.test(slug)) throw badRequest('invalid_input', 'name: letters, digits and _ (up to 64)');
        if (await db.one('SELECT 1 AS x FROM sticker_packs WHERE slug = $1', [slug])) throw badRequest('name_taken', 'A sticker pack with this name already exists');
      }
      const pack = await sticker.createPack(bot.user_id, { title: params.title, is_public: true });
      if (slug) await db.query('UPDATE sticker_packs SET slug = $2 WHERE id = $1', [pack.id, slug]);
      return stickerPackOut(bot, pack.id);
    }
    case 'stickers.pack.get':
      return stickerPackOut(bot, (await botPack(bot, params.pack, false)).id);
    case 'stickers.pack.delete': {
      const p = await botPack(bot, params.pack);
      await require('./sticker.service').deletePack(bot.user_id, p.id); // eslint-disable-line global-require
      return true;
    }
    case 'stickers.add': {
      const p = await botPack(bot, params.pack);
      if (!file) throw badRequest('file_required', 'upload the sticker image as multipart field "file"');
      if (!/^image\/(png|webp|gif)$/i.test(file.mimetype || '')) throw badRequest('invalid_media', 'A sticker is a PNG, WebP or GIF image up to 1 MB');
      const media = await require('./media.service').registerUpload(bot.user_id, file, { kind: 'sticker' }); // eslint-disable-line global-require
      const st = await require('./sticker.service').addSticker(bot.user_id, p.id, { media_id: media.id, emoji: params.emoji }); // eslint-disable-line global-require
      return { sticker: `sticker:${st.id}`, emoji: st.emoji, url: st.url };
    }
    case 'stickers.remove': {
      const id = stickerIdOf(params.sticker);
      const row = await db.one('SELECT s.pack_id FROM stickers s JOIN sticker_packs p ON p.id = s.pack_id WHERE s.id = $1 AND p.owner_id = $2', [id, bot.user_id]);
      if (!row) throw badRequest('sticker_not_found', 'Not a sticker in one of this bot’s packs');
      await require('./sticker.service').removeSticker(bot.user_id, row.pack_id, id); // eslint-disable-line global-require
      return true;
    }
    case 'stickers.send': {
      const chat = await botChat(bot, params.chat_id);
      const body = { type: 'sticker', sticker_id: stickerIdOf(params.sticker), topic_id: params.message_thread_id, silent: bool(params.disable_notification) };
      if (params.client_id) body.client_id = sha256(`${chat.id}:${String(params.client_id)}`);
      if (params.reply_to_message_id) body.reply_to_id = params.reply_to_message_id;
      const msg = await require('./message.service').sendMessage(bot.user_id, chat.id, body, { replyMarkup: parseReplyMarkup(params.reply_markup, bot.username) }); // eslint-disable-line global-require
      return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
    }
    // ---- a person's profile photo, as that person lets strangers see it
    case 'users.photos': {
      const id = v.id(params.user_id, 'user_id');
      // only people the bot knows: they started it, or share a group or channel with it
      const known = await db.one(
        `SELECT 1 AS x FROM chat_members a JOIN chat_members b ON b.chat_id = a.chat_id WHERE a.user_id = $1 AND b.user_id = $2 LIMIT 1`,
        [bot.user_id, id],
      );
      if (!known) throw badRequest('user_not_found', 'The bot can see photos only of people who started it or share a group with it');
      const users = await require('./user.service').getUsersMap(bot.user_id, [id]); // eslint-disable-line global-require
      const u = users.get(id);
      const row = await db.one('SELECT avatar_media_id FROM users WHERE id = $1', [id]);
      if (!u || !u.avatar_url || !row?.avatar_media_id) return { total: 0, photos: [] };
      const md = await db.one('SELECT id, width, height, size_bytes FROM media WHERE id = $1', [row.avatar_media_id]);
      if (!md) return { total: 0, photos: [] };
      return { total: 1, photos: [{ file_id: String(md.id), width: md.width || 640, height: md.height || 640, file_size: Number(md.size_bytes), url: u.avatar_url }] };
    }
    // ---- invite links (needs the right to invite people)
    case 'chats.invite.create': {
      const chat = await botChat(bot, params.chat_id);
      let hours = params.expire_hours;
      if (params.expire_date != null && hours == null) { // Classic: a unix time
        const left = Number(params.expire_date) * 1000 - Date.now();
        if (!(left > 0)) throw badRequest('invalid_input', 'expire_date must be in the future');
        hours = Math.max(1, Math.ceil(left / 3600000));
      }
      const row = await chatService.createInvite(bot.user_id, chat.id, { name: params.name, expire_hours: hours, usage_limit: params.member_limit ?? params.usage_limit });
      return inviteOut(row);
    }
    case 'chats.invite.list': {
      const chat = await botChat(bot, params.chat_id);
      const r = await chatService.listInvites(bot.user_id, chat.id);
      return { primary: r.primary ? inviteLink(r.primary) : null, links: r.links.map(inviteOut) };
    }
    case 'chats.invite.revoke': {
      const chat = await botChat(bot, params.chat_id);
      const code = inviteCodeOf(params.invite_link ?? params.code);
      const row = await db.one('SELECT * FROM chat_invites WHERE chat_id = $1 AND code = $2', [chat.id, code]);
      if (!row) throw badRequest('invite_not_found', 'Invite link not found');
      await chatService.revokeInvite(bot.user_id, chat.id, code);
      return inviteOut({ ...row, revoked: true });
    }
    case 'chats.invite.primary': {
      const chat = await botChat(bot, params.chat_id);
      return inviteLink((await chatService.regenerateInvite(bot.user_id, chat.id)).invite_code);
    }
    // ---- group settings (needs the right to change the group's info)
    case 'chats.photo': {
      const chat = await botChat(bot, params.chat_id);
      if (params.remove === true || params.remove === 'true') {
        await chatService.setGroupAvatar(bot.user_id, chat.id, null);
        return true;
      }
      if (!file) throw badRequest('file_required', 'upload the photo as multipart field "photo"');
      if (!/^image\/(jpeg|png|webp)$/i.test(file.mimetype || '')) throw badRequest('invalid_media', 'The group photo must be a JPEG, PNG or WebP image');
      chatService.requireRight(chat, 'change_info'); // before the upload is kept
      const media = await require('./media.service').registerUpload(bot.user_id, file, { kind: 'image' });
      await chatService.setGroupAvatar(bot.user_id, chat.id, media.id);
      return true;
    }
    case 'chats.permissions': {
      const chat = await botChat(bot, params.chat_id);
      let perms = params.permissions;
      if (typeof perms === 'string') perms = JSON.parse(perms);
      if (!perms || typeof perms !== 'object' || Array.isArray(perms)) throw badRequest('invalid_input', 'permissions: an object such as {"media": false, "links": false}');
      const known = ['media', 'links', 'polls', 'stickers', 'voice'];
      const unknown = Object.keys(perms).filter((k) => !known.includes(k));
      if (unknown.length) throw badRequest('invalid_input', `Unknown permission: ${unknown.join(', ')} (use ${known.join(', ')})`);
      const current = (await db.one('SELECT member_perms FROM chats WHERE id = $1', [chat.id])).member_perms || {};
      await chatService.updateGroup(bot.user_id, chat.id, { member_perms: { ...current, ...perms } });
      return memberPerms((await db.one('SELECT member_perms FROM chats WHERE id = $1', [chat.id])).member_perms);
    }
    // ---- live location
    case 'locations.live.edit':
    case 'locations.live.stop': {
      const { m } = await botMessage(bot, params);
      const stop = method === 'locations.live.stop';
      const r = await require('./message.service').updateLiveLocation(bot.user_id, m.id, stop ? { stop: true } // eslint-disable-line global-require
        : { lat: params.latitude, lng: params.longitude, heading: params.heading, accuracy: params.horizontal_accuracy });
      if (r.ended && !stop) throw badRequest('live_location_ended', 'This live location has ended');
      const chat = await botChat(bot, params.chat_id);
      return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [m.id]), chat);
    }
    // ---- a dice or another game emoji with a random value the bot can't choose
    case 'dice.send': {
      const chat = await botChat(bot, params.chat_id);
      const emoji = params.emoji || '🎲';
      const sides = DICE[emoji];
      if (!sides) throw badRequest('invalid_input', `emoji: one of ${Object.keys(DICE).join(' ')}`);
      const value = crypto.randomInt(1, sides + 1);
      const body = { type: 'text', text: `${emoji} ${value}`, topic_id: params.message_thread_id, silent: bool(params.disable_notification) };
      if (params.client_id) body.client_id = sha256(`${chat.id}:${String(params.client_id)}`);
      if (params.reply_to_message_id) body.reply_to_id = params.reply_to_message_id;
      const msg = await require('./message.service').sendMessage(bot.user_id, chat.id, body, { // eslint-disable-line global-require
        meta: { dice: { emoji, value } }, replyMarkup: parseReplyMarkup(params.reply_markup, bot.username),
      });
      return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [msg.id]), chat);
    }
    case 'chats.leave': {
      const chat = await botChat(bot, params.chat_id);
      await chatService.leaveChat(bot.user_id, chat.id);
      return true;
    }
    case 'chats.admins': {
      const chat = await botChat(bot, params.chat_id);
      const rows = await db.many(
        `SELECT u.*, cm.role, cm.admin_rights, cm.admin_title, cm.promoted_by FROM chat_members cm JOIN users u ON u.id = cm.user_id WHERE cm.chat_id = $1 AND cm.role IN ('owner', 'admin')
         ORDER BY cm.role = 'owner' DESC, cm.joined_at`,
        [chat.id],
      );
      return rows.map(r => memberInfo(r, chat, bot.user_id));
    }
    case 'chats.join-request': {
      const chat = await botChat(bot, params.chat_id);
      const approve = params.approve === true || params.approve === 'true';
      await chatService.resolveJoinRequest(bot.user_id, chat.id, params.user_id, approve);
      return true;
    }
    case 'messages.react': {
      const chat = await botChat(bot, params.chat_id);
      const m = await db.one('SELECT id FROM messages WHERE id = $1 AND chat_id = $2 AND deleted_at IS NULL', [v.id(params.message_id, 'message_id'), chat.id]);
      if (!m) throw badRequest('message_not_found', 'message not found');
      await require('./message.service').react(bot.user_id, m.id, params.emoji || null); // eslint-disable-line global-require
      return true;
    }
    case 'contacts.send': {
      const chat = await botChat(bot, params.chat_id);
      const name = [params.first_name, params.last_name].filter(Boolean).join(' ') || params.name;
      const sent = await require('./message.service').sendMessage(bot.user_id, chat.id, { // eslint-disable-line global-require
        type: 'contact', topic_id: params.message_thread_id, silent: bool(params.disable_notification),
        contact: { name, phone: params.phone_number || params.phone || null, email: params.email || null },
        reply_to_id: params.reply_to_message_id || undefined,
      });
      return toBotMessage(await db.one('SELECT * FROM messages WHERE id = $1', [sent.id]), chat);
    }
    default:
      throw new AppError(404, 'method_not_found', `Unknown method "${method}" — see the Hushavia Bot API docs`);
  }
}

// ------------------------------------------------------------------ inline mode
const inlineQueries = new Map(); // id → { botId, userId, results, at }
const inlineWaiters = new EventEmitter();
inlineWaiters.setMaxListeners(0);

function parseInlineResults(raw) {
  let list = raw;
  if (typeof list === 'string') list = JSON.parse(list);
  if (!Array.isArray(list) || list.length > 50) throw badRequest('invalid_results', 'results must be a list of up to 50 items');
  return list.map((r, i) => {
    const text = v.str(String((r && (r.text || r.message_text)) || ''), { field: 'text', min: 1, max: 4096 });
    const out = {
      id: String((r && r.id) || i).slice(0, 64),
      title: v.str(String((r && r.title) || cut(text, 64)), { field: 'title', min: 1, max: 128 }),
      description: v.str(String((r && r.description) || ''), { field: 'description', max: 256 }) || '',
      text,
    };
    if (r && r.thumb_url) out.thumb_url = parseHttpsUrl(r.thumb_url, 'thumb_url');
    if (r && r.reply_markup) {
      const mk = parseReplyMarkup(r.reply_markup);
      if (mk && mk.inline_keyboard) out.reply_markup = mk;
    }
    return out;
  });
}

/** Bot API inline.answer: the bot's results for an inline query. */
async function answerInlineQuery(bot, p) {
  const id = String(p.inline_query_id || '');
  const q = inlineQueries.get(id);
  if (!q || q.botId !== bot.user_id) throw badRequest('query_not_found', 'query is too old or invalid');
  q.results = parseInlineResults(p.results);
  inlineWaiters.emit(id);
  return true;
}

/** A user typed "@bot query" in a chat: ask the bot and wait (briefly) for its results. */
async function inlineQuery(userId, query = {}) {
  await settings.requireFeature('feature_bots', 'Bots');
  const username = String(query.username || '').replace(/^@/, '');
  const bot = await db.one(
    `SELECT b.user_id, b.inline_placeholder, u.username FROM bots b JOIN users u ON u.id = b.user_id
     WHERE lower(u.username) = lower($1) AND b.status = 'active' AND u.status = 'active' AND b.inline_placeholder IS NOT NULL`,
    [username],
  );
  if (!bot) return { bot: null, results: [] };
  rateLimit.enforce(`inline:${userId}`, 40, 60 * 1000, 'Slow down');
  const id = crypto.randomBytes(10).toString('hex');
  inlineQueries.set(id, { botId: bot.user_id, userId, results: null, at: Date.now() });
  for (const [k, q] of inlineQueries) if (Date.now() - q.at > 5 * 60 * 1000) inlineQueries.delete(k);
  const from = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  const text = v.str(String(query.q || ''), { field: 'q', max: 256 }) || '';
  const queued = await enqueue(bot.user_id, { inline_query: { id, from: botUser(from), query: text, offset: '' } });
  if (queued && !inlineQueries.get(id)?.results) await new Promise((resolve) => {
    const t = setTimeout(done, Math.min(10000, Number(query.timeout_ms) || 8000));
    function done() {
      clearTimeout(t);
      inlineWaiters.removeListener(id, done);
      resolve();
    }
    inlineWaiters.once(id, done);
  });
  const q = inlineQueries.get(id);
  return {
    bot: { id: bot.user_id, username: bot.username, placeholder: bot.inline_placeholder },
    query_id: id,
    results: (q && q.results) || [],
  };
}

/** The user picked one of the results: it is sent from them "via @bot". */
async function sendInlineResult(userId, body = {}) {
  const q = inlineQueries.get(String(body.query_id || ''));
  if (!q || q.userId !== userId || !q.results) throw badRequest('query_not_found', 'These results expired. Type the query again.');
  const r = q.results.find((x) => x.id === String(body.result_id));
  if (!r) throw badRequest('result_not_found', 'Result not found');
  const messageService = require('./message.service'); // eslint-disable-line global-require
  return messageService.sendMessage(userId, body.chat_id, { text: r.text, reply_to_id: body.reply_to_id }, {
    viaBotId: q.botId,
    replyMarkup: r.reply_markup || null,
  });
}

// ------------------------------------------------------------------ user side: buttons & mini apps
/** A user tapped an inline button with callback_data. Returns the query id; the answer arrives as bot:callback_answer. */
async function pressButton(userId, messageIdRaw, body = {}) {
  const m = await db.one('SELECT * FROM messages WHERE id = $1 AND deleted_at IS NULL', [v.id(messageIdRaw, 'message_id')]);
  if (!m) throw notFound('message_not_found', 'Message not found');
  await chatService.requireMember(m.chat_id, userId);
  const data = String(body.data || '');
  const buttons = ((m.reply_markup && m.reply_markup.inline_keyboard) || []).flat();
  if (!buttons.some((b) => b.callback_data === data)) throw badRequest('invalid_button', 'This button is no longer available');
  const bot = await db.one(`SELECT b.user_id FROM bots b WHERE b.user_id = $1 AND b.status = 'active'`, [m.via_bot_id || m.sender_id]);
  if (!bot) throw badRequest('bot_unavailable', 'This bot is not available');
  rateLimit.enforce(`botbtn:${userId}`, 30, 60 * 1000, 'Slow down');
  const id = crypto.randomBytes(12).toString('hex');
  const botfather = require('./botforge.service'); // eslint-disable-line global-require
  const sysbots = require('./sysbots.service'); // eslint-disable-line global-require
  if (botfather.isBotForge(bot.user_id) || sysbots.which(bot.user_id)) {
    const run = sysbots.which(bot.user_id)
      ? () => sysbots.onCallback(bot.user_id, userId, m.chat_id, data, m.id)
      : () => botfather.onCallback(userId, m.chat_id, m.id, data);
    setImmediate(() => run().catch((err) => console.error('system bot error', err))); // eslint-disable-line no-console
    // the app starts listening for the answer once this request returns
    setTimeout(() => bus.emit('rt:emit', { event: 'bot:callback_answer', payload: { callback_query_id: id, message_id: m.id, text: '' }, userIds: [userId] }), 400).unref();
    return { callback_query_id: id };
  }
  await db.query('INSERT INTO bot_callback_queries (id, bot_id, user_id, message_id) VALUES ($1, $2, $3, $4)', [id, bot.user_id, userId, m.id]);
  const chat = await db.one('SELECT id, type, title FROM chats WHERE id = $1', [m.chat_id]);
  const from = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  const queued = await enqueue(bot.user_id, {
    callback_query: { id, from: botUser(from), data, ...(m.via_bot_id
      ? { inline_message_id: id, chat_instance: crypto.createHmac('sha256', require('../config').jwtSecret).update(String(m.chat_id)).digest('hex').slice(0, 24) }
      : { message: await toBotMessage(m, chat), chat_instance: String(m.chat_id) }) },
  });
  if (!queued) {
    await db.query('DELETE FROM bot_callback_queries WHERE id=$1', [id]);
    throw badRequest('button_disabled', 'This bot is not accepting button presses');
  }
  return { callback_query_id: id };
}

function webAppSecret(tokenHash) {
  return crypto.createHmac('sha256', 'HushaviaMiniApp').update(tokenHash).digest();
}

/** Signed launch data for a mini app (opened from a web_app button or the bot's menu). */
async function webAppInit(userId, botIdRaw, body = {}) {
  await settings.requireFeature('feature_bots', 'Bots');
  const bot = await db.one(`SELECT b.*, u.username FROM bots b JOIN users u ON u.id = b.user_id WHERE b.user_id = $1 AND b.status = 'active'`, [
    v.id(botIdRaw, 'bot_id'),
  ]);
  if (!bot) throw notFound('bot_not_found', 'Bot not found');
  const me = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  const queryId = crypto.randomBytes(12).toString('hex');
  const fields = {
    auth_date: String(Math.floor(Date.now() / 1000)),
    query_id: queryId,
    user: JSON.stringify(botUser(me)),
  };
  if (body.chat_id) {
    const chatId = v.id(body.chat_id, 'chat_id');
    const member = await db.one('SELECT 1 FROM chat_members WHERE chat_id = $1 AND user_id = $2', [chatId, userId]);
    if (!member) throw forbidden('not_member', 'Not a member of this chat');
    fields.chat_id = String(chatId);
  }
  const check = Object.keys(fields).sort().map((k) => `${k}=${fields[k]}`).join('\n');
  const hash = crypto.createHmac('sha256', webAppSecret(bot.token_hash)).update(check).digest('hex');
  const initData = new URLSearchParams({ ...fields, hash }).toString();
  await require('./botplatform.service').activity(bot.user_id,true).catch(() => {});
  return { init_data: initData, url: bot.menu_url || null };
}

/** For bot developers' tests: verifies init data the way their server should. */
function verifyInitData(initData, botToken) {
  const params = new URLSearchParams(initData);
  const hash = params.get('hash');
  if (new Set(params.keys()).size !== [...params.keys()].length) return false;
  const issued = Number(params.get('auth_date'));
  const now = Math.floor(Date.now() / 1000);
  if (!Number.isSafeInteger(issued) || issued < now - 300 || issued > now + 30 || !params.get('query_id')) return false;
  params.delete('hash');
  const check = [...params.keys()].sort().map((k) => `${k}=${params.get(k)}`).join('\n');
  const expected = crypto.createHmac('sha256', webAppSecret(sha256(botToken))).update(check).digest('hex');
  return !!hash && /^[a-f0-9]{64}$/.test(hash) && crypto.timingSafeEqual(Buffer.from(hash), Buffer.from(expected));
}

/** Verify once at the developer's login endpoint; consume must atomically claim the query ID in shared storage. */
async function verifyInitDataOnce(initData, botToken, consume) {
  if (!verifyInitData(initData, botToken) || typeof consume !== 'function') return false;
  const p = new URLSearchParams(initData);
  return (await consume(sha256(botToken) + ':' + p.get('query_id'), Number(p.get('auth_date')) + 330)) === true;
}

/** The mini app called Hushavia.sendData(data) → the bot gets a web_app_data message. */
async function webAppData(userId, botIdRaw, body = {}) {
  const botId = v.id(botIdRaw, 'bot_id');
  const data = String(body.data || '');
  if (!data || Buffer.byteLength(data) > 4096) throw badRequest('invalid_input', 'data must be 1–4096 bytes');
  const bot = await db.one(`SELECT user_id FROM bots WHERE user_id = $1 AND status = 'active'`, [botId]);
  if (!bot) throw notFound('bot_not_found', 'Bot not found');
  rateLimit.enforce(`webapp:${userId}`, 20, 60 * 1000, 'Slow down');
  const chat = await chatService.getOrCreatePrivate(userId, botId);
  const from = await db.one('SELECT * FROM users WHERE id = $1', [userId]);
  await enqueue(botId, {
    message: {
      message_id: 0,
      from: botUser(from),
      chat: { id: chat.id, type: 'private', first_name: from.first_name, username: from.username },
      date: Math.floor(Date.now() / 1000),
      web_app_data: { data, button_text: v.str(String(body.button_text || ''), { field: 'button_text', max: 64 }) || '' },
    },
  });
  await require('./botplatform.service').activity(botId,false).catch(() => {});
  return { ok: true };
}

// ------------------------------------------------------------------ admin
async function adminList(query = {}) {
  const limit = v.limit(query.limit, 25, 100);
  const page = Math.max(1, parseInt(query.page, 10) || 1);
  const params = [];
  const where = [`u.status <> 'deleted'`];
  if (query.q) {
    params.push(`%${String(query.q).replace(/[\\%_]/g, (c) => `\\${c}`)}%`);
    where.push(`(u.username ILIKE $${params.length} OR u.first_name ILIKE $${params.length})`);
  }
  const w = `WHERE ${where.join(' AND ')}`;
  const total = await db.one(`SELECT count(*)::int AS n FROM bots b JOIN users u ON u.id = b.user_id ${w}`, params);
  params.push(limit, (page - 1) * limit);
  const rows = await db.many(
    `SELECT u.*, b.*, o.first_name AS owner_first, o.last_name AS owner_last, o.username AS owner_username,
            (SELECT count(*)::int FROM bot_updates x WHERE x.bot_id = b.user_id) AS pending,
            (SELECT count(*)::int FROM chat_members cm WHERE cm.user_id = b.user_id) AS chats
     FROM bots b JOIN users u ON u.id = b.user_id JOIN users o ON o.id = b.owner_id
     ${w} ORDER BY b.created_at DESC LIMIT $${params.length - 1} OFFSET $${params.length}`,
    params,
  );
  return {
    total: total.n,
    page,
    limit,
    bots: rows.map((r) => ({
      ...serializeBot(r, r, { pending: r.pending }),
      chats: r.chats,
      owner: { id: r.owner_id, name: `${r.owner_first || ''} ${r.owner_last || ''}`.trim(), username: r.owner_username },
    })),
  };
}

async function adminSetStatus(botIdRaw, active, reason) {
  const id = v.id(botIdRaw, 'bot_id');
  const r = await db.one(
    `UPDATE bots SET status = $2, disabled_reason = $3 WHERE user_id = $1 RETURNING user_id`,
    [id, active ? 'active' : 'disabled', active ? null : v.str(reason, { field: 'reason', max: 300 }) || null],
  );
  if (!r) throw notFound('bot_not_found', 'Bot not found');
  return { ok: true };
}

module.exports = {
  inlineQuery,
  sendInlineResult,
  createBot,
  listMyBots,
  consoleStats, consoleLogs,
  issueLimitedKey,
  consoleRetry,
  updateBot,
  regenerateToken,
  transferBot,
  deleteBot,
  authenticate,
  callMethod,
  sendMessageWithMedia,
  parseReplyMarkup,
  pressButton,
  webAppInit,
  webAppData,
  verifyInitData,
  verifyInitDataOnce,
  enqueue,
  sweep,
  adminList,
  adminSetStatus,
  toBotMessage,
  botUser,
  ownerBotsIn,
  _onNewMessage: onNewMessage,
};
