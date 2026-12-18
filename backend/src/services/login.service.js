'use strict';

/**
 * Login with Hushavia — for websites, through a bot the site owns.
 *
 *   1. The bot's owner lists the site's address(es) in the Developer Console (login_origins).
 *   2. The site sends the person to https://hushavia.com/developers/login/?bot=<username>
 *      &redirect_uri=<an https page on a listed address>&state=<random>.
 *   3. Signed in to Hushavia (web or the app), the person sees which bot and which site, and what the
 *      site gets (name and username — never phone or email), and allows it.
 *   4. The browser goes to redirect_uri?code=<one-time code>&state=<the same>.
 *   5. The site's server calls the Bot API (native key) login.exchange {code, redirect_uri} within
 *      2 minutes and gets the person; the code works once, for that bot and that redirect_uri only.
 */
const crypto = require('crypto');
const db = require('../db');
const settings = require('./settings.service');
const userService = require('./user.service');
const rateLimit = require('../utils/rateLimit');
const v = require('../utils/validate');
const { badRequest, forbidden, notFound } = require('../utils/errors');

const MAX_ORIGINS = 5;
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');

/** "https://shop.example.com" (no path); http only for localhost while developing. */
function originOf(raw, field = 'login_origins') {
  let u;
  try {
    u = new URL(String(raw || '').trim());
  } catch (_) {
    throw badRequest('invalid_origin', 'Use a website address like https://example.com', { field });
  }
  const local = u.protocol === 'http:' && ['localhost', '127.0.0.1'].includes(u.hostname);
  if ((u.protocol !== 'https:' && !local) || !u.hostname || u.username || u.password) {
    throw badRequest('invalid_origin', 'Use a website address like https://example.com', { field });
  }
  return u.origin;
}

/** The bot owner's list of addresses that may use Login with Hushavia (replaces the old list). */
function parseOrigins(list) {
  if (!Array.isArray(list)) throw badRequest('invalid_origin', 'login_origins must be a list of website addresses');
  const out = [...new Set(list.filter((x) => String(x || '').trim()).map((x) => originOf(x)))];
  if (out.length > MAX_ORIGINS) throw badRequest('too_many_origins', `Up to ${MAX_ORIGINS} addresses`);
  return out;
}

async function botFor(username, redirectRaw) {
  if (!(await settings.get('feature_bots'))) throw forbidden('feature_disabled', 'Bots are turned off right now');
  const name = String(username || '').trim().replace(/^@/, '');
  if (!/^[A-Za-z0-9_]{3,64}$/.test(name)) throw notFound('bot_not_found', 'This login link isn’t valid');
  const bot = await db.one(
    `SELECT u.id, u.first_name, u.username, u.avatar_media_id, u.is_verified, b.about, b.login_origins
       FROM bots b JOIN users u ON u.id = b.user_id JOIN users o ON o.id = b.owner_id
      WHERE lower(u.username) = lower($1) AND b.status = 'active' AND u.status = 'active' AND o.status = 'active'`,
    [name],
  );
  if (!bot) throw notFound('bot_not_found', 'This login link isn’t valid');
  let redirect;
  try {
    redirect = new URL(String(redirectRaw || ''));
  } catch (_) {
    throw badRequest('invalid_redirect', 'This login link isn’t valid');
  }
  if (redirect.hash || !(bot.login_origins || []).includes(redirect.origin)) {
    throw forbidden('redirect_not_allowed', 'This website isn’t allowed to use this bot for login');
  }
  return { bot, redirect };
}

/** What the person is asked to allow. */
async function check(userId, q = {}) {
  rateLimit.enforce(`login:check:${userId}`, 60, 60 * 1000, 'Please wait a moment');
  const { bot, redirect } = await botFor(q.bot, q.redirect_uri);
  const me = await db.one('SELECT first_name, last_name, username FROM users WHERE id = $1', [userId]);
  return {
    bot: { id: Number(bot.id), name: bot.first_name, username: bot.username, about: bot.about || '', verified: !!bot.is_verified,
      avatar_url: userService.avatarUrl(bot.avatar_media_id) },
    site: redirect.origin,
    you: { name: [me.first_name, me.last_name].filter(Boolean).join(' '), username: me.username || null },
    shares: ['name', 'username', 'id'],
  };
}

/** The person allowed it: a one-time code for the site (stored only as a hash). */
async function authorize(userId, body = {}) {
  rateLimit.enforce(`login:allow:${userId}`, 20, 60 * 1000, 'Please wait a moment');
  const { bot, redirect } = await botFor(body.bot, body.redirect_uri);
  const state = body.state == null ? '' : v.str(String(body.state), { field: 'state', max: 256 });
  const code = crypto.randomBytes(24).toString('base64url');
  await db.query(
    `INSERT INTO login_codes (code_hash, bot_id, user_id, redirect_uri) VALUES ($1, $2, $3, $4)`,
    [sha256(code), bot.id, userId, redirect.href],
  );
  const back = new URL(redirect.href);
  back.searchParams.set('code', code);
  if (state) back.searchParams.set('state', state);
  return { redirect: back.href };
}

/** Bot API login.exchange: the site's server turns the code into the person, once. */
async function exchange(bot, p = {}) {
  rateLimit.enforce(`login:exchange:${bot.user_id}`, 120, 60 * 1000, 'Too many requests — slow down');
  const code = String(p.code || '');
  if (!/^[A-Za-z0-9_-]{20,64}$/.test(code)) throw badRequest('invalid_code', 'This login code is not valid');
  // the code was stored with the address written the standard way ("https://shop.com" → "https://shop.com/"),
  // so the site's own spelling of the same address is written that way too before comparing
  let redirectUri = String(p.redirect_uri || '');
  try {
    redirectUri = new URL(redirectUri).href;
  } catch (_) { /* not an address: it can't match */ }
  const row = await db.one(
    `UPDATE login_codes SET used_at = now()
      WHERE code_hash = $1 AND bot_id = $2 AND redirect_uri = $3 AND used_at IS NULL AND expires_at > now()
      RETURNING user_id`,
    [sha256(code), bot.user_id, redirectUri],
  );
  if (!row) throw badRequest('invalid_code', 'This login code is not valid, was used already or expired');
  const u = await db.one(`SELECT id, first_name, last_name, username, avatar_media_id FROM users WHERE id = $1 AND status = 'active'`, [row.user_id]);
  if (!u) throw badRequest('invalid_code', 'This login code is not valid');
  return {
    user: { id: Number(u.id), first_name: u.first_name || '', last_name: u.last_name || '', username: u.username || null,
      avatar_url: userService.avatarUrl(u.avatar_media_id) },
  };
}

/** Old codes go (they're useless after 2 minutes anyway). */
async function sweep() {
  await db.query(`DELETE FROM login_codes WHERE expires_at < now() - interval '1 day'`);
}

module.exports = { parseOrigins, originOf, check, authorize, exchange, sweep };
