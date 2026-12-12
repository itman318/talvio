'use strict';

/**
 * Official helper bots built into the server (like BotForge / @HushaviaIDBot: no token, no webhook).
 *
 *  @HushaviaSupportBot — talk to the Hushavia team in a chat. Each message goes into a support ticket
 *                        (the same tickets the admin panel answers); team replies come back in this chat.
 *  @HushaviaSpamBot    — "is my account limited?" Shows any sending limit, why, and until when,
 *                        and lets a limited user ask the team to review it.
 *  @HushaviaButtonsBot — "Button Maker": posts with link buttons (see buttonbot.service.js).
 */
const crypto = require('crypto');
const db = require('../db');
const bus = require('../bus');
const { sha256 } = require('../utils/crypto');

const lazy = {
  messages: () => require('./message.service'), // eslint-disable-line global-require
  support: () => require('./support.service'), // eslint-disable-line global-require
  forge: () => require('./botforge.service'), // eslint-disable-line global-require
};

const BOTS = {
  support: {
    username: 'HushaviaSupportBot',
    name: 'Hushavia Support',
    bio: 'Questions, problems or ideas? Write here — the Hushavia team answers in this chat.',
    about: 'Write your question or problem and our team will reply right here. Photos of the problem help.',
    commands: [
      { command: 'start', description: 'How support works' },
      { command: 'new', description: 'Start a new request' },
      { command: 'status', description: 'My requests' },
      { command: 'close', description: 'Close my open request' },
    ],
  },
  spam: {
    username: 'HushaviaSpamBot',
    name: 'Account Status',
    bio: 'Check if your account can send messages freely — and ask for a review if it can’t.',
    about: 'Send me anything and I’ll tell you if your account has any limits.',
    commands: [
      { command: 'start', description: 'Check my account' },
      { command: 'appeal', description: 'Ask the team to review a limit' },
      { command: 'status', description: 'Check my appeals' },
    ],
  },
  login: {
    username: 'HushaviaCodes',
    name: 'Hushavia',
    bio: 'Login codes and security alerts for your account. Never share a code with anyone.',
    about: 'I send your Hushavia login codes here, so you don’t need email or SMS when you’re already logged in on another device.',
    commands: [],
  },
  wallet: {
    username: 'HushaviaWalletBot',
    name: 'Hushavia Wallet',
    bio: 'Coins that arrive, Hushavia Plus payments, your balance and coin prices — all in one chat.',
    about: 'I tell you when coins arrive and show your balance, deposit address and coin prices. I never ask for your 12 words.',
    commands: [
      { command: 'balance', description: 'My coins' },
      { command: 'deposit', description: 'My USDT address for adding coins' },
      { command: 'history', description: 'My last coin activity' },
      { command: 'price', description: 'Price of a coin, e.g. /price btc' },
      { command: 'prices', description: 'Main coins at a glance' },
    ],
  },
  plus: {
    username: 'HushaviaPlusBot',
    name: 'Hushavia Plus',
    bio: 'Hushavia Plus in one chat: your plan, what Plus gives, and buy or extend it with coins.',
    about: 'Check your Plus, see what it gives and buy or extend it with coins — in two taps.',
    commands: [
      { command: 'start', description: 'My Plus and the plans' },
      { command: 'perks', description: 'What Plus gives' },
    ],
  },
  verify: {
    username: 'HushaviaVerifyBot',
    name: 'Hushavia Verification',
    bio: 'Ask for a verified badge for your profile, business, channel or group.',
    about: 'Tell us who you are, add proof, and the Hushavia team checks it. Approved accounts get a verified badge.',
    commands: [
      { command: 'start', description: 'Ask for verification' },
      { command: 'status', description: 'My requests' },
      { command: 'help', description: 'How it works' },
      { command: 'cancel', description: 'Stop' },
    ],
  },
  buttons: {
    username: 'HushaviaButtonsBot',
    name: 'Button Maker',
    bio: 'Make posts with link buttons for your channel or group — no code needed.',
    about: 'Send me a post, then its buttons (“Text - link”). I’ll make it ready to publish or forward.',
    commands: [
      { command: 'new', description: 'Make a post with buttons' },
      { command: 'myposts', description: 'Change or delete posts I published' },
      { command: 'help', description: 'How it works' },
      { command: 'cancel', description: 'Stop' },
    ],
  },
};

