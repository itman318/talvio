'use strict';

const { randomUUID } = require('crypto');
const db = require('../db');
const settings = require('./settings.service');
const coins = require('./coin.service');
const limit = require('../utils/rateLimit');
const v = require('../utils/validate');
const { badRequest, conflict, forbidden, notFound } = require('../utils/errors');

const categories = ['Productivity', 'Education', 'Entertainment', 'Business', 'Community', 'Utilities'];
const missing = () => notFound('not_found', 'This item is unavailable');
const requireBots = () => settings.requireFeature('feature_bots', 'Bots');

async function activity(id, launch) {
  await db.query(`INSERT INTO bot_activity_daily(bot_id,launches,submissions) VALUES ($1,$2,$3)
    ON CONFLICT(bot_id,day) DO UPDATE SET launches=bot_activity_daily.launches+excluded.launches,
    submissions=bot_activity_daily.submissions+excluded.submissions`, [id, launch ? 1 : 0, launch ? 0 : 1]);
}

async function dashboard(owner, rawId) {
  await requireBots();
  const id = v.id(rawId, 'bot_id');
  limit.enforce('dashboard:' + owner, 60, 60000, 'Try again shortly');
  const bot = await db.one(`SELECT b.store_category,b.accept_coins,u.is_verified,
    (SELECT status FROM verify_requests WHERE bot_id=b.user_id AND user_id=b.owner_id
      AND bot_version=b.ownership_version ORDER BY id DESC LIMIT 1) review,
    (SELECT count(DISTINCT chat_id)::int FROM messages WHERE sender_id=$1 AND type <> 'system'
      AND created_at >= now()-interval '30 days') reached,
    (SELECT count(*)::int FROM messages WHERE sender_id=$1 AND type <> 'system'
      AND created_at >= now()-interval '30 days') sent
    FROM bots b JOIN users u ON u.id=b.user_id WHERE b.user_id=$1 AND b.owner_id=$2`, [id, owner]);
  if (!bot) throw missing();
  const [apps, sales] = await Promise.all([
    db.one(`SELECT coalesce(sum(launches),0) launches,coalesce(sum(submissions),0) submissions
      FROM bot_activity_daily WHERE bot_id=$1 AND day >= (now() AT TIME ZONE 'UTC')::date - 29`, [id]),
    db.one(`SELECT count(*) issued,count(paid_at) paid,coalesce(sum(amount-fee) FILTER(WHERE paid_at IS NOT NULL AND refunded_at IS NULL),0) earned
      FROM bot_invoices WHERE bot_id=$1 AND owner_id=$2 AND created_at>=now()-interval '30 days'`, [id,owner]),
  ]);
  return { ...bot, ...apps, ...sales, categories };
}

async function publish(owner, rawId, p) {
  await requireBots();
  const id = v.id(rawId, 'bot_id');
  if ((p.category !== null && !categories.includes(p.category)) || typeof p.payments !== 'boolean') {
    throw badRequest('invalid_input', 'Choose a category and payment preference');
  }
  const r = await db.one(`UPDATE bots b SET store_category=$3,accept_coins=$4 FROM users u
    WHERE u.id=b.user_id AND b.owner_id=$1 AND b.user_id=$2 AND
    ((u.is_verified AND b.status='active') OR ($3::varchar IS NULL AND NOT $4::boolean)) RETURNING b.user_id`,
  [owner,id,p.category,p.payments]);
  if (!r) throw forbidden('verification_required','An active verified bot is required');
  return { ok:true };
}

async function review(owner, rawId, p) {
  await requireBots();
  const id = v.id(rawId, 'bot_id');
  limit.enforce('review:' + owner, 10, 3600000, 'Try again later');
  const details = v.str(p.details, {field:'details', required:true, min:20, max:1000});
  const eligibility = await require('./verifybot.service').eligibility(owner);
  if (!eligibility.ok) throw forbidden('ineligible',eligibility.checks.filter(x=>!x.ok).map(x=>x.label).join(' · '));
  return db.tx(async c => {
    await c.query('SELECT id FROM users WHERE id=$1 FOR UPDATE', [owner]);
    const b = (await c.query(`SELECT u.username,b.ownership_version FROM bots b JOIN users u ON u.id=b.user_id
      WHERE b.user_id=$1 AND b.owner_id=$2 AND NOT u.is_verified AND b.status='active' FOR UPDATE OF b`, [id,owner])).rows[0];
    if (!b) throw missing();
    if ((await c.query("SELECT 1 FROM verify_requests WHERE user_id=$1 AND status='open'", [owner])).rowCount) {
      throw conflict('pending','You already have a verification request in review');
    }
    const code = 'BOT-' + randomUUID().slice(0,12).toUpperCase();
    await c.query(`INSERT INTO verify_requests (user_id,kind,bot_id,bot_version,details,code)
      VALUES ($1,'bot',$2,$3,$4,$5)`, [owner,id,b.ownership_version,'@' + b.username + ' (bot ' + id + ')\n' + details,code]);
    return { code };
  });
}

