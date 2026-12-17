'use strict';

/**
 * @HushaviaVerifyBot — ask for a verified badge in one chat:
 *   ✅ my profile (a known person) · 🏪 my business ("Verified business" tag) · 📣 my channel or group.
 * The person writes who they are, adds links and photos of documents, presses "Send to Hushavia".
 * Admins check it in the panel (Verification) and approve or decline; the bot tells the person.
 */
const db = require('../db');
const v = require('../utils/validate');
const { badRequest, forbidden, notFound, conflict } = require('../utils/errors');

const sys = () => require('./sysbots.service'); // eslint-disable-line global-require
const btn = (text, data) => ({ text, callback_data: data });

const kindLabel = kind => kind === 'bot' ? 'Bot verification' : KINDS[kind].label;
const KINDS = {
  person: { label: 'Verified profile', icon: '✅', intro: 'For well-known people: artists, journalists, public figures, creators.' },
  business: { label: 'Verified business', icon: '🏪', intro: 'For real shops and companies that sell on Hushavia (needs Hushavia Business).' },
  chat: { label: 'Verified channel or group', icon: '📣', intro: 'For public channels and groups you own.' },
};

const URL_RE = /(https?:\/\/|www\.)\S+|\b[\w-]+\.(com|pk|net|org|io|co|me|app|shop|store|tv|ae)\b\S*/i;

/** The form, one question at a time. type: text | photo; optional fields can be skipped. */
const STEPS = {
  person: [
    { key: 'full_name', label: 'Full name', q: 'What is your full name, as on your ID card?', min: 3, max: 80 },
    { key: 'known_for', label: 'Known for', q: 'What are you known for? (e.g. singer, journalist at Dawn News, YouTube creator)', min: 3, max: 200 },
    { key: 'city', label: 'City & country', q: 'Which city and country are you in?', min: 2, max: 80 },
    { key: 'links', label: 'Links', q: 'Send links that prove who you are: official website, news articles, or your verified profiles on other apps (one or more links).', min: 5, max: 600, link: true },
    { key: 'id_photo', label: 'ID document', q: 'Send a photo of your CNIC, passport or another ID with your name. It is seen only by the Hushavia team.', type: 'photo' },
    { key: 'selfie', label: 'Selfie with ID', q: 'Optional: a selfie holding the same ID card. It makes approval faster.', type: 'photo', optional: true },
  ],
  business: [
    { key: 'business_name', label: 'Business name', q: 'What is the registered name of your business?', min: 2, max: 100 },
    { key: 'category', label: 'What you sell', q: 'What does the business sell or do? (e.g. mobile phones, clothing, restaurant)', min: 3, max: 200 },
    { key: 'address', label: 'Address', q: 'Business address (city and area, or full address).', min: 5, max: 200 },
    { key: 'reg_no', label: 'Registration / NTN', q: 'Registration, NTN or trade licence number. If you don’t have one, press Skip.', max: 60, optional: true },
    { key: 'links', label: 'Website / shop page', q: 'Your website, Google Maps listing or shop page on another app (one or more links).', min: 5, max: 600, link: true },
    { key: 'contact', label: 'Business contact', q: 'A business phone number or email where we can confirm it’s you.', min: 5, max: 120 },
    { key: 'doc_photo', label: 'Business document', q: 'Send a photo of a document in the business name: registration, NTN certificate, trade licence or a utility bill.', type: 'photo' },
    { key: 'shop_photo', label: 'Shop / office photo', q: 'Optional: a photo of your shop front or office with the name visible.', type: 'photo', optional: true },
  ],
  chat: [
    { key: 'username', label: 'Channel / group', q: 'Send the @username of the public channel or group you own (e.g. @MyChannel).', min: 5, max: 40, chat: true },
    { key: 'about', label: 'About', q: 'What is it about, and who runs it? (e.g. news from Lahore by City Media)', min: 10, max: 300 },
    { key: 'links', label: 'Same channel elsewhere', q: 'Links to the same channel or brand on other platforms (YouTube, Facebook, Instagram, website).', min: 5, max: 600, link: true },
    { key: 'proof_photo', label: 'Proof', q: 'Optional: a screenshot that shows you own the channel on another platform (e.g. its admin page).', type: 'photo', optional: true },
  ],
};

// ------------------------------------------------------------------ drafts (kept in the database: a server restart loses nothing)
async function getDraft(userId) {
  const r = await db.one('SELECT data FROM verify_drafts WHERE user_id = $1', [userId]);
  return r ? r.data : null;
}
async function saveDraft(userId, d) {
  await db.query(
    `INSERT INTO verify_drafts (user_id, data, updated_at) VALUES ($1, $2, now())
     ON CONFLICT (user_id) DO UPDATE SET data = EXCLUDED.data, updated_at = now()`,
    [userId, JSON.stringify(d)],
  );
}
async function dropDraft(userId) {
  await db.query('DELETE FROM verify_drafts WHERE user_id = $1', [userId]);
}