const ids = {}; // key → user id
const TAG = 'chat:@HushaviaSupportBot'; // marks tickets opened from the bot (stored in support_tickets.device)

async function ensureOne(key) {
  if (ids[key]) return ids[key];
  const d = BOTS[key];
  let u = await db.one('SELECT id FROM users WHERE lower(username) = lower($1) AND is_bot', [d.username]);
  if (!u) {
    const owner = await lazy.forge().ensure();
    u = await db.tx(async (c) => {
      const row = (await c.query(
        `INSERT INTO users (phone, first_name, username, is_bot, is_verified, privacy_phone, privacy_group_add, privacy_calls, bio)
         VALUES (NULL, $1, $2, TRUE, TRUE, 'nobody', 'nobody', 'nobody', $3)
         ON CONFLICT DO NOTHING RETURNING id`,
        [d.name, d.username, d.bio],
      )).rows[0];
      if (!row) return null;
      await c.query(
        `INSERT INTO bots (user_id, owner_id, token_hash, about, commands, group_privacy) VALUES ($1, $2, $3, $4, $5, TRUE) ON CONFLICT DO NOTHING`,
        [row.id, owner, sha256(crypto.randomBytes(32).toString('hex')), d.about, JSON.stringify(d.commands)],
      );
      return row;
    });
    if (!u) u = await db.one('SELECT id FROM users WHERE lower(username) = lower($1)', [d.username]);
  }
  // keep the command list and description current after updates
  await db.query('UPDATE bots SET commands = $2, about = $3 WHERE user_id = $1', [u.id, JSON.stringify(d.commands), d.about]).catch(() => {});
  await require('./botavatar').ensureAvatar(u.id, d.username); // eslint-disable-line global-require
  ids[key] = Number(u.id);
  return ids[key];
}

async function ensure() {
  for (const k of Object.keys(BOTS)) await ensureOne(k); // eslint-disable-line no-await-in-loop
  return { ...ids };
}

/** Which built-in helper bot this user id is (or null). */
function which(id) {
  const n = Number(id);
  return Object.keys(ids).find((k) => ids[k] === n) || null;
}

/** A login code delivered to the person's Hushavia app (their other logged-in devices). */
async function sendLoginCode(userId, code, ip, device = null) {
  const me = await ensureOne('login');
  const chat = await require('./chat.service').getOrCreatePrivate(userId, me); // eslint-disable-line global-require
  const geo = require('../utils/geo'); // eslint-disable-line global-require
  const g = geo.lookup(ip);
  const dev = geo.deviceLabel(device);
  const text = [
    `🔐 Login code: **${code}**`,
    '',
    'Don’t give this code to anyone — not even someone who says they’re from Hushavia. We never ask for it.',
    '',
    '**Login attempt**',
    `📱 Device: ${dev || 'a new device'}`,
    `📍 Location: ${g.label || 'unknown'}`,
    g.ip ? `🌐 IP: ${g.ip}` : null,
    `🕓 Time: ${geo.localTime(new Date(), g.timezone)}`,
    '',
    'Wasn’t you? Don’t share the code — and turn on two-step verification in Settings → Privacy & security.',
  ].filter((x) => x !== null).join('\n');
  await lazy.messages().sendMessage(me, chat.id, { type: 'text', text }, {
    meta: { security_notice: true }, skipRateLimit: true,
    replyMarkup: { inline_keyboard: [[{ text: '📋 Copy code', copy_text: { text: String(code) } }]] },
  });
  return true;
}