async function store(user, q) {
  await requireBots();
  limit.enforce('store:' + user, 90, 60000, 'Try again shortly');
  const query = String(q.q || '').slice(0,60).trim().replace(/^@/, '');
  const after = q.after ? v.id(q.after,'after') : 0;
  const items = await db.many(`SELECT u.id,u.username,u.first_name AS name,b.about,b.store_category AS category,
    b.menu_url IS NOT NULL AS mini FROM bots b JOIN users u ON u.id=b.user_id JOIN users o ON o.id=b.owner_id
    WHERE b.store_category IS NOT NULL AND u.is_verified AND u.status='active' AND b.status='active' AND o.status='active'
    AND ($1='' OR strpos(lower(u.first_name || ' ' || u.username || ' ' || b.about),lower($1))>0)
    AND ($2='' OR b.store_category=$2) AND u.id>$3 ORDER BY u.id LIMIT 25`, [query,String(q.category || ''),after]);
  return { categories,items:items.slice(0,24),next:items.length>24 ? items[23].id : null };
}

async function enabled() {
  await requireBots();
  await settings.requireFeature('feature_coins', 'Coins');
}
function receipt(r) {
  return { id:r.id,reference:r.reference,title:r.title,amount:r.amount,currency:'Hushavia Coins',
    status:r.refunded_at ? 'refunded' : r.paid_at ? 'paid' : new Date(r.expires_at)<=new Date() ? 'expired' : 'pending',
    fee:r.paid_at ? r.fee : undefined,expires_at:r.expires_at,paid_at:r.paid_at,refunded_at:r.refunded_at || null,
    url:'https://hushavia.com/developers/store/#pay=' + r.id };
}
const REFUND_DAYS = 7;
async function invoice(bot, method, p) {
  await enabled();
  limit.enforce('invoice:' + bot.user_id, 120, 60000, 'Try again shortly');
  const ref = v.str(p.reference,{field:'reference',required:true,max:64});
  if (method === 'invoice.refund') return refund(bot, ref);
  if (method === 'invoice.get') {
    const r = await db.one('SELECT * FROM bot_invoices WHERE bot_id=$1 AND bot_version=$2 AND reference=$3',
      [bot.user_id,bot.ownership_version,ref]);
    if (!r) throw missing();
    return receipt(r);
  }
  if (!bot.is_verified || !bot.accept_coins) throw forbidden('payments_off','Enable payments on a verified bot first');
  const title = v.str(p.title,{field:'title',required:true,min:1,max:100});
  // a form or multipart request sends the amount as text ("500")
  const amount = typeof p.amount === 'string' && /^\d{1,6}$/.test(p.amount.trim()) ? Number(p.amount.trim()) : p.amount;
  if (!Number.isInteger(amount) || amount<1 || amount>100000) throw badRequest('invalid_amount','Use 1 to 100000 whole coins');
  const buyer = await db.one(`SELECT m.user_id FROM chats c JOIN chat_members m ON m.chat_id=c.id
    JOIN users u ON u.id=m.user_id WHERE c.id=$1 AND c.type='private' AND NOT u.is_bot AND u.status='active'
    AND EXISTS (SELECT 1 FROM chat_members WHERE chat_id=c.id AND user_id=$2)`, [v.id(p.to,'to'),bot.user_id]);
  if (!buyer || Number(buyer.user_id)===Number(bot.owner_id)) throw missing();
  const r = await db.one(`INSERT INTO bot_invoices(id,bot_id,owner_id,bot_version,buyer_id,reference,title,amount)
    VALUES ($1,$2,$3,$4,$5,$6,$7,$8) ON CONFLICT(bot_id,bot_version,reference)
    DO UPDATE SET reference=excluded.reference WHERE bot_invoices.amount=excluded.amount
      AND bot_invoices.title=excluded.title AND bot_invoices.buyer_id=excluded.buyer_id RETURNING *`,
  [randomUUID(),bot.user_id,bot.owner_id,bot.ownership_version,buyer.user_id,ref,title,amount]);
  if (!r) throw conflict('reference_reused','Choose a new reference for a different order');
  return receipt(r);
}