/** A reference people can quote: HV-7KQ3-M9TD (random, not a running number). */
function newCode() {
  const A = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  const bytes = require('crypto').randomBytes(8); // eslint-disable-line global-require
  const c = [...bytes].map((x) => A[x % A.length]).join('');
  return `HV-${c.slice(0, 4)}-${c.slice(4)}`;
}
const ref = (r) => r.code || `HV-${String(r.id)}`;
/** A ticket number that looks random (and stays the same for one request): it doesn't show how many
 * requests there are, unlike a running count. */
const queueNo = (r) => {
  const h = require('crypto').createHash('sha256').update(`queue:${r.code || r.id}`).digest(); // eslint-disable-line global-require
  return 1000 + (h.readUInt32BE(0) % 9000);
};

// ------------------------------------------------------------------ messages: one panel that changes in place
async function show(chatId, messageId, text, buttons) {
  if (messageId) {
    const m = await db.one('SELECT id, sender_id FROM messages WHERE id = $1 AND chat_id = $2 AND deleted_at IS NULL', [messageId, chatId]);
    const botId = await sys().ensureOne('verify');
    if (m && Number(m.sender_id) === botId) {
      await db.query('UPDATE messages SET text = $2, reply_markup = $3, edited_at = now() WHERE id = $1', [
        m.id, text, buttons ? JSON.stringify({ inline_keyboard: buttons }) : null,
      ]);
      const messages = require('./message.service'); // eslint-disable-line global-require
      const map = await messages.serializeByIds(0, [Number(m.id)]);
      const memberIds = await require('./chat.service').memberIds(chatId); // eslint-disable-line global-require
      require('../bus').emit('message:edited', { chatId, message: map.get(Number(m.id)), memberIds }); // eslint-disable-line global-require
      return m;
    }
  }
  return sys().say('verify', chatId, text, buttons);
}

/** The question that was just answered: buttons go, a ✓ line stays (a tidy record of the form). */
async function closeQuestion(chatId, d, line) {
  if (!d.qid) return;
  await show(chatId, d.qid, line, null).catch(() => null);
  d.qid = null;
}

const bar = (i, n) => `${'▰'.repeat(i)}${'▱'.repeat(Math.max(0, n - i))}`;
const DIV = '━━━━━━━━━━━━━━━━';

// ------------------------------------------------------------------ screens
/** Badges this account already has (shown on the home screen; the same kind can't be asked for twice). */
async function badges(userId) {
  const u = await db.one(`SELECT is_verified, ('verified_business' = ANY(COALESCE(tags, '{}'))) AS biz FROM users WHERE id = $1`, [userId]);
  const chats = await db.many(
    `SELECT c.title FROM chats c JOIN chat_members m ON m.chat_id = c.id AND m.user_id = $1 AND m.role = 'owner' WHERE c.is_verified ORDER BY c.id LIMIT 5`,
    [userId],
  );
  return { person: !!(u && u.is_verified), business: !!(u && u.biz), chats: chats.map((c) => c.title) };
}

async function home(userId, chatId, messageId = null) {
  const open = await db.one(
    `SELECT r.id, r.code, r.kind, r.created_at, r.info_request
       FROM verify_requests r WHERE r.user_id = $1 AND r.status = 'open' ORDER BY r.id DESC LIMIT 1`,
    [userId],
  );
  const lines = [
    '🛡️ **Hushavia Verification**',
    DIV,
    'A verified badge tells people an account is really who it says it is. Every request is checked by a person on the Hushavia team.',
    '',
  ];
  const have = await badges(userId);
  const got = [have.person && '✅ Verified profile', have.business && '🏪 Verified business', ...have.chats.map((t) => `📣 ${t}`)].filter(Boolean);
  if (got.length) lines.push('**Your badges**', ...got.map((g) => `     ${g}`), '');
  if (open) {
    lines.push('⏳ **Request in review**', `Reference: ${ref(open)}`, `Type: ${kindLabel(open.kind)}`, `Sent: ${when(open.created_at)}`);
    if (open.info_request) lines.push('', '📝 **The team asked for more:**', open.info_request, '', '↳ Reply in this chat with text or a photo.');
    else lines.push(`Queue number: ${queueNo(open)}`, '', 'We’ll message you here with the answer.');
    return show(chatId, messageId, lines.join('\n'), [[btn('📄 My requests', 'status')], [btn('↩️ Withdraw request', 'wd')]]);
  }
  lines.push('**What would you like to verify?**', '');
  for (const k of Object.values(KINDS)) lines.push(`${k.icon} **${k.label}**`, `     ${k.intro}`);
  return show(chatId, messageId, lines.join('\n'), [
    [btn('✅ Profile', 'k:person'), btn('🏪 Business', 'k:business')],
    [btn('📣 Channel or group', 'k:chat')],
    [btn('📄 My requests', 'status'), btn('❓ How it works', 'help')],
  ]);
}