/** "New login" in the Codes chat, with a one-tap "Not me — log it out". */
/** A security message in the user's @HushaviaCodes chat (never a login code). */
async function sendSecurityNotice(userId, text) {
  const me = await ensureOne('login');
  const chat = await require('./chat.service').getOrCreatePrivate(userId, me); // eslint-disable-line global-require
  await lazy.messages().sendMessage(me, chat.id, { type: 'text', text }, { meta: { security_notice: true }, skipRateLimit: true });
}

async function sendNewLogin(userId, sessionId, device, ip) {
  const me = await ensureOne('login');
  const chat = await require('./chat.service').getOrCreatePrivate(userId, me); // eslint-disable-line global-require
  const geo = require('../utils/geo'); // eslint-disable-line global-require
  const g = geo.lookup(ip);
  const text = [
    '🆕 **New login to your account**',
    '',
    `📱 Device: ${geo.deviceLabel(device) || 'a new device'}`,
    `📍 Location: ${g.label || 'unknown'}`,
    g.ip ? `🌐 IP: ${g.ip}` : null,
    `🕓 Time: ${geo.localTime(new Date(), g.timezone)}`,
    '',
    'Wasn’t you? Tap **Not me** — that device is logged out at once.',
  ].filter((x) => x !== null).join('\n');
  await lazy.messages().sendMessage(me, chat.id, { type: 'text', text }, {
    meta: { security_notice: true }, skipRateLimit: true,
    replyMarkup: { inline_keyboard: [[btn('🚫 Not me — log it out', `nm:${sessionId}`), btn('✅ It was me', `me:${sessionId}`)]] },
  });
}

async function loginCallback(userId, chatId, data) {
  const m = /^(nm|me):(\d+)$/.exec(data);
  if (!m) return null;
  const s = await db.one('SELECT id, revoked_at FROM sessions WHERE id = $1 AND user_id = $2', [m[2], userId]);
  if (!s) return say('login', chatId, 'That login is no longer on your account.');
  if (m[1] === 'me') return say('login', chatId, '👍 Thanks — nothing to do.');
  if (s.revoked_at) return say('login', chatId, 'That device is already logged out.');
  await require('./user.service').revokeSession(userId, s.id); // eslint-disable-line global-require
  return say('login', chatId,
    '✅ **That device is logged out.**\n\nNext, protect your account:\n• Turn on two-step verification: Settings → Privacy & security\n• Never share a login code — Hushavia never asks for it\n• Check Settings → Devices for anything you don’t know');
}

async function say(key, chatId, text, buttons = null) {
  const me = await ensureOne(key);
  const markup = buttons ? { inline_keyboard: buttons } : null;
  return lazy.messages().sendMessage(me, chatId, { type: 'text', text }, { replyMarkup: markup, skipRateLimit: true });
}

const btn = (text, data) => ({ text, callback_data: data });
const when = (d) => new Date(d).toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'Asia/Karachi' });
const STATUS = { open: '🟡 Waiting for the team', pending: '💬 The team replied', resolved: '✅ Solved', closed: '⚪ Closed' };

const SPAM_TAG = 'spam-bot';

async function input(userId, bot) {
  return db.one('SELECT ticket_id FROM official_bot_input WHERE user_id = $1 AND bot = $2', [userId, bot]);
}
async function selectInput(userId, bot, ticketId = null) {
  await db.query(`INSERT INTO official_bot_input (user_id, bot, ticket_id) VALUES ($1, $2, $3)
    ON CONFLICT (user_id, bot) DO UPDATE SET ticket_id = EXCLUDED.ticket_id`, [userId, bot, ticketId]);
}
async function clearInput(userId, bot) {
  await db.query('DELETE FROM official_bot_input WHERE user_id = $1 AND bot = $2', [userId, bot]);
}

// ------------------------------------------------------------------ @HushaviaSupportBot
async function openTicket(userId) {
  return db.one(
    `SELECT * FROM support_tickets WHERE user_id = $1 AND device = $2 AND status IN ('open', 'pending') ORDER BY id DESC LIMIT 1`,
    [userId, TAG],
  );
}

function accountStatusButton() {
  const { publicUrl } = require('../config');
  return { text: 'Check Account Status', url: `${publicUrl}/@${BOTS.spam.username}?start=status` };
}