async function checkout(user, id, confirmation) {
  await enabled();
  if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/.test(id)) throw missing();
  const paying = confirmation !== undefined;
  limit.enforce('checkout:' + user, 60, 60000, 'Please wait');
  if (paying) {
    limit.enforce('coins:send:' + user, 30, 3600000, 'Too many payments');
    await require('./tags.service').assertNotBlocked(user, 'send coins');
  }
  const result = await db.tx(async c => {
    const r = (await c.query(`SELECT i.*,u.username AS bot,o.username AS recipient FROM bot_invoices i
      JOIN bots b ON b.user_id=i.bot_id AND b.owner_id=i.owner_id AND b.ownership_version=i.bot_version
      JOIN users u ON u.id=b.user_id JOIN users o ON o.id=i.owner_id
      WHERE i.id=$1 AND i.buyer_id=$2 AND b.accept_coins AND u.is_verified
        AND b.status='active' AND u.status='active' AND o.status='active' AND NOT o.is_bot
      ${paying ? 'FOR UPDATE OF i FOR SHARE OF b,u' : ''}`, [id,user])).rows[0];
    if (!r) throw missing();
    const view = { ...receipt(r),bot:r.bot,recipient:r.recipient,owner:r.owner_id };
    if (!paying || r.paid_at) return { view };
    if (confirmation?.amount !== r.amount || confirmation?.confirm !== true) throw badRequest('confirm','Confirm the exact amount');
    const users = await c.query("SELECT id FROM users WHERE id IN ($1,$2) AND status='active' AND NOT is_bot ORDER BY id FOR UPDATE",[user,r.owner_id]);
    if (users.rowCount!==2) throw missing();
    const people = require('./user.service');
    if (await people.isBlockedEither(user,r.owner_id,c) || await people.isBlockedEither(user,r.bot_id,c)) {
      throw forbidden('blocked','Payment unavailable');
    }
    const paid = (await c.query('UPDATE bot_invoices SET paid_at=clock_timestamp() WHERE id=$1 AND expires_at>clock_timestamp() AND paid_at IS NULL RETURNING paid_at',[id])).rows[0];
    if (!paid) throw conflict('expired','Invoice expired');
    const note = 'Bot invoice ' + id;
    // Hushavia keeps its fee (set in the admin panel); the developer gets the rest
    const pct = Number((await settings.getAll()).bot_sales_fee_percent) || 0;
    const fee = Math.min(r.amount - 1, Math.floor((r.amount * pct) / 100));
    await c.query('UPDATE bot_invoices SET fee=$2 WHERE id=$1',[id,Math.max(0,fee)]);
    const debit = await coins.change(c,user,-r.amount,'bot_paid',{peerId:r.owner_id,note});
    const credit = await coins.change(c,r.owner_id,r.amount - Math.max(0,fee),'bot_income',{peerId:user,note});
    return { view:{...view,status:'paid',paid_at:paid.paid_at},debit,credit };
  });
  if (result.debit !== undefined) {
    coins.announce(user,result.debit);
    coins.announce(result.view.owner,result.credit);
  }
  return result.view;
}

/**
 * The bot gives a paid invoice back (within 7 days): the buyer gets the whole amount; the developer
 * returns what they got and Hushavia its fee. Needs the developer to still have those coins.
 */
async function refund(bot, ref) {
  const result = await db.tx(async c => {
    const r = (await c.query(`SELECT * FROM bot_invoices WHERE bot_id=$1 AND bot_version=$2 AND reference=$3 FOR UPDATE`,
      [bot.user_id,bot.ownership_version,ref])).rows[0];
    if (!r) throw missing();
    if (r.refunded_at) return { r };
    if (!r.paid_at) throw conflict('not_paid','Only a paid invoice can be refunded');
    if (Date.now() - new Date(r.paid_at).getTime() > REFUND_DAYS * 86400000) {
      throw conflict('refund_window_closed',`Refunds are possible for ${REFUND_DAYS} days after payment`);
    }
    await c.query("SELECT id FROM users WHERE id IN ($1,$2) ORDER BY id FOR UPDATE",[r.buyer_id,r.owner_id]);
    const note = 'Bot invoice ' + r.id + ' refunded';
    let back;
    try {
      back = await coins.change(c,r.owner_id,-(r.amount - r.fee),'bot_refunded',{peerId:r.buyer_id,note});
    } catch (e) {
      if (e.code === 'not_enough_coins') throw conflict('not_enough_coins','The bot owner doesn’t have enough coins for this refund');
      throw e;
    }
    const given = await coins.change(c,r.buyer_id,r.amount,'bot_refund',{peerId:r.owner_id,note});
    const done = (await c.query('UPDATE bot_invoices SET refunded_at=clock_timestamp() WHERE id=$1 RETURNING *',[r.id])).rows[0];
    return { r:done,back,given };
  });
  if (result.given !== undefined) {
    coins.announce(result.r.owner_id,result.back);
    coins.announce(result.r.buyer_id,result.given);
  }
  return receipt(result.r);
}

module.exports = { dashboard, publish, review, store, invoice, checkout, activity, refund };