async function help(chatId, messageId) {
  const text = [
    '❓ **How verification works**',
    DIV,
    '1️⃣  Choose what to verify',
    '2️⃣  Answer a few short questions and add photos of documents',
    '3️⃣  Check everything and send',
    '4️⃣  Our team reviews it — usually within 3 working days',
    '5️⃣  You get the answer here; approved accounts get the badge at once',
    '',
    '🔒 Send a fresh photo only in this chat. Cover document numbers, barcodes and other details the reviewer doesn’t need. Only you and authorized reviewers can open new proof. Reviewer access ends 90 days after a decision; the original is retained.',
    '⚠️ Hushavia never asks for passwords, login codes or payment for verification.',
  ].join('\n');
  return show(chatId, messageId, text, [[btn('⬅️ Back', 'home')]]);
}

async function myRequests(userId, chatId, messageId) {
  const rows = await db.many('SELECT id, code, kind, status, admin_note, created_at FROM verify_requests WHERE user_id = $1 ORDER BY id DESC LIMIT 5', [userId]);
  if (!rows.length) return show(chatId, messageId, '📄 **My requests**\n' + DIV + '\nYou haven’t sent a request yet.', [[btn('⬅️ Back', 'home')]]);
  const icon = { open: '⏳ In review', approved: '✅ Approved', declined: '❌ Not approved', withdrawn: '↩️ Withdrawn' };
  const parts = rows.map((r) => [`**${ref(r)}** · ${kindLabel(r.kind)}`, `${icon[r.status]} · ${when(r.created_at)}`, r.admin_note ? `💬 ${r.admin_note}` : null].filter(Boolean).join('\n'));
  return show(chatId, messageId, ['📄 **My requests**', DIV, parts.join('\n\n')].join('\n'), [[btn('⬅️ Back', 'home')]]);
}

/**
 * Who may ask for a badge. Everything is checked before the form starts, so nobody fills it in for nothing:
 * a yearly Hushavia Plus (12-month package, bought within the last year and still active), an account that
 * isn't brand new, a complete profile (photo, full name, @username), two-step verification on, no warning
 * tags, and no "not approved" answer in the last few weeks. Channels and groups are checked at their step.
 */
async function eligibility(userId, client = null) {
  const settings = require('./settings.service'); // eslint-disable-line global-require
  const [months, days, retry] = await Promise.all([settings.get('verify_plus_months'), settings.get('verify_min_account_days'), settings.get('verify_retry_days')]);
  const queryOne = client ? async (sql, values) => (await client.query(sql, values)).rows[0] : db.one;
  const u = await queryOne(
    `SELECT u.status, u.restricted_until, u.created_at, u.first_name, u.last_name, u.username, u.avatar_media_id, u.tags, (u.password_hash IS NOT NULL) AS two_step,
            (u.premium_until IS NOT NULL AND u.premium_until > now()) AS plus,
            EXISTS (SELECT 1 FROM payment_orders o WHERE o.user_id = u.id AND o.status = 'paid' AND o.months >= $2
                    AND COALESCE(o.paid_at, o.created_at) > now() - make_interval(months => GREATEST($2, 1))) AS yearly,
            (SELECT max(decided_at) FROM verify_requests r WHERE r.user_id = u.id AND r.status = 'declined') AS declined_at
     FROM users u WHERE u.id = $1`,
    [userId, Number(months)],
  );
  if (!u || u.status !== 'active' || (u.restricted_until && new Date(u.restricted_until) > new Date())) return { ok: false, checks: [{ ok: false, label: 'Active account', fix: 'Check your account status in SpamBot' }] };
  const ageDays = Math.floor((Date.now() - new Date(u.created_at).getTime()) / 86400000);
  const warn = (u.tags || []).filter((t) => ['scam', 'fake', 'spam', 'harassment'].includes(t));
  const waitUntil = u.declined_at ? new Date(new Date(u.declined_at).getTime() + Number(retry) * 86400000) : null;
  const checks = [
    { ok: Number(months) === 0 || (u.plus && u.yearly), label: `Hushavia Plus — ${months}-month package`, fix: `An active qualifying plan is required` },
    { ok: ageDays >= Number(days), label: `Account at least ${days} days old`, fix: `Yours is ${ageDays} day${ageDays === 1 ? '' : 's'} old — come back on ${when(new Date(new Date(u.created_at).getTime() + Number(days) * 86400000))}` },
    { ok: !!u.avatar_media_id, label: 'Profile photo', fix: 'Add a clear photo in Edit profile' },
    { ok: u.first_name.trim().length >= 2 && u.last_name.trim().length >= 2, label: 'Full name (first and last)', fix: 'Add your last name in Edit profile' },
    { ok: !!u.username, label: 'A @username', fix: 'Choose one in Edit profile' },
    { ok: !!u.two_step, label: 'Two-step verification on', fix: 'Settings → Privacy & security → Two-step verification' },
    { ok: !warn.length, label: 'No warning tags on the account', fix: 'Appeal the tag in Help & support first' },
    { ok: !waitUntil || waitUntil <= new Date(), label: `No declined request in the last ${retry} days`, fix: waitUntil ? `You can ask again on ${when(waitUntil)}` : '' },
  ];
  return { ok: checks.every((c) => c.ok), checks };
}