function asksAboutAccountLimits(text) {
  const subject = /\b(account|acct|messaging|sending|messages?)\b|اکاؤنٹ|اکاونٹ/i;
  const limit = /\b(limit(?:ed|s|ation)?|restrict(?:ed|ions?)?|suspend(?:ed)?|ban(?:ned)?|pabandi)\b|پابندی|محدود/i;
  return subject.test(text) && limit.test(text);
}

const SUPPORT_HELP = [
  '👋 Hi! This is Hushavia Support.',
  '',
  'Just write your question or problem here — one message or many, photos too. Our team reads every request and replies in this chat.',
  '',
  '/new — start a new request',
  '/status — your requests',
  '/close — close your open request',
  '/cancel — clear the current reply selection',
].join('\n');

async function supportStatus(userId, chatId) {
  const rows = await db.many('SELECT * FROM support_tickets WHERE user_id = $1 ORDER BY id DESC LIMIT 5', [userId]);
  if (!rows.length) return say('support', chatId, 'You have no requests yet. Write your question here to start one.');
  const lines = rows.map((t) => `#${t.number || t.id} · ${t.subject}\n${STATUS[t.status] || t.status} · ${when(t.updated_at)}`);
  return say('support', chatId, `📋 Your requests\n\n${lines.join('\n\n')}`,
    rows.filter((t) => t.device !== SPAM_TAG && t.status !== 'closed').map((t) => [btn(`Reply to #${t.number || t.id}`, `reply:${t.id}`)]));
}

// ---- instant answers: before a new request goes to the team, the FAQ is searched
const STOP = new Set(('the and for are but not you your with this that have has was were can cant can’t how what when why where who '
  + 'which does did doesnt doesn’t dont don’t from into about there their they them then than its it’s i’m ive i’ve get got just '
  + 'please help hushavia app my me our we will would could should also any some all more very still yet now here hai hain kya '
  + 'nahi nhi mera meri mujhe aur kaise kyun').split(' '));
const words = (s) => new Set(String(s || '').toLowerCase().replace(/[^a-z0-9\u0600-\u06ff\s]/g, ' ').split(/\s+/)
  .filter((w) => w.length >= 3 && !STOP.has(w)).map((w) => w.replace(/(ing|ed|es|s)$/, '')));