async function requirements(userId, chatId, kind, messageId) {
  const e = await eligibility(userId);
  const minMembers = await require('./settings.service').get('verify_min_members'); // eslint-disable-line global-require
  const lines = [
    `${KINDS[kind].icon} **${KINDS[kind].label}**`,
    DIV,
    'Before you start, your account needs:',
    '',
    ...e.checks.map((c) => (c.ok ? `✅ ${c.label}` : `❌ ${c.label}\n      ↳ ${c.fix}`)),
    ...(kind === 'chat' ? ['', `📣 The channel or group: public @link, you are the owner, at least ${Number(minMembers).toLocaleString('en-US')} members and ${await require('./settings.service').get('verify_min_chat_days')} days old.`] : []), // eslint-disable-line global-require
    '',
    'Fix the ❌ items, then press **Check again**.',
  ];
  const buttons = [[btn('🔄 Check again', `k:${kind}`)]];
  if (!require('../config').playBotProfile && e.checks.length > 1 && !e.checks[0].ok) buttons.push([btn('⭐ Get Hushavia Plus', 'plus')]);
  buttons.push([btn('⬅️ Back', 'home')]);
  return show(chatId, messageId, lines.join('\n'), buttons);
}

async function start(userId, chatId, kind, messageId) {
  const open = await db.one(`SELECT id, code FROM verify_requests WHERE user_id = $1 AND status = 'open' LIMIT 1`, [userId]);
  if (open) return show(chatId, messageId, `⏳ Request **${ref(open)}** is still in review. Please wait for the answer before sending a new one.`, [[btn('📄 My requests', 'status')]]);
  const have = await badges(userId);
  if ((kind === 'person' && have.person) || (kind === 'business' && have.business)) {
    return show(chatId, messageId, `${KINDS[kind].icon} You already have the **${KINDS[kind].label}** badge.`, [[btn('⬅️ Back', 'home')]]);
  }
  if (!(await eligibility(userId)).ok) return requirements(userId, chatId, kind, messageId);
  const steps = STEPS[kind];
  const need = steps.filter((st) => !st.optional).map((st) => `•  ${st.label}`);
  const opt = steps.filter((st) => st.optional).map((st) => `•  ${st.label}`);
  const text = [
    `${KINDS[kind].icon} **${KINDS[kind].label}**`,
    DIV,
    `${steps.length} short steps · about 3 minutes`,
    '',
    '**You’ll need:**', ...need,
    ...(opt.length ? ['', '**Optional:**', ...opt] : []),
    '',
    '🔒 Documents are seen only by Hushavia’s verification team.',
  ].join('\n');
  await saveDraft(userId, { kind, i: -1, answers: {}, editing: false });
  return show(chatId, messageId, text, [[btn('▶️ Start', 'go')], [btn('⬅️ Back', 'home')]]);
}

async function ask(userId, chatId, d, messageId = null) {
  const steps = STEPS[d.kind];
  if (d.i >= steps.length) return review(userId, chatId, d, messageId);
  const st = steps[d.i];
  const row = [];
  if (d.i > 0 && !d.editing) row.push(btn('⬅️ Back', 'back'));
  if (st.optional) row.push(btn('Skip ⏭', 'skip'));
  const kb = [];
  if (row.length) kb.push(row);
  kb.push([btn('✖ Cancel', 'cancel')]);
  const text = [
    `${bar(d.i + 1, steps.length)}  ${d.i + 1}/${steps.length}`,
    `**${st.label}**${st.optional ? '  ·  optional' : ''}`,
    '',
    st.q,
    '',
    st.type === 'photo' ? '📷 _Send a photo_' : '✍️ _Type your answer below_',
  ].join('\n');
  const m = await show(chatId, messageId, text, kb);
  d.qid = m && m.id ? Number(m.id) : null;
  await saveDraft(userId, d);
  return m;
}

function shown(st, val) {
  if (val === undefined || val === null || val === '') return '_—_';
  return st.type === 'photo' ? '📎 Photo attached' : String(val);
}

async function review(userId, chatId, d, messageId = null) {
  const steps = STEPS[d.kind];
  const lines = [`📋 **Review your request**`, DIV, `${KINDS[d.kind].icon} ${KINDS[d.kind].label}`, ''];
  steps.forEach((st, n) => lines.push(`**${n + 1}. ${st.label}**`, `     ${shown(st, d.answers[st.key])}`));
  lines.push('', 'Tap ✏️ and a number to change an answer.');
  const edit = steps.map((st, n) => btn(`✏️ ${n + 1}`, `e:${n}`));
  const rows = [];
  for (let n = 0; n < edit.length; n += 4) rows.push(edit.slice(n, n + 4));
  d.i = steps.length;
  const m = await show(chatId, messageId, lines.join('\n'), [[btn('✅ Submit request', 'send')], ...rows, [btn('✖ Cancel', 'cancel')]]);
  d.qid = m && m.id ? Number(m.id) : null;
  await saveDraft(userId, d);
  return m;
}

/** A photo sent in this chat as proof: new, the sender's own, not shared anywhere else. It is then marked so only reviewers can open it. */
async function proofPhoto(userId, row) {
  if (!(row && row.media_id && row.type === 'image')) return null;
  return db.one(`UPDATE media m SET verification_proof = TRUE
        WHERE m.id = $1 AND m.uploader_id = $2 AND m.kind = 'image' AND NOT m.is_public
          AND NOT EXISTS (SELECT 1 FROM messages msg WHERE msg.media_id = m.id AND msg.id IS DISTINCT FROM $3::bigint)
          AND NOT EXISTS (SELECT 1 FROM users u WHERE u.avatar_media_id = m.id)
          AND NOT EXISTS (SELECT 1 FROM stories s WHERE s.media_id = m.id OR s.music_media_id = m.id)
          AND NOT EXISTS (SELECT 1 FROM support_messages sm WHERE sm.media_id = m.id)
        RETURNING m.id`, [row.media_id, userId, row.id || null]);
}

/** The team asked for more on an open request: the next text or photo is added to it. */
async function infoReply(userId, chatId, row, open) {
  const t = String((row && row.text) || '').trim();
  let item;
  if (row && row.media_id) {
    const own = await proofPhoto(userId, row);
    if (!own) return sys().say('verify', chatId, '⚠️ Send a new photo taken for this request (previously shared photos and other files aren’t accepted), or type your answer.');
    item = { at: new Date().toISOString(), media_id: Number(own.id), text: t.slice(0, 500) || null };
  } else {
    if (t.length < 2) return sys().say('verify', chatId, '⚠️ Please type your answer or send a photo.');
    item = { at: new Date().toISOString(), text: t.slice(0, 1000) };
  }
  await db.query(
    `UPDATE verify_requests SET extra = extra || $2::jsonb, info_request = NULL,
            media_ids = CASE WHEN $3::bigint IS NULL THEN media_ids ELSE media_ids || to_jsonb($3::bigint) END
      WHERE id = $1 AND status = 'open'`,
    [open.id, JSON.stringify([{ ...item, question: open.info_request }]), item.media_id || null],
  );
  return sys().say('verify', chatId, `✅ Added to request **${ref(open)}**. The team will continue the review — we’ll message you here.`, [[btn('📄 My requests', 'status')]]);
}

async function answer(userId, chatId, row, d) {
  const st = STEPS[d.kind][d.i];
  if (!st) return review(userId, chatId, d);
  const nope = (t) => sys().say('verify', chatId, `⚠️ ${t}`);
  if (st.type === 'photo') {
    const own = await proofPhoto(userId, row);
    if (!own) return nope('Upload a new photo for this step. Previously shared photos and other file types aren’t accepted.');
    d.answers[st.key] = Number(own.id);
  } else {
    const t = String((row && row.text) || '').trim();
    if (!t) return nope('Please type your answer.');
    if (st.min && t.length < st.min) return nope(`That looks too short — please write at least ${st.min} characters.`);
    if (st.max && t.length > st.max) return nope(`That’s too long — please keep it under ${st.max} characters.`);
    if (st.link && !URL_RE.test(t)) return nope('Please include at least one link, e.g. https://example.com');
    if (st.chat) {
      const m = /@?([A-Za-z0-9_]{4,32})/.exec(t);
      const c = m && await db.one(
        `SELECT c.id, c.title FROM chats c JOIN chat_members cm ON cm.chat_id = c.id AND cm.user_id = $2 AND cm.role = 'owner'
         WHERE lower(c.username) = lower($1) AND c.type IN ('group', 'channel') AND c.is_public`,
        [m[1], userId],
      );
      if (!c) return nope('I couldn’t find a public channel or group with that @username that you own. Check it and try again.');
      const settings = require('./settings.service'); // eslint-disable-line global-require
      const [minMembers, minDays] = [Number(await settings.get('verify_min_members')), Number(await settings.get('verify_min_chat_days'))];
      const info = await db.one(
        `SELECT (SELECT count(*)::int FROM chat_members WHERE chat_id = c.id) AS n, c.created_at, c.is_verified, c.is_suspended FROM chats c WHERE c.id = $1`,
        [c.id],
      );
      if (info.is_verified) return nope(`${c.title} is already verified.`);
      if (info.is_suspended) return nope(`${c.title} is suspended, so it can’t be verified.`);
      if (info.n < minMembers) return nope(`${c.title} has ${info.n.toLocaleString('en-US')} members — verification needs at least ${minMembers.toLocaleString('en-US')}.`);
      if (Date.now() - new Date(info.created_at).getTime() < minDays * 86400000) return nope(`${c.title} must be at least ${minDays} days old to be verified.`);
      d.chatId = Number(c.id);
      d.answers[st.key] = `@${m[1]} — ${c.title}`;
    } else {
      d.answers[st.key] = t;
    }
  }
  await closeQuestion(chatId, d, `✓ **${st.label}:** ${shown(st, d.answers[st.key])}`);
  return next(userId, chatId, d);
}

async function next(userId, chatId, d, messageId = null) {
  if (d.editing) {
    d.editing = false;
    return review(userId, chatId, d, messageId);
  }
  d.i += 1;
  return ask(userId, chatId, d, messageId);
}