let faqCache = { at: 0, items: [] };
async function faqItems() {
  if (Date.now() - faqCache.at < 10 * 60 * 1000 && faqCache.items.length) return faqCache.items;
  let body = '';
  try { body = (await require('./content.service').get('faq')).body || ''; } catch (_) { /* no FAQ page */ } // eslint-disable-line global-require
  const items = [];
  const re = /^Q:\s*(.+?)\s*\nA:\s*([\s\S]+?)(?=\n\s*\n|\nQ:|\n#|$)/gm;
  for (let m = re.exec(body); m; m = re.exec(body)) items.push({ q: m[1].trim(), a: m[2].trim(), qw: words(m[1]), aw: words(m[2]) });
  faqCache = { at: Date.now(), items };
  return items;
}
/** The FAQ answers that best match a question (at most two, only clear matches). */
async function suggestAnswers(text) {
  const w = words(text);
  if (w.size < 2) return [];
  const scored = (await faqItems()).map((it) => {
    let q = 0;
    let a = 0;
    for (const x of w) {
      if (it.qw.has(x)) q += 1;
      else if (it.aw.has(x)) a += 1;
    }
    return { it, q, score: q * 2 + a * 0.5 };
  }).filter((s) => s.q >= 2 && s.score >= 4).sort((x, y) => y.score - x.score);
  return scored.slice(0, 2).map((s) => s.it);
}
const pendingQuestion = new Map(); // userId → { text, mediaId, at } while they look at the suggested answers

async function supportMessage(userId, chatId, row) {
  const text = String(row.text || '').trim();
  const cmd = /^\/(\w+)/.exec(text);
  const c = cmd ? cmd[1].toLowerCase() : null;
  if (c === 'start' || c === 'help') return say('support', chatId, SUPPORT_HELP, [[btn('📝 New request', 'new'), btn('📋 My requests', 'status')], [accountStatusButton()]]);
  if (c === 'status') return supportStatus(userId, chatId);
  if (c === 'new') {
    await selectInput(userId, 'support');
    return say('support', chatId, '📝 OK — write your new question or problem in one message.');
  }
  if (c === 'cancel') {
    await clearInput(userId, 'support');
    return say('support', chatId, 'Reply selection cleared.');
  }
  if (c === 'close') {
    const t = await openTicket(userId);
    if (!t) return say('support', chatId, 'You have no open request.');
    await lazy.support().userClose(userId, t.id);
    return say('support', chatId, `⚪ Request #${t.number || t.id} is closed. Write anytime to start a new one.`);
  }
  if (c) return say('support', chatId, 'I don’t know that command. Just write your question, or send /start.');

  // a photo of the problem goes with the request (only the user’s own pictures)
  let mediaId = null;
  if (row.media_id && row.type === 'image') {
    const own = await db.one(`SELECT id FROM media WHERE id = $1 AND uploader_id = $2 AND kind IN ('image', 'avatar')`, [row.media_id, userId]);
    if (own) mediaId = own.id;
  }
  if (!text && !mediaId) return say('support', chatId, 'Please write your question as text (a photo can go with it).');

  const selection = await input(userId, 'support');
  const current = selection ? selection.ticket_id && { id: selection.ticket_id } : await openTicket(userId);
  // a brand-new question (not after "New request", not a reply): first offer matching FAQ answers
  if (!current && !selection && text) {
    const accountLimit = asksAboutAccountLimits(text);
    const found = accountLimit ? [] : await suggestAnswers(text);
    if (accountLimit || found.length) {
      pendingQuestion.set(Number(userId), { text, mediaId, at: Date.now() });
      if (pendingQuestion.size > 2000) for (const [k, q] of pendingQuestion) if (Date.now() - q.at > 3600000) pendingQuestion.delete(k);
      if (accountLimit) {
        return say('support', chatId, 'Open Account Status to check your messaging limits or ask for a review. You can also send this question to our support team.',
          [[accountStatusButton()], [btn('💬 Send to the team', 'faq:send')]]);
      }
      const body = found.map((f) => `**${f.q}**\n${f.a}`).join('\n\n');
      return say('support', chatId, `💡 This might answer it:\n\n${body}`,
        [[btn('✅ That answers it', 'faq:ok'), btn('💬 Send to the team', 'faq:send')]]);
    }
  }
  return fileRequest(userId, chatId, current, text, mediaId);
}

async function fileRequest(userId, chatId, current, text, mediaId) {
  try {
    if (current) {
      const result = await lazy.support().userReply(userId, current.id, { text, media_id: mediaId || undefined });
      await clearInput(userId, 'support');
      return say('support', chatId, `✉️ Added to request #${result.ticket.number}. The team will reply here.`);
    }
    const subject = require('../utils/text').cut((text || 'Photo').replace(/\s+/g, ' '), 80).padEnd(3, '.'); // eslint-disable-line global-require
    const r = await lazy.support().createTicket(userId, {
      subject,
      category: 'other',
      message: text || '📷 (photo)',
      media_id: mediaId || undefined,
      device: TAG,
    });
    await clearInput(userId, 'support');
    return say('support', chatId, `✅ Request #${r.ticket.number} received.\n\nOur team will reply in this chat — usually within a day. Write more here to add details.`);
  } catch (err) {
    return say('support', chatId, `⚠️ ${err.message || 'Something went wrong. Please try again.'}`);
  }
}

/** The team answered in the admin panel → deliver it in the bot chat (for requests opened from the bot). */
async function deliverReply({ userId, ticketId, text }) {
  const t = await db.one('SELECT id, number, device, status FROM support_tickets WHERE id = $1', [ticketId]);
  if (!t || ![TAG, SPAM_TAG].includes(t.device)) return;
  const key = t.device === SPAM_TAG ? 'spam' : 'support';
  const me = await ensureOne(key);
  const chat = await require('./chat.service').getOrCreatePrivate(userId, me);
  await say(key, chat.id, `💬 Hushavia team · request #${t.number || t.id}\n${STATUS[t.status] || t.status}${text ? `\n\n${text}` : ''}`,
    key === 'support' && t.status !== 'closed' ? [[btn('Reply to this request', `reply:${t.id}`)]] : null);
}

bus.on('support:reply', (e) => {
  deliverReply(e).catch((err) => console.error('support bot reply error', err)); // eslint-disable-line no-console
});

// ------------------------------------------------------------------ @HushaviaSpamBot
async function statusText(user) {
  const limited = user.restricted_until && new Date(user.restricted_until) > new Date();
  if (!limited) {
    return {
      text: [
        '✅ Good news — your account has no limits.',
        '',
        'You can message anyone, create groups and channels as usual.',
        '',
        'If people can’t receive your messages, they may have blocked you or changed their privacy settings.',
      ].join('\n'),
      buttons: null,
    };
  }
  return {
    text: [
      '⚠️ Your account is limited for now.',
      '',
      `Until: ${when(user.restricted_until)} (Pakistan time)`,
      user.restrict_reason ? `Reason: ${user.restrict_reason}` : 'Reason: messages that looked like spam, or reports from other users.',
      '',
      'While limited you can’t send messages. The limit ends by itself at the time above.',
      '',
      'Think this is a mistake? Tap the button and tell the team what happened.',
    ].join('\n'),
    buttons: [[btn('🙋 This is a mistake', 'appeal')]],
  };
}

async function spamMessage(userId, chatId, row) {
  const user = await db.one('SELECT id, restricted_until, restrict_reason FROM users WHERE id = $1', [userId]);
  const text = String(row.text || '').trim();
  const appeal = /^\/appeal\b\s*([\s\S]*)$/i.exec(text);
  if (appeal) return spamAppeal(user, chatId, appeal[1].trim());
  if (text === '/status') {
    const rows = await db.many(`SELECT t.number, t.status,
      (SELECT left(m.text, 300) FROM support_messages m WHERE m.ticket_id = t.id AND NOT m.from_user AND NOT m.is_note ORDER BY m.id DESC LIMIT 1) AS reply
      FROM support_tickets t WHERE t.user_id = $1 AND t.device = $2 ORDER BY t.id DESC LIMIT 5`, [userId, SPAM_TAG]);
    return say('spam', chatId, rows.length ? rows.map((t) => `Appeal #${t.number} · ${STATUS[t.status]}${t.reply ? ` — ${t.reply}` : ''}`).join('\n') : 'You have no appeals.');
  }
  if (text === '/cancel') {
    await clearInput(userId, 'spam');
    return say('spam', chatId, 'Appeal input cancelled.');
  }
  if (text && !text.startsWith('/') && await input(userId, 'spam')) {
    return spamAppeal(user, chatId, text);
  }
  const s = await statusText(user);
  return say('spam', chatId, s.text, s.buttons);
}

async function spamAppeal(user, chatId, why) {
  const limited = user.restricted_until && new Date(user.restricted_until) > new Date();
  if (!limited) return say('spam', chatId, '✅ Your account has no limits, so there’s nothing to review.');
  if (!why) {
    await selectInput(user.id, 'spam');
    return say('spam', chatId, '📝 In one message, tell the team what you were doing and why the limit is a mistake.');
  }
  try {
    const r = await lazy.support().createTicket(user.id, {
      subject: 'Review my account limit',
      category: 'account',
      message: `Limit until ${new Date(user.restricted_until).toISOString()} (${user.restrict_reason || 'no reason given'}).\n\n${why}`,
      device: SPAM_TAG,
    }, { appealRestriction: JSON.stringify([new Date(user.restricted_until).toISOString(), user.restrict_reason]) });
    await clearInput(user.id, 'spam');
    return say('spam', chatId, r.duplicate
      ? `Appeal #${r.ticket.number} is already in review. Send /status to check it.`
      : `✅ Appeal #${r.ticket.number} sent. The team will answer here. Send /status to check progress.`);
  } catch (err) {
    return say('spam', chatId, `⚠️ ${err.message || 'Something went wrong. Please try again.'}`);
  }
}

// ------------------------------------------------------------------ routing
/** A message in a private chat with one of these bots. Returns true when handled. */
async function onMessage(botId, senderId, chat, row) {
  const key = which(botId);
  if (!key) return false;
  if (chat.type !== 'private' || !senderId) return true; // they only work in private chats
  if (key === 'support') await supportMessage(senderId, chat.id, row);
  if (key === 'spam') await spamMessage(senderId, chat.id, row);
  if (key === 'buttons') await require('./buttonbot.service').onMessage(senderId, chat.id, row); // eslint-disable-line global-require
  if (key === 'wallet') await require('./walletbot.service').onMessage(senderId, chat.id, row); // eslint-disable-line global-require
  if (key === 'plus') await require('./plusbot.service').onMessage(senderId, chat.id, row); // eslint-disable-line global-require
  if (key === 'verify') await require('./verifybot.service').onMessage(senderId, chat.id, row); // eslint-disable-line global-require
  if (key === 'login') await say('login', chat.id, 'I only send login codes and security alerts. For help, write to @HushaviaSupportBot.');
  return true;
}

async function onCallback(botId, userId, chatId, data, messageId = null) {
  const key = which(botId);
  if (!(await db.one('SELECT 1 FROM chats WHERE id = $1 AND type = $2', [chatId, 'private']))) return null;
  if (key === 'support') {
    if (data === 'status') return supportStatus(userId, chatId);
    const reply = /^reply:(\d+)$/.exec(data);
    if (reply) {
      const t = await db.one("SELECT id, number FROM support_tickets WHERE id = $1 AND user_id = $2 AND status <> 'closed' AND device IS DISTINCT FROM $3", [reply[1], userId, SPAM_TAG]);
      if (!t) return say('support', chatId, 'That request is unavailable.');
      await selectInput(userId, 'support', t.id);
      return say('support', chatId, `Type your reply to request #${t.number}. Send /cancel to stop.`);
    }
    if (data === 'faq:ok') {
      pendingQuestion.delete(Number(userId));
      return say('support', chatId, '😊 Glad it helped. Write anytime if you need more.');
    }
    if (data === 'faq:send') {
      const q = pendingQuestion.get(Number(userId));
      pendingQuestion.delete(Number(userId));
      if (!q) return say('support', chatId, '📝 Please write your question again and I’ll send it to the team.', [[btn('📝 New request', 'new')]]);
      return fileRequest(userId, chatId, await openTicket(userId), q.text, q.mediaId);
    }
    if (data === 'new') {
      await selectInput(userId, 'support');
      return say('support', chatId, '📝 OK — write your new question or problem in one message.');
    }
  }
  if (key === 'login') return loginCallback(userId, chatId, data);
  if (key === 'buttons') return require('./buttonbot.service').onCallback(userId, chatId, data); // eslint-disable-line global-require
  if (key === 'wallet') return require('./walletbot.service').onCallback(userId, chatId, data); // eslint-disable-line global-require
  if (key === 'plus') return require('./plusbot.service').onCallback(userId, chatId, data); // eslint-disable-line global-require
  if (key === 'verify') return require('./verifybot.service').onCallback(userId, chatId, data, messageId); // eslint-disable-line global-require
  if (key === 'spam' && data === 'appeal') {
    const user = await db.one('SELECT id, restricted_until, restrict_reason FROM users WHERE id = $1', [userId]);
    return spamAppeal(user, chatId, '');
  }
  return null;
}

module.exports = { ensure, ensureOne, say, which, onMessage, onCallback, sendLoginCode, sendNewLogin, sendSecurityNotice, suggestAnswers, BOTS, TAG };