async function submit(userId, chatId, d, messageId) {
  if (!(await eligibility(userId)).ok) return requirements(userId, chatId, d.kind, messageId);
  const steps = STEPS[d.kind];
  const missing = steps.find((st) => !st.optional && (d.answers[st.key] === undefined || d.answers[st.key] === ''));
  if (missing) {
    d.i = steps.indexOf(missing);
    d.editing = true;
    return ask(userId, chatId, d, messageId);
  }
  const fields = steps.filter((st) => st.type !== 'photo').map((st) => ({ label: st.label, value: d.answers[st.key] || '' })).filter((f) => f.value);
  const photos = steps.filter((st) => st.type === 'photo' && d.answers[st.key]).map((st) => ({ label: st.label, media_id: d.answers[st.key] }));
  let r = null;
  for (let tries = 0; tries < 5 && !r; tries += 1) {
    r = await db.one(
      `INSERT INTO verify_requests (user_id, kind, chat_id, details, media_ids, fields, code) VALUES ($1, $2, $3, $4, $5, $6, $7)
       ON CONFLICT (code) DO NOTHING RETURNING id, code, created_at`,
      [userId, d.kind, d.chatId || null, fields.map((f) => `${f.label}: ${f.value}`).join('\n').slice(0, 4000),
        JSON.stringify(photos.map((p) => p.media_id)), JSON.stringify({ fields, photos }), newCode()],
    );
  }
  await dropDraft(userId);
  const text = [
    '📨 **Request submitted**',
    DIV,
    `**Reference:** ${ref(r)}`,
    `**Type:** ${KINDS[d.kind].label}`,
    `**Submitted:** ${when(r.created_at)}`,
    '**Status:** ⏳ In review',
    '',
    'Our team checks every request by hand — usually within 3 working days. You’ll get the answer right here.',
  ].join('\n');
  return show(chatId, messageId, text, [[btn('📄 My requests', 'status')]]);
}

const when = (d) => new Date(d).toLocaleString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', timeZone: 'Asia/Karachi' });

async function onMessage(userId, chatId, row) {
  const t = String((row && row.text) || '').trim();
  if (t === '/cancel') {
    await dropDraft(userId);
    return sys().say('verify', chatId, 'Cancelled — nothing was sent.', [[btn('🛡️ Start again', 'home')]]);
  }
  if (t === '/status') return myRequests(userId, chatId);
  if (t === '/help') return help(chatId);
  if (!t.startsWith('/')) {
    const asked = await db.one(`SELECT id, code, info_request FROM verify_requests WHERE user_id = $1 AND status = 'open' AND info_request IS NOT NULL ORDER BY id DESC LIMIT 1`, [userId]);
    if (asked) return infoReply(userId, chatId, row, asked);
  }
  const d = await getDraft(userId);
  if (!d || t === '/start' || d.i < 0) return home(userId, chatId);
  if (d.i >= STEPS[d.kind].length) return sys().say('verify', chatId, '⚠️ Your answers are ready — press **✅ Submit request** above, or ✏️ to change one.');
  return answer(userId, chatId, row, d);
}

async function onCallback(userId, chatId, data, messageId = null) {
  const s = String(data || '');
  if (s === 'home') return home(userId, chatId, messageId);
  if (s === 'help') return help(chatId, messageId);
  if (s === 'status') return myRequests(userId, chatId, messageId);
  if (s.startsWith('k:') && KINDS[s.slice(2)]) return start(userId, chatId, s.slice(2), messageId);
  if (s === 'plus' && !require('../config').playBotProfile) {
    return show(chatId, messageId, '⭐ **Hushavia Plus**\n' + DIV + '\nOpen @HushaviaPlusBot and pick the **12-month** plan. When it’s active, come back here and press Check again.', [[btn('🔄 Check again', 'home')]]);
  }
  if (s === 'cancel') {
    await dropDraft(userId);
    return show(chatId, messageId, 'Cancelled — nothing was sent.', [[btn('🛡️ Start again', 'home')]]);
  }
  if (s === 'wd') {
    return show(chatId, messageId, '↩️ **Withdraw your request?**\n' + DIV + '\nThe team stops reviewing it. You can send a new one later.', [[btn('Yes, withdraw', 'wd!')], [btn('⬅️ Keep it', 'home')]]);
  }
  if (s === 'wd!') {
    const r = await db.one(
      `UPDATE verify_requests SET status = 'withdrawn', decided_at = now(), info_request = NULL WHERE user_id = $1 AND status = 'open' RETURNING id, code`,
      [userId],
    );
    return show(chatId, messageId, r ? `↩️ Request **${ref(r)}** withdrawn.` : 'There is no request in review.', [[btn('🛡️ Verification', 'home')]]);
  }
  const d = await getDraft(userId);
  if (!d) return home(userId, chatId, messageId);
  if (s === 'go') {
    d.i = 0;
    return ask(userId, chatId, d, messageId);
  }
  if (s === 'send') return submit(userId, chatId, d, messageId);
  if (s === 'back' && d.i > 0) {
    d.i -= 1;
    return ask(userId, chatId, d, messageId);
  }
  if (s === 'skip') {
    const st = STEPS[d.kind][d.i];
    if (st && st.optional) {
      delete d.answers[st.key];
      d.qid = null;
      await show(chatId, messageId, `⏭ **${st.label}:** skipped`, null);
      return next(userId, chatId, d);
    }
  }
  if (s.startsWith('e:')) {
    const n = parseInt(s.slice(2), 10);
    if (STEPS[d.kind][n]) {
      d.i = n;
      d.editing = true;
      return ask(userId, chatId, d, messageId);
    }
  }
  return ask(userId, chatId, d, messageId);
}

// ------------------------------------------------------------------ admin panel
async function adminList(query = {}, admin = null) {
  const status = ['open', 'approved', 'declined', 'withdrawn'].includes(query.status) ? query.status : 'open';
  const rows = await db.many(
    `SELECT r.*, u.first_name, u.last_name, u.username, u.phone, u.created_at AS user_created, u.is_verified, u.tags,
            c.title AS chat_title, c.username AS chat_username, c.member_count, a.name AS admin_name
     FROM verify_requests r JOIN users u ON u.id = r.user_id LEFT JOIN chats c ON c.id = r.chat_id LEFT JOIN admins a ON a.id = r.decided_by
     WHERE r.status = $1 AND ($2 OR r.kind <> 'chat') ORDER BY r.id ${status === 'open' ? 'ASC' : 'DESC'} LIMIT 200`,
    [status, !admin || require('./admin.service').can(admin, 'groups.verify')],
  );
  return {
    items: rows.map((r) => ({
      id: Number(r.id),
      kind: r.kind,
      label: kindLabel(r.kind),
      ref: ref(r),
      details: r.details,
      fields: (r.fields && r.fields.fields) || null,
      photos: proofExpired(r) ? [] : (r.fields && r.fields.photos) || (r.media_ids || []).map((m) => ({ label: 'Document', media_id: m })),
      media_ids: proofExpired(r) ? [] : r.media_ids || [],
      user: { id: Number(r.user_id), name: `${r.first_name || ''} ${r.last_name || ''}`.trim(), username: r.username, phone: r.phone, since: r.user_created, verified: r.is_verified, tags: r.tags || [] },
      chat: r.chat_id ? { id: Number(r.chat_id), title: r.chat_title, username: r.chat_username, members: Number(r.member_count || 0) } : null,
      status: r.status,
      // asked for more and still waiting, and what the applicant has added since
      info_request: r.info_request || null,
      info_asked_at: r.info_asked_at ? new Date(r.info_asked_at).toISOString() : null,
      extra: proofExpired(r) ? (r.extra || []).map((x) => ({ ...x, media_id: null })) : r.extra || [],
      note: r.admin_note,
      by: r.admin_name,
      created_at: new Date(r.created_at).toISOString(),
    })),
  };
}

async function adminDecide(admin, idRaw, body = {}, ip) {
  const id = v.id(idRaw, 'request_id');
  const approve = body.approve === true;
  const note = v.str(body.note, { field: 'note', max: 500 }) || '';
  if (!approve && note.length < 3) throw badRequest('invalid_input', 'Write why it is declined — the person will see it');
  const adminService = require('./admin.service');
  const settings = require('./settings.service');
  const [minMembers, minDays] = await Promise.all([settings.get('verify_min_members'), settings.get('verify_min_chat_days')]);
  const r = await db.tx(async (c) => {
    const reviewer = (await c.query('SELECT id, role FROM admins WHERE id = $1 AND is_active FOR SHARE', [admin.id])).rows[0];
    if (!reviewer) throw forbidden('no_permission', 'Reviewer access is unavailable');
    adminService.requirePerm(reviewer, 'users.verify');
    const req = (await c.query('SELECT * FROM verify_requests WHERE id = $1 FOR UPDATE', [id])).rows[0];
    if (!req) throw notFound('request_not_found', 'Request not found');
    if (req.status !== 'open') throw conflict('already_decided', 'Already decided');
    if (req.kind === 'chat') adminService.requirePerm(reviewer, 'groups.verify');
    if (approve) {
      const owner = (await c.query("SELECT id FROM users WHERE id = $1 AND status = 'active' FOR UPDATE", [req.user_id])).rows[0];
      if (!owner || !(await eligibility(req.user_id, c)).ok) throw conflict('eligibility_changed', 'The applicant no longer meets verification requirements');
      if (req.kind === 'chat') {
        const target = (await c.query(`SELECT c.id FROM chats c JOIN chat_members m ON m.chat_id = c.id
          WHERE c.id = $1 AND c.type IN ('group','channel') AND c.is_public AND c.username IS NOT NULL AND NOT c.is_suspended
            AND c.created_at <= now() - make_interval(days => $3::int) AND c.member_count >= $4
            AND m.user_id = $2 AND m.role = 'owner' FOR UPDATE OF c, m`, [req.chat_id, req.user_id, minDays, minMembers])).rows[0];
        if (!target) throw conflict('eligibility_changed', 'The group or channel no longer meets verification requirements');
        await c.query('UPDATE chats SET is_verified = TRUE WHERE id = $1', [req.chat_id]);
      } else if (req.kind === 'bot') {
        const target = (await c.query("SELECT user_id FROM bots WHERE user_id=$1 AND owner_id=$2 AND ownership_version=$3 AND status='active' FOR UPDATE",
          [req.bot_id,req.user_id,req.bot_version])).rows[0];
        if (!target) throw conflict('eligibility_changed','Bot ownership or status changed');
        const updated = await c.query("UPDATE users SET is_verified=true WHERE id=$1 AND is_bot AND status='active'",[req.bot_id]);
        if (!updated.rowCount) throw conflict('eligibility_changed','Bot unavailable');
      } else if (req.kind === 'person') {
        await c.query('UPDATE users SET is_verified = TRUE WHERE id = $1', [req.user_id]);
      } else {
        await require('./tags.service').add(admin.id, req.user_id, { tag: 'verified_business', reason: note || 'Business documents checked' }, c);
      }
    }
    await c.query('UPDATE verify_requests SET status = $2, admin_note = $3, decided_by = $4, decided_at = now(), info_request = NULL WHERE id = $1',
      [id, approve ? 'approved' : 'declined', note, admin.id]);
    await c.query(`INSERT INTO admin_logs (admin_id, action, target_type, target_id, ip)
      VALUES ($1, $2, 'verification', $3, $4)`, [admin.id, approve ? 'verification.approve' : 'verification.decline', id, ip || null]);
    return req;
  });
  if (approve && r.kind === 'chat') await require('./chat.service').emitUpdated(r.chat_id).catch(() => null);
  if (approve && r.kind !== 'chat') require('../bus').emit('user:updated', { userId: r.kind === 'bot' ? r.bot_id : r.user_id });
  await sysChat(r.user_id).then(({ chat }) => sys().say('verify', chat,
    approve
      ? ['🎉 **Verification approved**', DIV, `**Reference:** ${ref(r)}`, `**Type:** ${kindLabel(r.kind)}`, '', r.kind === 'bot' ? 'Your bot is verified. Manage its listing in Developer Console.' : 'Your badge is on now — people will see it on your profile.', ...(note ? ['', `💬 ${note}`] : [])].join('\n')
      : ['**Verification not approved**', DIV, `**Reference:** ${ref(r)}`, `**Type:** ${kindLabel(r.kind)}`, '', `💬 **Reason:** ${note}`, '', 'Check the current eligibility requirements before applying again.'].join('\n'))).catch(() => null);
  return { ok: true };
}

/** The reviewer needs more (another document, a clearer photo, a link): the request stays open and the applicant is asked in the bot chat. */
async function adminAsk(admin, idRaw, body = {}) {
  const id = v.id(idRaw, 'request_id');
  const question = v.str(body.question, { field: 'question', min: 5, max: 500, required: true });
  const adminService = require('./admin.service'); // eslint-disable-line global-require
  adminService.requirePerm(admin, 'users.verify');
  const req = await db.one('SELECT * FROM verify_requests WHERE id = $1', [id]);
  if (!req) throw notFound('request_not_found', 'Request not found');
  if (req.kind === 'chat') adminService.requirePerm(admin, 'groups.verify');
  const r = await db.one(
    `UPDATE verify_requests SET info_request = $2, info_asked_at = now() WHERE id = $1 AND status = 'open' RETURNING *`,
    [id, question],
  );
  if (!r) throw conflict('already_decided', 'Already decided');
  await db.query(`INSERT INTO admin_logs (admin_id, action, target_type, target_id) VALUES ($1, 'verification.ask', 'verification', $2)`, [admin.id, id]);
  await sysChat(r.user_id).then(({ chat }) => sys().say('verify', chat,
    ['📝 **A bit more is needed**', DIV, `**Reference:** ${ref(r)}`, '', question, '', '↳ Reply here with text or a new photo. Your request stays in review.'].join('\n'))).catch(() => null);
  return { ok: true };
}

async function sysChat(userId) {
  const botId = await sys().ensureOne('verify');
  const c = await require('./chat.service').getOrCreatePrivate(userId, botId); // eslint-disable-line global-require
  return { chat: c.id };
}

function proofExpired(r) {
  return !!r.decided_at && Date.now() - new Date(r.decided_at).getTime() >= 90 * 86400000;
}

async function reviewerProof(admin, requestId, mediaId) {
  const authority = require('./admin.service');
  authority.requirePerm(admin, 'users.verify');
  const req = await db.one('SELECT * FROM verify_requests WHERE id = $1', [v.id(requestId, 'request_id')]);
  if (req?.kind === 'chat') authority.requirePerm(admin, 'groups.verify');
  const id = v.id(mediaId, 'media_id');
  const proof = req && !proofExpired(req) && req.media_ids.map(Number).includes(id)
    && await db.one("SELECT * FROM media WHERE id = $1 AND uploader_id = $2 AND kind = 'image'", [id, req.user_id]);
  if (!proof) throw notFound('media_not_found', 'File not found');
  return proof;
}

module.exports = { reviewerProof, eligibility, onMessage, onCallback, adminList, adminDecide, adminAsk, KINDS };
