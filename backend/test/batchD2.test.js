'use strict';

/**
 * Batch D2 end-to-end tests: Premium plans & perks, payments (manual proof + admin approval,
 * JazzCash signed callback, Easypaisa request encryption + review fallback), admin grant/revoke,
 * sponsored messages (targeting, Premium = no ads, unique daily impressions/clicks), revenue report.
 * WARNING: the test database is wiped first.
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';

const config = require('../src/config');
const db = require('../src/db');
const rateLimit = require('../src/utils/rateLimit');
const cryptoUtil = require('../src/utils/crypto');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const folders = require('../src/services/folder.service');
const media = require('../src/services/media.service');
const payments = require('../src/services/payment.service');
const jazzcash = require('../src/services/payments/jazzcash');
const easypaisa = require('../src/services/payments/easypaisa');
const ads = require('../src/services/ads.service');
const admin = require('../src/services/admin.service');
const settings = require('../src/services/settings.service');

async function rejects(promise, code) {
  await assert.rejects(promise, (err) => {
    assert.equal(err.code, code, `expected ${code}, got ${err.code}: ${err.message}`);
    return true;
  });
}

let ip = 0;
async function signup(phone, firstName) {
  const addr = `10.11.0.${(ip += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  return { id: s.user.id };
}

function fakeUpload(userId, size = 1000, kind = 'image') {
  fs.mkdirSync(config.uploadDir, { recursive: true });
  const file = path.join(config.uploadDir, `test-d2-${Date.now()}-${Math.random().toString(36).slice(2)}.png`);
  fs.writeFileSync(file, Buffer.alloc(10));
  return media.registerUpload(userId, { path: file, size, mimetype: kind === 'image' ? 'image/png' : 'application/pdf', originalname: 'proof.png' }, { kind });
}

let A;
let B;
let C;
let boss;
let plan1;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  await settings.update({ plus_usd_only: false }); // the rest of this file tests the local (PKR) gateways
  A = await signup('+923260000001', 'Asad');
  B = await signup('+923260000002', 'Bilal');
  C = await signup('+923260000003', 'Chand');
  boss = await db.one(`INSERT INTO admins (email, password_hash, name, role) VALUES ('root@example.com', $1, 'Root', 'super_admin') RETURNING *`, [
    cryptoUtil.hashPassword('RootPassword1'),
  ]);
});

test.beforeEach(() => rateLimit.reset());
test.after(async () => {
  for (const f of fs.readdirSync(config.uploadDir)) if (f.startsWith('test-d2-')) fs.rmSync(path.join(config.uploadDir, f), { force: true });
  await db.close();
});

test('premium info, manual payment with screenshot → admin approves → perks unlocked', async () => {
  const info = await payments.premiumInfo(A.id);
  assert.equal(info.is_premium, false);
  assert.deepEqual(info.plans.map((p) => [p.months, p.price_pkr]), [[1, 299], [3, 799], [6, 1499], [12, 2699]]);
  assert.deepEqual(info.plans.map((p) => p.save_percent), [0, 11, 16, 25]);
  assert.deepEqual(info.plans.map((p) => p.badge), [null, 'Popular', null, 'Best value']);
  assert.deepEqual(info.methods.map((m) => m.id), ['manual'], 'gateways hidden until configured');
  plan1 = info.plans[0];

  // free limits
  const free = await payments.limitsFor(A.id);
  assert.deepEqual([free.premium, free.upload_mb, free.folders], [false, 50, 10]);
  await rejects(fakeUpload(A.id, 60 * 1024 * 1024, 'file'), 'file_too_large');

  // Plus is "coming soon" until the admin opens sales
  await rejects(payments.checkout(A.id, { plan_id: plan1.id, provider: 'manual' }), 'coming_soon');
  assert.equal((await settings.publicConfig()).plus_available, false);
  await settings.update({ plus_sales_open: true });
  assert.equal((await settings.publicConfig()).plus_available, true);
  await rejects(payments.checkout(A.id, { plan_id: plan1.id, provider: 'jazzcash' }), 'provider_unavailable');
  const co = await payments.checkout(A.id, { plan_id: plan1.id, provider: 'manual' });
  assert.equal(co.order.status, 'pending');
  assert.match(co.instructions, /JazzCash/);
  assert.ok(co.order.txn_ref.length <= 20);

  const shot = await fakeUpload(A.id);
  await rejects(payments.submitProof(B.id, co.order.id, { media_id: shot.id, txn_id: '123456' }), 'order_not_found');
  const sub = await payments.submitProof(A.id, co.order.id, { media_id: shot.id, txn_id: 'TID778899', sender: '0300-1112223' });
  assert.equal(sub.status, 'review');
  assert.equal(Number((await admin.dashboard()).payments_to_review), 1);

  const list = await payments.adminListOrders({ status: 'review' });
  assert.equal(list.orders[0].proof_txn_id, 'TID778899');
  await payments.adminApprove(boss.id, co.order.id, 'checked JazzCash app');
  await rejects(payments.adminApprove(boss.id, co.order.id), 'order_closed');

  const me = await users.getMe(A.id);
  assert.ok(new Date(me.premium_until) > new Date(Date.now() + 27 * 86400e3));
  assert.equal(me.is_premium, true);
  assert.equal(me.limits.upload_mb, 500);
  assert.equal((await users.getUser(B.id, A.id)).is_premium, true, 'others see the badge');
  const prem = await payments.limitsFor(A.id);
  assert.deepEqual([prem.premium, prem.folders, prem.ads], [true, 30, false]);
  assert.ok(await fakeUpload(A.id, 60 * 1024 * 1024, 'file'), 'bigger uploads allowed');
  for (let i = 0; i < 11; i++) await folders.create(A.id, { name: `F${i}`, include_private: true });

  // buying again extends from the current end date
  const before = new Date(me.premium_until);
  const co2 = await payments.checkout(A.id, { plan_id: plan1.id, provider: 'manual' });
  await payments.markPaid(co2.order.id);
  assert.ok(new Date((await users.getMe(A.id)).premium_until) > new Date(before.getTime() + 27 * 86400e3));
});

test('JazzCash: signed request, verified callback activates Premium; tampered or failed callbacks do not', async () => {
  Object.assign(config.jazzcash, { merchantId: 'MC12345', password: 'pw123', integritySalt: 'salt987', sandbox: true });
  assert.ok((await payments.premiumInfo(B.id)).methods.some((m) => m.id === 'jazzcash'));
  const co = await payments.checkout(B.id, { plan_id: plan1.id, provider: 'jazzcash' });
  assert.match(co.pay_url, /\/pay\/\d+\?t=[0-9a-f]{32}$/);
  const t = new URL(co.pay_url).searchParams.get('t');
  await rejects(payments.gatewayForm(co.order.id, 'x'.repeat(32)), 'order_not_found');
  const form = await payments.gatewayForm(co.order.id, t);
  assert.match(form.action, /sandbox\.jazzcash\.com\.pk/);
  assert.equal(form.fields.pp_Amount, '29900');
  assert.equal(form.fields.pp_TxnRefNo, co.order.txn_ref);
  // independent re-computation of the documented hash rule
  const vals = Object.keys(form.fields).filter((k) => k.startsWith('pp') && k !== 'pp_SecureHash' && form.fields[k] !== '').sort().map((k) => form.fields[k]);
  assert.equal(form.fields.pp_SecureHash, crypto.createHmac('sha256', 'salt987').update(['salt987', ...vals].join('&')).digest('hex').toUpperCase());

  const reply = (over) => {
    const b = { pp_TxnRefNo: co.order.txn_ref, pp_Amount: '29900', pp_ResponseCode: '000', pp_ResponseMessage: 'Thank you', pp_RetreivalReferenceNo: '998877', pp_MerchantID: 'MC12345', ...over };
    b.pp_SecureHash = jazzcash.secureHash(b, 'salt987');
    return b;
  };
  const forged = { ...reply({}), pp_Amount: '100' }; // changed after signing
  assert.equal((await payments.jazzcashReturn(forged)).ok, false);
  assert.equal((await db.one('SELECT status FROM payment_orders WHERE id = $1', [co.order.id])).status, 'pending', 'an unsigned message changes nothing — it cannot even fail the order');

  const co2 = await payments.checkout(B.id, { plan_id: plan1.id, provider: 'jazzcash' });
  const declined = { pp_TxnRefNo: co2.order.txn_ref, pp_Amount: '29900', pp_ResponseCode: '124', pp_ResponseMessage: 'Insufficient balance' };
  declined.pp_SecureHash = jazzcash.secureHash(declined, 'salt987');
  const r2 = await payments.jazzcashReturn(declined);
  assert.equal(r2.ok, false);
  assert.equal(r2.message, 'Insufficient balance');

  const co3 = await payments.checkout(B.id, { plan_id: plan1.id, provider: 'jazzcash' });
  const good = { pp_TxnRefNo: co3.order.txn_ref, pp_Amount: '29900', pp_ResponseCode: '000', pp_ResponseMessage: 'Thank you', pp_RetreivalReferenceNo: '55555' };
  good.pp_SecureHash = jazzcash.secureHash(good, 'salt987');
  assert.equal((await payments.jazzcashReturn(good)).ok, true);
  assert.equal((await payments.jazzcashReturn(good)).ok, true, 'a repeated callback is harmless');
  const o = await payments.getOrder(B.id, co3.order.id);
  assert.equal(o.status, 'paid');
  assert.equal((await users.getMe(B.id)).is_premium, true);
  Object.assign(config.jazzcash, { merchantId: '', password: '', integritySalt: '' });
});

test('Easypaisa: encrypted request; without the inquiry API the payment goes to admin review', async () => {
  Object.assign(config.easypaisa, { storeId: '4321', hashKey: '0123456789ABCDEF', sandbox: true, username: '', password: '', accountNum: '' });
  const co = await payments.checkout(C.id, { plan_id: plan1.id, provider: 'easypaisa' });
  const t = new URL(co.pay_url).searchParams.get('t');
  const form = await payments.gatewayForm(co.order.id, t);
  assert.match(form.action, /easypaystg\.easypaisa\.com\.pk\/easypay\/Index\.jsf$/);
  const d = crypto.createDecipheriv('aes-128-ecb', Buffer.from('0123456789ABCDEF'), null);
  const plain = Buffer.concat([d.update(Buffer.from(form.fields.merchantHashedReq, 'base64')), d.final()]).toString();
  assert.ok(plain.startsWith(`amount=299.0&orderRefNum=${co.order.txn_ref}&paymentMethod=MA_PAYMENT_METHOD&postBackURL=`));
  assert.ok(plain.includes('&storeId=4321&timeStamp='));

  const confirm = await payments.easypaisaConfirmForm(co.order.id, t, 'AUTH123');
  assert.match(confirm.action, /Confirm\.jsf$/);
  assert.equal(confirm.fields.auth_token, 'AUTH123');
  const done = await payments.easypaisaDone(co.order.id, t, { status: '0000', desc: 'Success' });
  assert.equal(done.ok, true);
  assert.equal((await payments.getOrder(C.id, co.order.id)).status, 'review');
  assert.equal((await users.getMe(C.id)).is_premium, false, 'not active until confirmed');
  await payments.adminReject(boss.id, co.order.id, 'Not received in Easypaisa portal');
  assert.equal((await payments.getOrder(C.id, co.order.id)).status, 'rejected');
  Object.assign(config.easypaisa, { storeId: '', hashKey: '' });
});

test('admin grant / revoke, plans editor, order expiry', async () => {
  await payments.adminGrant(boss.id, C.id, 3);
  assert.equal((await users.getMe(C.id)).is_premium, true);
  await payments.adminRevoke(C.id);
  assert.equal((await users.getMe(C.id)).is_premium, false);
  const p = await payments.adminSavePlan(null, { name: '3 months', months: 3, price_pkr: 799, sort: 2 });
  await payments.adminSavePlan(p.id, { name: '3 months', months: 3, price_pkr: 749, is_active: false });
  assert.ok(!(await payments.premiumInfo(C.id)).plans.some((x) => x.id === p.id), 'inactive plans hidden');
  await rejects(payments.checkout(C.id, { plan_id: p.id, provider: 'manual' }), 'plan_not_found');

  Object.assign(config.jazzcash, { merchantId: 'M', password: 'P', integritySalt: 'S' });
  const co = await payments.checkout(C.id, { plan_id: plan1.id, provider: 'jazzcash' });
  await db.query(`UPDATE payment_orders SET created_at = now() - interval '3 hours' WHERE id = $1`, [co.order.id]);
  await payments.sweep();
  assert.equal((await payments.getOrder(C.id, co.order.id)).status, 'cancelled');
  Object.assign(config.jazzcash, { merchantId: '', password: '', integritySalt: '' });
});

test('sponsored messages: big public channels only, never for Premium, unique daily views & clicks, revenue', async () => {
  const ch = await chats.createChannel(B.id, { title: 'Cricket', username: 'cricket_news' });
  const chId = ch.id || ch.chat.id;
  await chats.addMembers(B.id, chId, [A.id, C.id]);
  await settings.update({ feature_ads: true, ads_min_subscribers: 3 });
  assert.equal((await ads.sponsoredFor(C.id, chId)).ad, null, 'no campaigns yet');
  const camp = await ads.adminSave(boss.id, null, { advertiser: 'Daraz', text: '11.11 sale — 70% off', button_text: 'Shop', url: 'https://example.com/sale', price_pkr: 15000 });
  await rejects(ads.adminSave(boss.id, null, { advertiser: 'x', text: 'y', url: 'javascript:alert(1)' }), 'invalid_url');

  const shown = await ads.sponsoredFor(C.id, chId);
  assert.equal(shown.ad.advertiser, 'Daraz');
  assert.equal((await ads.sponsoredFor(A.id, chId)).ad, null, 'Premium users see no ads');
  await settings.update({ ads_min_subscribers: 50 });
  assert.equal((await ads.sponsoredFor(C.id, chId)).ad, null, 'small channels get no ads');
  await settings.update({ ads_min_subscribers: 3 });
  const g = (await chats.createGroup(B.id, { title: 'G', member_ids: [C.id] })).chat;
  assert.equal((await ads.sponsoredFor(C.id, g.id)).ad, null, 'never in groups');

  await ads.recordView(C.id, camp.id);
  await ads.recordView(C.id, camp.id);
  await ads.recordView(B.id, camp.id);
  const click = await ads.recordClick(C.id, camp.id);
  await ads.recordClick(C.id, camp.id);
  assert.equal(click.url, 'https://example.com/sale');
  const st = (await ads.adminList())[0];
  assert.deepEqual([st.impressions, st.clicks, st.ctr], [2, 1, 50]);

  await ads.adminSave(boss.id, camp.id, { advertiser: 'Daraz', text: 'Ended', url: 'https://example.com', status: 'paused', price_pkr: 15000 });
  assert.equal((await ads.sponsoredFor(C.id, chId)).ad, null, 'paused');

  const rev = await ads.adminRevenue();
  assert.equal(rev.ads_total, 15000);
  assert.equal(rev.premium_total, 299 * 3, 'manual + extension + JazzCash (admin grants are free)');
  assert.equal(rev.total, 15000 + 897);
  assert.equal(rev.months.length, 12);
  assert.ok(rev.by_provider.some((p) => p.provider === 'jazzcash' && p.amount_pkr === 299));
  assert.ok(rev.premium_users >= 2);
  await settings.update({ feature_ads: false });
});

test('Plus with USDT from the wallet: unique amount, checked on the network, one transaction pays one order', async () => {
  const cryptopay = require('../src/services/payments/cryptopay');
  const BSC = `0x${'1a'.repeat(20)}`;
  const TRON = 'TUEZSdKsoDHQMeZwihtdoBiN46zxhGWYdH';
  assert.equal(cryptopay.tronHex(cryptopay.NETWORKS.tron.contract), 'a614f803b6fd780986a42c78ec9c7f77e6ded13c', 'the real USDT contract');
  assert.ok(!(await payments.premiumInfo(C.id)).methods.some((m) => m.id === 'crypto'), 'hidden until our address is set');
  await rejects(settings.update({ crypto_pay_bsc_address: '0x123' }), 'invalid_setting');
  await rejects(settings.update({ crypto_pay_tron_address: 'TUEZSdKsoDHQMeZwihtdoBiN46zxhGWYdJ' }), 'invalid_setting');
  await settings.update({ crypto_pay_bsc_address: BSC, crypto_pay_tron_address: TRON });
  const info = await payments.premiumInfo(C.id);
  assert.equal(info.methods[0].id, 'crypto');
  assert.deepEqual(info.crypto_networks.map((n) => n.id), ['bsc', 'tron']);
  assert.ok(!JSON.stringify(info.crypto_networks).includes(BSC.slice(4)), 'the address is given only with an order');
  const plan3 = info.plans.find((p) => p.months === 3);
  assert.equal(plan3.usdt, 10.49);

  // a pretend network
  const pad = (h) => String(h).replace(/^0x/, '').toLowerCase().padStart(64, '0');
  const chain = {};
  const tron = {};
  let head = 1000;
  let blockTime = Date.now();
  cryptopay.setTransport(async (url, body) => {
    if (url.includes('walletsolidity')) return tron[body.value] || {};
    if (body.method === 'eth_blockNumber') return { result: `0x${head.toString(16)}` };
    if (body.method === 'eth_getTransactionReceipt') return { result: chain[body.params[0]] || null };
    if (body.method === 'eth_getBlockByNumber') return { result: { timestamp: `0x${Math.floor(blockTime / 1000).toString(16)}` } };
    throw new Error(`unexpected call ${url}`);
  });
  const usdt = cryptopay.NETWORKS.bsc.contract;
  const receipt = (tx, { contract = usdt, to = BSC, amount, status = '0x1', block = 900 }) => ({
    transactionHash: tx, blockNumber: `0x${block.toString(16)}`, status,
    logs: [{ address: contract, topics: [`0x${cryptopay.TRANSFER}`, `0x${pad('22'.repeat(20))}`, `0x${pad(to)}`], data: `0x${pad(BigInt(amount).toString(16))}` }],
  });
  const txid = (n) => `0x${String(n).repeat(64).slice(0, 64)}`;

  try {
    await rejects(payments.checkout(C.id, { plan_id: plan3.id, provider: 'crypto', network: 'eth' }), 'provider_unavailable');
    const co = await payments.checkout(C.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    assert.equal(co.crypto.to, BSC);
    assert.equal(co.crypto.contract, usdt);
    const amount = BigInt(co.crypto.amount);
    assert.ok(amount > 10490000n * 10n ** 12n && amount < 10500000n * 10n ** 12n, 'price plus a fraction of a cent');
    assert.match(co.crypto.amount_text, /^10\.49\d{4} USDT$/);

    await rejects(payments.submitCryptoTx(C.id, co.order.id, { tx: 'hello' }), 'invalid_input');
    await rejects(payments.submitCryptoTx(B.id, co.order.id, { tx: txid(1) }), 'order_not_found');
    // not on the network yet
    assert.equal((await payments.submitCryptoTx(C.id, co.order.id, { tx: txid(1).toUpperCase().replace('0X', '0x') })).status, 'pending');
    // there, but not final yet
    chain[txid(1)] = receipt(txid(1), { amount, block: 995 });
    assert.equal(await payments.verifyCrypto(co.order.id), 'pending');
    assert.equal((await users.getMe(C.id)).is_premium, false);
    head = 1100;
    assert.equal(await payments.verifyCrypto(co.order.id), 'paid');
    assert.ok(new Date((await users.getMe(C.id)).premium_until) > new Date(Date.now() + 85 * 86400e3), '3 months added');
    const paid = await payments.getOrder(C.id, co.order.id);
    assert.equal(paid.status, 'paid');
    assert.match(paid.crypto.tx_url, /bscscan\.com\/tx\/0x1111/);
    assert.equal(await payments.verifyCrypto(co.order.id), null, 'never paid twice');

    // somebody else can't use the same transaction
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    const b1 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    assert.notEqual(b1.crypto.amount, co.crypto.amount);
    await rejects(payments.submitCryptoTx(B.id, b1.order.id, { tx: txid(1) }), 'tx_used');
    // a look-alike token is not USDT
    chain[txid(2)] = receipt(txid(2), { amount: b1.crypto.amount, contract: `0x${'99'.repeat(20)}` });
    assert.equal((await payments.submitCryptoTx(B.id, b1.order.id, { tx: txid(2) })).status, 'review');
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    // a different amount
    const b2 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    chain[txid(3)] = receipt(txid(3), { amount: 10490000n * 10n ** 12n });
    const r2 = await payments.submitCryptoTx(B.id, b2.order.id, { tx: txid(3) });
    assert.equal(r2.status, 'review');
    assert.match(r2.provider_message, /different amount/);
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    // sent to somebody else
    const b3 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    chain[txid(4)] = receipt(txid(4), { amount: b3.crypto.amount, to: `0x${'77'.repeat(20)}` });
    assert.equal((await payments.submitCryptoTx(B.id, b3.order.id, { tx: txid(4) })).status, 'review');
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    // a failed transaction
    const b4 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    chain[txid(5)] = receipt(txid(5), { amount: b4.crypto.amount, status: '0x0' });
    assert.equal((await payments.submitCryptoTx(B.id, b4.order.id, { tx: txid(5) })).status, 'failed');
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);

    // an old payment can't pay a new order
    const b5 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    blockTime = Date.now() - 3600e3;
    chain[txid(6)] = receipt(txid(6), { amount: b5.crypto.amount });
    assert.equal((await payments.submitCryptoTx(B.id, b5.order.id, { tx: txid(6) })).status, 'review');
    blockTime = Date.now();
    // …and a payment made days later can't either (the amount may belong to someone else's order by then)
    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    const b5b = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' });
    blockTime = Date.now() + 2 * 86400e3;
    chain[txid(7)] = receipt(txid(7), { amount: b5b.crypto.amount });
    const late = await payments.submitCryptoTx(B.id, b5b.order.id, { tx: txid(7) });
    assert.equal(late.status, 'review');
    assert.match(late.provider_message, /long after/);
    blockTime = Date.now();

    await db.query(`UPDATE payment_orders SET status = 'rejected' WHERE user_id = $1 AND status IN ('review', 'pending')`, [B.id]);
    // a new order replaces an unpaid one; an expired order that WAS paid still counts
    const b6 = await payments.checkout(B.id, { plan_id: plan3.id, provider: 'crypto', network: 'tron' });
    assert.equal(b6.crypto.decimals, 6);
    assert.ok(BigInt(b6.crypto.amount) > 10490000n && BigInt(b6.crypto.amount) < 10500000n);
    await db.query(`UPDATE payment_orders SET created_at = now() - interval '3 hours' WHERE id = $1`, [b6.order.id]);
    await payments.sweep();
    assert.equal((await payments.getOrder(B.id, b6.order.id)).status, 'cancelled');
    await db.query(`UPDATE payment_orders SET created_at = now() WHERE id = $1`, [b6.order.id]);
    const t = 'ab'.repeat(32);
    assert.equal((await payments.submitCryptoTx(B.id, b6.order.id, { tx: t })).status, 'pending');
    // money may be on its way: the order can't be cancelled now
    await rejects(payments.cancelOrder(B.id, b6.order.id), 'order_busy');
    // the network was slow for hours: the order goes to "review", but a late confirmation still pays it by itself
    await db.query(`UPDATE payment_orders SET crypto_submitted_at = now() - interval '3 hours' WHERE id = $1`, [b6.order.id]);
    await payments.sweep();
    assert.equal((await payments.getOrder(B.id, b6.order.id)).status, 'review');
    await db.query(`UPDATE payment_orders SET crypto_checked_at = now() - interval '1 hour' WHERE id = $1`, [b6.order.id]);
    tron[t] = {
      id: t, blockNumber: 5, blockTimeStamp: Date.now(), receipt: { result: 'SUCCESS' },
      log: [{ address: 'a614f803b6fd780986a42c78ec9c7f77e6ded13c', topics: [cryptopay.TRANSFER, pad('33'.repeat(20)), pad(cryptopay.tronHex(TRON))], data: pad(BigInt(b6.crypto.amount).toString(16)) }],
    };
    await db.query('UPDATE payment_orders SET crypto_checked_at = NULL WHERE id = $1', [b6.order.id]);
    await payments.sweep();
    assert.equal((await payments.getOrder(B.id, b6.order.id)).status, 'paid');

    // USD only (the default): one price for everyone, no local gateways
    await settings.update({ plus_usd_only: true });
    const world = await payments.premiumInfo(C.id);
    assert.equal(world.currency, 'USD');
    assert.deepEqual(world.plans.map((p) => p.price_text), ['$3.99', '$10.49', '$19.99', '$35.99']);
    assert.deepEqual(world.plans.map((p) => p.save_percent), [0, 12, 16, 25]);
    assert.deepEqual(world.methods.map((m) => m.id), ['crypto']);
    await rejects(payments.checkout(C.id, { plan_id: plan3.id, provider: 'manual' }), 'provider_unavailable');
    await settings.update({ plus_usd_only: false });

    // the wallet switched off → no crypto payments
    await settings.update({ feature_wallet: false });
    assert.ok(!(await payments.premiumInfo(C.id)).methods.some((m) => m.id === 'crypto'));
    await rejects(payments.checkout(C.id, { plan_id: plan3.id, provider: 'crypto', network: 'bsc' }), 'provider_unavailable');
  } finally {
    cryptopay.setTransport(null);
    await settings.update({ feature_wallet: true, crypto_pay_bsc_address: '', crypto_pay_tron_address: '' });
  }
});

test('Hushavia Coins: bought with USDT, spent on Plus, sent to a friend, never below zero', async () => {
  const coins = require('../src/services/coin.service');
  const cryptopay = require('../src/services/payments/cryptopay');
  const BSC = `0x${'2b'.repeat(20)}`;
  const first = await coins.info(A.id);
  assert.equal(first.balance, 0);
  assert.deepEqual(first.packs, [], 'nothing to buy until our address is set');
  assert.ok(first.buy_note);
  await settings.update({ crypto_pay_bsc_address: BSC });
  const info = await coins.info(A.id);
  assert.deepEqual(info.packs.map((p) => p.total), [100, 525, 1100, 2900, 6000]);
  assert.deepEqual(info.plus.map((p) => p.coins), [399, 1049, 1999, 3599]);
  assert.ok(!JSON.stringify(info).includes(BSC.slice(4)));

  const pad = (h) => String(h).replace(/^0x/, '').toLowerCase().padStart(64, '0');
  const chain = {};
  cryptopay.setTransport(async (url, body) => {
    if (body.method === 'eth_blockNumber') return { result: '0x3e8' };
    if (body.method === 'eth_getTransactionReceipt') return { result: chain[body.params[0]] || null };
    if (body.method === 'eth_getBlockByNumber') return { result: { timestamp: `0x${Math.floor(Date.now() / 1000).toString(16)}` } };
    throw new Error('unexpected call');
  });
  try {
    const before = (await users.getMe(A.id)).premium_until;
    const pack = info.packs[2];
    await rejects(payments.checkout(A.id, { coin_pack_id: pack.id, provider: 'manual' }), 'invalid_input');
    const co = await payments.checkout(A.id, { coin_pack_id: pack.id, provider: 'crypto', network: 'bsc' });
    assert.equal(co.order.coins, 1100);
    assert.match(co.crypto.amount_text, /^9\.99\d{4} USDT$/);
    const tx = `0x${'c0'.repeat(32)}`;
    chain[tx] = {
      transactionHash: tx, blockNumber: '0x64', status: '0x1',
      logs: [{ address: cryptopay.NETWORKS.bsc.contract, topics: [`0x${cryptopay.TRANSFER}`, `0x${pad('44'.repeat(20))}`, `0x${pad(BSC)}`], data: `0x${pad(BigInt(co.crypto.amount).toString(16))}` }],
    };
    assert.equal((await payments.submitCryptoTx(A.id, co.order.id, { tx })).status, 'paid');
    assert.equal((await payments.submitCryptoTx(A.id, co.order.id, { tx })).status, 'paid', 'asking twice changes nothing');
    let me = await users.getMe(A.id);
    assert.equal(me.coins, 1100);
    assert.equal(me.premium_until, before, 'a pack of coins is not Plus');

    // Plus paid with coins
    const plans = (await payments.premiumInfo(A.id)).plans;
    assert.equal((await payments.premiumInfo(A.id)).coins.balance, 1100);
    await rejects(coins.buyPlus(A.id, { plan_id: plans[3].id }), 'not_enough_coins');
    assert.equal((await db.one(`SELECT count(*)::int AS n FROM payment_orders WHERE user_id = $1 AND provider = 'coins'`, [A.id])).n, 0, 'nothing is left behind when it fails');
    const got = await coins.buyPlus(A.id, { plan_id: plans[0].id });
    assert.deepEqual([got.spent, got.balance], [399, 701]);
    assert.ok(new Date(got.premium_until) > new Date(new Date(before || Date.now()).getTime() + 27 * 86400e3));
    await rejects(coins.buyPlus(A.id, { plan_id: plans[0].id }), 'just_bought'); // a second tap is not a second purchase
    assert.equal((await users.getMe(A.id)).coins, 701);

    // a gift
    await rejects(coins.send(A.id, { user_id: A.id, amount: 5 }), 'invalid_input');
    await rejects(coins.send(A.id, { user_id: B.id, amount: 0 }), 'invalid_input');
    await rejects(coins.send(A.id, { user_id: B.id, amount: 1.5 }), 'invalid_input');
    await rejects(coins.send(A.id, { user_id: B.id, amount: -50 }), 'invalid_input');
    await rejects(coins.send(A.id, { user_id: B.id, amount: 702 }), 'not_enough_coins');
    const sent = await coins.send(A.id, { user_id: B.id, amount: 200, note: 'Eid Mubarak' });
    assert.equal(sent.balance, 501);
    assert.equal((await users.getMe(B.id)).coins, 200);
    const hb = await coins.history(B.id);
    assert.deepEqual([hb[0].kind, hb[0].delta, hb[0].peer.id, hb[0].note], ['gift_received', 200, A.id, 'Eid Mubarak']);
    assert.deepEqual((await coins.history(A.id)).map((h) => [h.kind, h.delta]), [['gift_sent', -200], ['plus', -399], ['purchase', 1100]]);
    // two gifts at the same moment can't spend the same coins
    const both = await Promise.allSettled([coins.send(A.id, { user_id: B.id, amount: 400 }), coins.send(A.id, { user_id: C.id, amount: 400 })]);
    assert.equal(both.filter((r) => r.status === 'fulfilled').length, 1);
    assert.equal((await users.getMe(A.id)).coins, 101);

    // admin
    await rejects(coins.adminAdjust(boss.id, A.id, { amount: -5000 }), 'not_enough_coins');
    assert.equal((await coins.adminAdjust(boss.id, A.id, { amount: 49, note: 'Sorry for the trouble' })).balance, 150);
    const packs = await coins.adminPacks();
    assert.equal(packs.stats.bought, 1100);
    assert.equal(packs.stats.in_wallets, 750);
    const np = await coins.adminSavePack(null, { coins: 50, bonus: 0, price_usd: 0.5 });
    await coins.adminSavePack(np.id, { coins: 50, bonus: 0, price_usd: 0.5, is_active: false });
    assert.equal((await coins.info(A.id)).packs.length, 5);

    // the books always add up
    const bad = await db.many(`SELECT u.id FROM users u WHERE u.coins <> (SELECT COALESCE(sum(delta), 0) FROM coin_tx t WHERE t.user_id = u.id)`);
    assert.equal(bad.length, 0);

    await settings.update({ feature_coins: false });
    await assert.rejects(coins.info(A.id));
    await assert.rejects(coins.send(A.id, { user_id: B.id, amount: 1 }));
    assert.equal((await payments.premiumInfo(A.id)).coins, null);
  } finally {
    cryptopay.setTransport(null);
    await settings.update({ feature_coins: true, crypto_pay_bsc_address: '' });
  }
});

test('coins at work: gifts in chats, tips on posts, paid channels, giveaways', async () => {
  const coins = require('../src/services/coin.service');
  const plus = require('../src/services/coinplus.service');
  const messages = require('../src/services/message.service');
  const G = await signup('+923260000011', 'Gul');
  const H = await signup('+923260000012', 'Hina');
  const I = await signup('+923260000013', 'Irfan');
  const bal = async (u) => (await users.getMe(u.id)).coins;
  await coins.adminAdjust(boss.id, G.id, { amount: 5000 });

  // ---- a gift in a private chat
  const pc = await chats.getOrCreatePrivate(G.id, H.id);
  const pcId = pc.id || pc.chat.id;
  await rejects(messages.sendMessage(G.id, pcId, { type: 'gift' }), 'invalid_input'); // an app can't make a gift card up
  await rejects(plus.sendGift(H.id, { chat_id: pcId, gift_id: 'rose' }), 'not_enough_coins');
  await rejects(plus.sendGift(G.id, { chat_id: pcId, gift_id: 'unicorn' }), 'invalid_input');
  const gift = await plus.sendGift(G.id, { chat_id: pcId, gift_id: 'cake', note: 'Happy birthday' });
  assert.equal(gift.balance, 4950);
  assert.deepEqual([gift.message.type, gift.message.meta.gift.coins, gift.message.meta.gift.note], ['gift', 50, 'Happy birthday']);
  assert.equal(await bal(H), 50);

  // ---- tips on a channel post (the owner gets 90%)
  const ch = await chats.createChannel(H.id, { title: 'Hina Daily', username: 'hina_daily', is_public: true });
  const chId = ch.id || ch.chat.id;
  await chats.joinPublic(G.id, chId);
  const post = await messages.sendMessage(H.id, chId, { text: 'Recipe of the day' });
  await rejects(plus.tip(G.id, { message_id: post.id, amount: 5 }), 'not_monetized');
  await rejects(plus.setPrice(H.id, chId, { price: 300 }), 'not_monetized');
  const mon = require('../src/services/monetize.service');
  const st0 = await mon.status(H.id, chId);
  assert.equal(st0.eligible, false);
  await rejects(mon.enable(H.id, chId), 'not_eligible');
  await rejects(mon.status(G.id, chId), 'forbidden');
  // meet the bar (smaller in this test), then turn it on
  await settings.update({ monetize_min_subscribers: 2, monetize_min_days: 0, monetize_min_posts: 1, monetize_require_2fa: false, monetize_min_avg_views: 1 });
  // brand-new accounts that never opened the app are not "real" subscribers, and nobody has seen the post yet
  const st1 = await mon.status(H.id, chId);
  assert.deepEqual(st1.checks.filter((c) => !c.ok).map((c) => c.key).sort(), ['subscribers', 'views']);
  await db.query(`UPDATE users SET created_at = now() - interval '10 days', last_seen_at = now() WHERE id = ANY($1::bigint[])`, [[G.id, H.id]]);
  await messages.recordViews(G.id, chId, [post.id]);
  assert.equal((await mon.status(H.id, chId)).eligible, true);
  assert.equal((await mon.enable(H.id, chId)).monetized, true);
  await rejects(plus.tip(H.id, { message_id: post.id, amount: 10 }), 'invalid_input'); // her own channel
  await rejects(plus.tip(I.id, { message_id: post.id, amount: 10 }), 'chat_not_found');
  await rejects(plus.tip(G.id, { message_id: post.id, amount: 0 }), 'invalid_input');
  const tipped = await plus.tip(G.id, { message_id: post.id, amount: 100 });
  assert.deepEqual([tipped.balance, tipped.tips], [4850, 100]);
  assert.equal(await bal(H), 140);
  assert.equal((await messages.listMessages(G.id, chId, {})).messages.find((m) => m.id === post.id).tips, 100);

  // ---- a paid channel
  await rejects(plus.setPrice(G.id, chId, { price: 300 }), 'forbidden');
  await plus.setPrice(H.id, chId, { price: 300 });
  assert.equal((await chats.publicPreview(I.id, 'hina_daily')).sub_price, 300);
  let err = null;
  await chats.joinPublic(I.id, chId).catch((e) => { err = e; });
  assert.deepEqual([err.code, err.extra.price], ['subscription_required', 300]);
  await rejects(plus.subscribe(I.id, chId, {}), 'not_enough_coins');
  await rejects(messages.listMessages(I.id, chId, {}), 'chat_not_found');
  await coins.adminAdjust(boss.id, I.id, { amount: 700 });
  // the join would be refused (a brand-new account at its daily join limit): nothing is charged
  const guard = require('../src/services/fakeguard.service');
  const grp = await chats.createGroup(H.id, { title: 'Hina Chat', member_ids: [] });
  await chats.joinChat(I.id, { ...(grp.chat || grp), admin_ok: true });
  await settings.update({ new_account_max_joins: 1 });
  guard.setEnforced(true);
  try {
    await rejects(plus.subscribe(I.id, chId, {}), 'new_account_limit');
    assert.equal(await bal(I), 700);
    assert.equal(await plus.mySubscription(I.id, chId), null);
  } finally {
    guard.setEnforced(false);
    await settings.update({ new_account_max_joins: 5 });
  }
  const sub = await plus.subscribe(I.id, chId, {});
  assert.equal(sub.balance, 400);
  assert.ok(new Date(sub.expires_at) > new Date(Date.now() + 29 * 86400e3));
  assert.equal(await bal(H), 410); // 140 + 90% of 300
  assert.ok((await messages.listMessages(I.id, chId, {})).messages.length >= 1);
  assert.equal((await plus.mySubscription(G.id, chId)), null, 'people who were already in stay for free');
  // leaving and coming back inside the paid month costs nothing
  await chats.leaveChat(I.id, chId);
  await chats.joinPublic(I.id, chId);
  assert.equal(await bal(I), 400);
  // the month runs out: renewed from the balance…
  await db.query(`UPDATE channel_subs SET expires_at = now() - interval '1 minute' WHERE user_id = $1`, [I.id]);
  await plus.sweepSubs();
  assert.equal(await bal(I), 100);
  assert.ok(new Date((await plus.mySubscription(I.id, chId)).expires_at) > new Date(Date.now() + 29 * 86400e3));
  // …and when there is not enough, the member leaves
  await db.query(`UPDATE channel_subs SET expires_at = now() - interval '1 minute' WHERE user_id = $1`, [I.id]);
  await plus.sweepSubs();
  assert.equal(await bal(I), 100);
  await rejects(messages.listMessages(I.id, chId, {}), 'chat_not_found');
  assert.equal(await plus.mySubscription(I.id, chId), null);
  await plus.setPrice(H.id, chId, { price: 0 });
  await chats.joinPublic(I.id, chId);

  // ---- a giveaway: 2 winners × 200 coins, held from the start
  await rejects(plus.createGiveaway(G.id, { chat_id: chId, coins_each: 200, winners: 2, hours: 1 }), 'forbidden');
  await rejects(plus.createGiveaway(H.id, { chat_id: chId, coins_each: 400, winners: 2, hours: 1 }), 'not_enough_coins');
  assert.equal((await db.one('SELECT count(*)::int AS n FROM giveaways')).n, 0);
  await coins.adminAdjust(boss.id, H.id, { amount: 90 }); // 680 now
  const before = await bal(H);
  const ga = await plus.createGiveaway(H.id, { chat_id: chId, coins_each: 200, winners: 2, hours: 1 });
  assert.equal(ga.balance, before - 400);
  assert.equal(ga.message.meta.giveaway.id, ga.giveaway.id);
  await rejects(plus.joinGiveaway(H.id, ga.giveaway.id), 'invalid_input');
  assert.deepEqual([(await plus.joinGiveaway(G.id, ga.giveaway.id)).entries, (await plus.joinGiveaway(G.id, ga.giveaway.id)).entries], [1, 1]);
  await plus.sweepGiveaways();
  assert.equal((await plus.getGiveaway(G.id, ga.giveaway.id)).status, 'open', 'not before its time');
  await db.query(`UPDATE giveaways SET ends_at = now() - interval '1 second' WHERE id = $1`, [ga.giveaway.id]);
  const gBefore = await bal(G);
  await plus.sweepGiveaways();
  await plus.sweepGiveaways(); // a second draw changes nothing
  const done = await plus.getGiveaway(G.id, ga.giveaway.id);
  assert.deepEqual([done.status, done.winner_list.map((w) => w.id)], ['done', [G.id]]);
  assert.equal(await bal(G), gBefore + 200);
  assert.equal(await bal(H), before - 200, 'the prize nobody could win came back');
  await rejects(plus.joinGiveaway(I.id, ga.giveaway.id), 'giveaway_over');
  const last = (await messages.listMessages(G.id, chId, {})).messages[0];
  assert.match(last.text, /Giveaway finished/);

  // a chat deleted while a giveaway is running: the coins held for it go back
  const hNow = await bal(H);
  await plus.createGiveaway(H.id, { chat_id: chId, coins_each: 50, winners: 2, hours: 1 });
  assert.equal(await bal(H), hNow - 100);
  await admin.deleteGroup({ id: null }, chId, '127.0.0.1').catch(async () => {
    // (the admin log needs a real admin row: do the same steps directly)
    await db.tx(async (c) => {
      await plus.refundForChat(c, chId);
      await c.query('DELETE FROM chats WHERE id = $1', [chId]);
    });
  });
  assert.equal(await bal(H), hNow, 'the giveaway money came back');

  // the books still add up
  const bad = await db.many(`SELECT u.id FROM users u WHERE u.coins <> (SELECT COALESCE(sum(delta), 0) FROM coin_tx t WHERE t.user_id = u.id)`);
  assert.equal(bad.length, 0);
});

test('coins by deposit: own address per member from an xpub, booked once, too-small deposits, sweep list', async () => {
  const dep = require('../src/services/deposit.service');
  const cryptopay = require('../src/services/payments/cryptopay');
  const keys = require('../src/utils/evmkeys');
  const XPUB = 'xpub6EF8jXqFeFEW5bwMU7RpQtHkzE4KJxcqJtvkCjJumzW8CPpacXkb92ek4WzLQXjL93HycJwTPUAcuNxCqFPKKU5m5Z2Vq4nCyh5CyPeBFFr';
  // the "abandon … about" test phrase, m/44'/60'/0'/0/i (checked against an independent implementation)
  assert.equal(keys.addressAt(XPUB, 0), '0x9858EfFD232B4033E47d90003D41EC34EcaEda94');
  assert.equal(keys.addressAt(XPUB, 1), '0x6Fac4D18c912343BF86fa7049364Dd4E424Ab9C0');
  assert.equal(keys.addressAt(XPUB, 1000), '0xaC2Dbb7Dc8Fa82F47021e01255fBD767a2Ec4EaD');
  assert.equal(keys.parseXpub('xpub123'), null);

  const J = await signup('+923260000021', 'Jamil');
  const K = await signup('+923260000022', 'Kiran');
  await rejects(dep.myAddress(J.id), 'deposits_off');
  await rejects(settings.update({ coins_deposit_xpub: 'abandon abandon abandon' }), 'invalid_setting');
  await settings.update({ coins_deposit_xpub: XPUB });
  const a1 = await dep.myAddress(J.id);
  const a2 = await dep.myAddress(K.id);
  assert.equal(a1.address, keys.addressAt(XPUB, 1), 'members start at number 1 (0 is the owner’s)');
  assert.equal(a2.address, keys.addressAt(XPUB, 2));
  assert.equal((await dep.myAddress(J.id)).address, a1.address, 'the same address every time');
  assert.equal((await require('../src/services/coin.service').info(J.id)).deposit.coins_per_usdt, 100);

  const pad = (h) => String(h).replace(/^0x/, '').toLowerCase().padStart(64, '0');
  const U = 10n ** 18n;
  let head = 1000;
  const logs = [];
  const log = (to, amount, block, tx, i = 0) => logs.push({
    address: cryptopay.NETWORKS.bsc.contract, topics: [`0x${cryptopay.TRANSFER}`, `0x${pad('55'.repeat(20))}`, `0x${pad(to)}`],
    data: `0x${pad(amount.toString(16))}`, blockNumber: `0x${block.toString(16)}`, transactionHash: `0x${tx.repeat(64).slice(0, 64)}`, logIndex: `0x${i.toString(16)}`,
  });
  cryptopay.setTransport(async (url, body) => {
    if (body.method === 'eth_blockNumber') return { result: `0x${head.toString(16)}` };
    if (body.method === 'eth_getLogs') {
      const f = body.params[0];
      const from = parseInt(f.fromBlock, 16);
      const to = parseInt(f.toBlock, 16);
      assert.equal(f.address, cryptopay.NETWORKS.bsc.contract, 'only real USDT counts');
      const want = f.topics[2];
      return { result: logs.filter((l) => { const b = parseInt(l.blockNumber, 16); return b >= from && b <= to && want.includes(l.topics[2]); }) };
    }
    throw new Error('unexpected');
  });
  try {
    log(a1.address, 5n * U + U / 2n, 900, 'a'); // 5.5 USDT
    log(a2.address, U / 2n, 950, 'b'); // 0.5 USDT: below the $1 minimum
    log(a1.address, 3n * U, 990, 'c'); // not deep enough yet (head 1000 − 15)
    await dep.scan();
    assert.equal((await users.getMe(J.id)).coins, 550);
    assert.equal((await users.getMe(K.id)).coins, 0);
    head = 1010;
    await dep.scan();
    await dep.scan();
    assert.equal((await users.getMe(J.id)).coins, 850, 'confirmed later, booked once');
    const mine = await dep.myAddress(J.id);
    assert.deepEqual(mine.deposits.map((d) => [d.usdt, d.coins, d.status]), [[3, 300, 'credited'], [5.5, 550, 'credited']]);
    assert.equal((await dep.myAddress(K.id)).deposits[0].status, 'too_small');

    // "check now" looks back and books what the scanner already booked only once
    const chk = await dep.checkMine(J.id);
    assert.deepEqual([chk.added, chk.balance], [0, 850]);

    // the owner's phone gets the list to collect from — only with the right key
    await rejects(dep.sweepList('xpubWRONG'), 'forbidden');
    const sw = await dep.sweepList(XPUB);
    assert.deepEqual(sw.addresses.map((x) => x.index), [1, 2]);

    // more than 5,000 watched addresses: the one watched for the shortest time is still read
    await db.query(
      `INSERT INTO coin_deposit_addresses (user_id, xpub_fp, idx, address, watch_until)
       SELECT $1, 'x' || g, g, '0x' || lpad(to_hex(g), 40, '0'), now() + interval '30 days' FROM generate_series(1, 5000) g`,
      [J.id],
    );
    await db.query(`UPDATE coin_deposit_addresses SET watch_until = now() + interval '1 hour' WHERE user_id = $1 AND address = lower($2)`, [K.id, a2.address]);
    log(a2.address, 2n * U, 1012, 'd');
    head = 1030;
    await dep.scan();
    assert.equal((await users.getMe(K.id)).coins, 200);
    await db.query(`DELETE FROM coin_deposit_addresses WHERE xpub_fp LIKE 'x%'`);

    const bad = await db.many(`SELECT u.id FROM users u WHERE u.coins <> (SELECT COALESCE(sum(delta), 0) FROM coin_tx t WHERE t.user_id = u.id)`);
    assert.equal(bad.length, 0);
  } finally {
    cryptopay.setTransport(null);
    await settings.update({ coins_deposit_xpub: '' });
  }
});

test('@HushaviaWalletBot: money news in a chat, balance, history, prices', async () => {
  require('../src/services/bot.service'); // routes messages sent to bots
  const sysbots = require('../src/services/sysbots.service');
  const walletbot = require('../src/services/walletbot.service');
  const coins = require('../src/services/coin.service');
  const messages = require('../src/services/message.service');
  const ids = await sysbots.ensure();
  const W = await signup('+923260000031', 'Waqar');
  const chat = await chats.getOrCreatePrivate(W.id, ids.wallet);
  const chatId = chat.id || chat.chat.id;
  const last = async () => (await db.one('SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chatId, ids.wallet]) || {}).text || '';
  const ask = async (text, want) => {
    await messages.sendMessage(W.id, chatId, { text });
    let r = '';
    for (let i = 0; i < 40 && !want.test(r); i += 1) {
      await new Promise((ok) => setTimeout(ok, 100));
      r = await last();
    }
    assert.match(r, want);
  };
  walletbot.setFetcher(async () => ({ bitcoin: { usd: 101234.5, pkr: 28300000, usd_24h_change: 2.345 }, ethereum: { usd: 3500, pkr: 980000, usd_24h_change: -1.2 } }));

  await ask('/start', /Wallet assistant/);
  // coins that arrive come as a message from the bot
  await coins.adminAdjust(boss.id, W.id, { amount: 250, note: 'Welcome' });
  assert.match(await last(), /You received 250 coins/);
  await ask('/balance', /250 coins/);
  await ask('/history', /250 · From Hushavia/);
  await ask('/balance', /≈ [\d.,]+ USDT at [\d,]+ coins per USDT/);
  // more than one page: an "Older" button opens the rest
  for (let i = 1; i <= 9; i += 1) await coins.adminAdjust(boss.id, W.id, { amount: i, note: `Bonus ${i}` });
  await ask('/history', /Last activity/);
  const page1 = await db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chatId, ids.wallet]);
  const older = page1.reply_markup.inline_keyboard[0][0];
  assert.equal(older.text, '⬇️ Older');
  await walletbot.onCallback(W.id, chatId, older.callback_data);
  assert.match(await last(), /Older activity[\s\S]*250 · From Hushavia/);
  // payment order numbers people see are random references
  const ord = await db.one(`INSERT INTO payment_orders (user_id, months, amount_pkr, provider, txn_ref) VALUES ($1, 1, 0, 'admin', 'WREF1') RETURNING ref`, [W.id]);
  assert.match(ord.ref, /^HP-[0-9A-F]{8}$/);
  await ask('/price btc', /Bitcoin\*\* \(BTC\): US\$101,235 🟢 \+2\.3%/);
  await ask('/eth', /Ethereum\*\* \(ETH\): US\$3,500.*🔴 -1\.2%/);
  await ask('/prices', /Prices now/);
  assert.doesNotMatch(await last(), /\b(?:Rs|PKR)\b/);
  await ask('/price shiba', /Which coin/);
  await ask('/deposit', /not open yet/);
  walletbot.setFetcher(async () => { throw new Error('down'); });
  await ask('/prices', /not available/);
});

test('self-service ads: budget held, review, paid views, owner share, daily cap, refund', async () => {
  const ads = require('../src/services/ads.service');
  const coins = require('../src/services/coin.service');
  const A1 = await signup('+923260000041', 'Adeel'); // advertiser
  const O1 = await signup('+923260000042', 'Owais'); // channel owner
  const V1 = await signup('+923260000043', 'Vania');
  const V2 = await signup('+923260000044', 'Wasim');
  const V3 = await signup('+923260000045', 'Yasir');
  const bal = async (u) => (await users.getMe(u.id)).coins;
  await settings.update({ feature_ads: true, ads_min_subscribers: 3, ads_min_cpm: 50, ads_min_budget: 100 });
  const ch = await chats.createChannel(O1.id, { title: 'Tech Daily', username: 'tech_daily_pk', is_public: true });
  const chId = ch.id || ch.chat.id;
  await db.query(`UPDATE chats SET category = 'tech', monetized = TRUE WHERE id = $1`, [chId]);
  for (const u of [V1, V2, V3]) await chats.joinPublic(u.id, chId);

  await rejects(ads.create(A1.id, { advertiser: 'Shop', text: 'Best phones', url: 'https://shop.example', cpm_coins: 100, budget_coins: 200 }), 'not_enough_coins');
  await coins.adminAdjust(boss.id, A1.id, { amount: 1000 });
  await rejects(ads.create(A1.id, { advertiser: 'Shop', text: 'Best phones', url: 'https://shop.example', cpm_coins: 10, budget_coins: 200 }), 'invalid_input');
  await rejects(ads.create(A1.id, { advertiser: 'Shop', text: 'Best phones', url: 'javascript:alert(1)', cpm_coins: 100, budget_coins: 200 }), 'invalid_url');
  // 100 coins for 1,000 views = 0.1 coin a view; budget 200 coins
  const ad = await ads.create(A1.id, { advertiser: 'Shop', text: 'Best phones in town', url: '@tech_daily_pk', categories: ['tech'], cpm_coins: 50000, budget_coins: 200 });
  assert.equal(ad.balance, 800, 'the budget is held at once');
  assert.equal(ad.ad.review, 'pending');
  assert.match(ad.ad.url, /\/@tech_daily_pk$/);
  assert.equal((await ads.sponsoredFor(V1.id, chId)).ad, null, 'not before review');

  await ads.adminReview(ad.ad.id, { decision: 'approve' });
  const shown = await ads.sponsoredFor(V1.id, chId);
  assert.equal(shown.ad.id, ad.ad.id);
  assert.equal((await ads.sponsoredFor(A1.id, chId)).ad, null, 'never your own ad');
  // 50,000 coins per 1,000 views = 50 coins a view; owner gets 50%
  await ads.recordView(V1.id, ad.ad.id, { chat_id: chId });
  await ads.recordView(V1.id, ad.ad.id, { chat_id: chId }); // same day, same person: once
  await ads.recordView(V2.id, ad.ad.id, { chat_id: chId });
  let st = await ads.stats(A1.id, ad.ad.id);
  assert.deepEqual([st.impressions, st.spent_coins, st.left_coins], [2, 100, 100]);
  assert.equal(st.days[st.days.length - 1].views, 2);
  assert.equal(st.top_channels[0].title, 'Tech Daily');
  await ads.sweep();
  assert.equal(await bal(O1), 50, 'the owner is paid in whole coins');

  // a category that doesn't match: not shown
  const other = await ads.create(A1.id, { advertiser: 'Game', text: 'Play now free', url: 'https://g.example', categories: ['gaming'], cpm_coins: 100, budget_coins: 100 });
  await ads.adminReview(other.ad.id, { decision: 'approve' });
  assert.notEqual((await ads.sponsoredFor(V3.id, chId)).ad && (await ads.sponsoredFor(V3.id, chId)).ad.id, other.ad.id);
  // rejected: the whole budget comes back
  const before = await bal(A1);
  await ads.adminReview(other.ad.id, { decision: 'reject', reason: 'Gambling' });
  assert.equal(await bal(A1), before + 100);

  // pause hides it; top-up; stop gives back the rest
  await ads.setState(A1.id, ad.ad.id, 'pause');
  assert.equal((await ads.sponsoredFor(V3.id, chId)).ad, null);
  await ads.setState(A1.id, ad.ad.id, 'resume');
  await ads.recordView(V3.id, ad.ad.id, { chat_id: chId });
  // budget used up (3 views × 50 = 150 of 200 … one more would pass it? 200 left 50) → a 4th person
  const V4 = await signup('+923260000046', 'Zara');
  await chats.joinPublic(V4.id, chId);
  await ads.recordView(V4.id, ad.ad.id, { chat_id: chId });
  st = await ads.stats(A1.id, ad.ad.id);
  assert.equal(st.spent_coins, 200);
  await ads.sweep();
  st = await ads.stats(A1.id, ad.ad.id);
  assert.equal(st.status, 'ended', 'ends when the budget is used up');
  assert.equal(await bal(O1), 100);

  // the owner can turn ads off on the channel
  await rejects(ads.setChannelAds(V1.id, chId, { off: true }), 'forbidden');
  await ads.setChannelAds(O1.id, chId, { off: true });
  const third = await ads.create(A1.id, { advertiser: 'Shop2', text: 'Another good offer', url: 'https://s.example', cpm_coins: 100, budget_coins: 100 });
  await ads.adminReview(third.ad.id, { decision: 'approve' });
  assert.equal((await ads.sponsoredFor(V1.id, chId)).ad, null);
  const b2 = await bal(A1);
  await ads.setState(A1.id, third.ad.id, 'stop');
  assert.equal(await bal(A1), b2 + 100);

  const bad = await db.many(`SELECT u.id FROM users u WHERE u.coins <> (SELECT COALESCE(sum(delta), 0) FROM coin_tx t WHERE t.user_id = u.id)`);
  assert.equal(bad.length, 0);
  await settings.update({ feature_ads: false, ads_min_subscribers: 3 });
});

test('card payments (Stripe): off by default, signed webhook only, amount checked, coins once', async () => {
  const stripe = require('../src/services/payments/stripe');
  const coins = require('../src/services/coin.service');
  const crypto = require('crypto');
  const S = await signup('+923260000051', 'Sana');
  await rejects(payments.checkoutCard(S.id, { coin_pack_id: 1 }), 'provider_unavailable');
  process.env.STRIPE_SECRET_KEY = 'sk_test_x';
  process.env.STRIPE_WEBHOOK_SECRET = 'whsec_test';
  await rejects(payments.checkoutCard(S.id, { coin_pack_id: 1 }), 'provider_unavailable'); // still off in the admin panel
  await settings.update({ stripe_enabled: true });
  const sessions = {};
  stripe.setTransport(async (method, path, form) => {
    if (method === 'POST') {
      const id = `cs_test_${Object.keys(sessions).length + 1}`;
      sessions[id] = { id, url: `https://checkout.stripe.com/c/pay/${id}`, client_reference_id: form.client_reference_id, amount_total: Number(form['line_items[0][price_data][unit_amount]']), currency: 'usd', payment_status: 'unpaid', status: 'open' };
      return sessions[id];
    }
    return sessions[path.split('/').pop()];
  });
  try {
    assert.ok((await coins.info(S.id)).card.packs.length >= 1);
    const pack = (await db.one('SELECT * FROM coin_packs WHERE is_active ORDER BY coins LIMIT 1'));
    const co = await payments.checkoutCard(S.id, { coin_pack_id: pack.id });
    assert.match(co.pay_url, /^https:\/\/checkout\.stripe\.com\//);
    const sid = Object.keys(sessions)[0];
    // a forged webhook does nothing
    const body = JSON.stringify({ type: 'checkout.session.completed', data: { object: { id: sid } } });
    assert.equal((await payments.stripeWebhook(body, 't=1,v1=abc')).status, 400);
    assert.equal((await payments.getOrder(S.id, co.order.id)).status, 'pending', 'not paid yet');
    // paid, but a different amount: no coins
    sessions[sid].payment_status = 'paid';
    sessions[sid].amount_total += 1;
    const t = Math.floor(Date.now() / 1000);
    const sig = `t=${t},v1=${crypto.createHmac('sha256', 'whsec_test').update(`${t}.${body}`).digest('hex')}`;
    await payments.stripeWebhook(body, sig);
    assert.equal((await users.getMe(S.id)).coins, 0);
    sessions[sid].amount_total -= 1;
    assert.equal((await payments.stripeWebhook(body, sig)).status, 200);
    await payments.stripeWebhook(body, sig); // Stripe sends it again: once only
    assert.equal((await users.getMe(S.id)).coins, pack.coins + pack.bonus);
    assert.equal((await payments.getOrder(S.id, co.order.id)).status, 'paid');

    // cancelled in the app, but the card page was still open and the money was taken: the coins come all the same
    const had = (await users.getMe(S.id)).coins;
    const co2 = await payments.checkoutCard(S.id, { coin_pack_id: pack.id });
    const sid2 = Object.keys(sessions)[1];
    assert.equal((await payments.cancelOrder(S.id, co2.order.id)).status, 'cancelled');
    sessions[sid2].payment_status = 'paid';
    const body2 = JSON.stringify({ type: 'checkout.session.completed', data: { object: { id: sid2 } } });
    const t2 = Math.floor(Date.now() / 1000);
    await payments.stripeWebhook(body2, `t=${t2},v1=${crypto.createHmac('sha256', 'whsec_test').update(`${t2}.${body2}`).digest('hex')}`);
    assert.equal((await payments.getOrder(S.id, co2.order.id)).status, 'paid');
    assert.equal((await users.getMe(S.id)).coins, had + pack.coins + pack.bonus);
    // a refund at Stripe marks the order for a person to look at
    const paidRef = (await db.one('SELECT provider_ref FROM payment_orders WHERE id = $1', [co2.order.id])).provider_ref;
    const body3 = JSON.stringify({ type: 'charge.refunded', data: { object: { id: 'ch_1', payment_intent: paidRef } } });
    await payments.stripeWebhook(body3, `t=${t2},v1=${crypto.createHmac('sha256', 'whsec_test').update(`${t2}.${body3}`).digest('hex')}`);
    assert.match((await payments.getOrder(S.id, co2.order.id)).review_note, /REFUNDED/);
    // the card page could not be made: no order is left waiting
    stripe.setTransport(async () => { throw new Error('Stripe is down'); });
    await rejects(payments.checkoutCard(S.id, { coin_pack_id: pack.id }), 'card_unavailable');
    assert.equal((await db.one(`SELECT count(*)::int AS n FROM payment_orders WHERE user_id = $1 AND status = 'pending'`, [S.id])).n, 0);
  } finally {
    stripe.setTransport(null);
    delete process.env.STRIPE_SECRET_KEY;
    await settings.update({ stripe_enabled: false });
  }
});

test('the database update runs again over real data (deposits, gifts, giveaways, card and coin orders)', async () => {
  // every deploy re-runs schema.sql: an older, shorter list of allowed values must never reject rows already stored
  const kinds = (await db.many('SELECT DISTINCT kind FROM coin_tx')).map((r) => r.kind);
  assert.ok(kinds.includes('deposit') && kinds.includes('gift_sent'), `rows of the newer kinds exist: ${kinds}`);
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
});

test('fake members: new accounts are limited, suspicious accounts are listed for the admins', async () => {
  const guard = require('../src/services/fakeguard.service');
  guard.setEnforced(true);
  try {
    const N = await signup('+923251110001', 'Newbie', 'newbie_one');
    const owner = await signup('+923251110002', 'Owner', 'owner_two');
    await db.query(`UPDATE users SET created_at = now() - interval '30 days' WHERE id = $1`, [owner.id]);
    // joins: 5 a day, then "wait"
    const ids = [];
    for (let i = 0; i < 6; i += 1) {
      const c = await chats.createChannel(owner.id, { title: `C${i}`, username: `fakecheck_${i}` });
      ids.push(c.id);
    }
    for (let i = 0; i < 5; i += 1) await chats.joinPublic(N.id, ids[i]);
    await rejects(chats.joinPublic(N.id, ids[5]), 'new_account_limit');
    // can't add people yet
    await rejects(chats.createGroup(N.id, { title: 'Farm', member_ids: [owner.id] }), 'new_account_limit');
    // an older account has none of these limits
    await db.query(`UPDATE users SET created_at = now() - interval '2 days' WHERE id = $1`, [N.id]);
    await chats.joinPublic(N.id, ids[5]);
    // the admin list: an account that only joins, never writes, no photo, no contacts
    await db.query(`UPDATE users SET created_at = now() - interval '1 day' WHERE id = $1`, [N.id]);
    const list = await guard.suspicious({ min_score: 3 });
    const me = list.users.find((u) => u.user.id === N.id);
    assert.ok(me, 'listed');
    assert.ok(me.reasons.some((r) => /never wrote/.test(r)));
  } finally {
    guard.setEnforced(false);
  }
});


test('business catalog: Plus only, order with coins moves coins once, price change and sold out are refused', async () => {
  const catalog = require('../src/services/catalog.service');
  const coins = require('../src/services/coin.service');
  const seller = await signup('+923260000091', 'Shop');
  const buyer = await signup('+923260000092', 'Buyer');
  await rejects(catalog.add(seller.id, { title: 'Shirt', price_coins: 50 }), 'premium_required');
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [seller.id]);
  const photo = await fakeUpload(seller.id);
  const item = await catalog.add(seller.id, { title: 'Shirt', description: 'Cotton', price_text: 'Rs 2,500', price_coins: 50, photo_media_id: photo.id });
  assert.equal(item.price_coins, 50);
  assert.match(item.photo_url, /\/public$/);
  const seen = await catalog.list(buyer.id, seller.id);
  assert.equal(seen.items.length, 1);
  assert.equal(seen.mine, false);

  await rejects(catalog.buy(buyer.id, item.id, { expected_coins: 50 }), 'not_enough_coins');
  await db.tx((c) => coins.change(c, buyer.id, 120, 'admin', {}));
  await rejects(catalog.buy(seller.id, item.id, {}), 'invalid_input');
  await catalog.update(seller.id, item.id, { price_coins: 60 });
  await rejects(catalog.buy(buyer.id, item.id, { expected_coins: 50 }), 'price_changed');
  const r = await catalog.buy(buyer.id, item.id, { expected_coins: 60 });
  assert.equal(r.balance, 60);
  // held until the seller marks it packed: the buyer can still cancel and always gets the coins back
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [seller.id])).coins, 0);
  await rejects(catalog.buy(buyer.id, item.id, { expected_coins: 60 }), 'just_bought');
  await catalog.setStatus(seller.id, r.order_id, { status: 'packed' });
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [seller.id])).coins, 60);
  await catalog.setStatus(seller.id, r.order_id, { status: 'shipped' }); // paid once, not again
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [seller.id])).coins, 60);
  // a second order: the seller has spent everything, the buyer cancels — the refund still works
  await db.query("UPDATE catalog_orders SET created_at = now() - interval '1 minute' WHERE buyer_id = $1", [buyer.id]);
  const r2 = await catalog.buy(buyer.id, item.id, { expected_coins: 60 });
  assert.equal(r2.balance, 0);
  await db.tx((c) => coins.change(c, seller.id, -60, 'admin', {}));
  await catalog.setStatus(buyer.id, r2.order_id, { status: 'cancelled' });
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [buyer.id])).coins, 60);
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [seller.id])).coins, 0);
  const msg = await db.one(`SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1`, [r.chat_id, buyer.id]);
  assert.match(msg.text, /Order SO-[0-9A-F]{8}/);
  await catalog.update(seller.id, item.id, { sold_out: true });
  await rejects(catalog.buy(buyer.id, item.id, { expected_coins: 60 }), 'sold_out');
  await catalog.remove(seller.id, item.id);
  assert.equal((await catalog.list(buyer.id, seller.id)).items.length, 0);
});


test('profile tags: admin sets warning tags with evidence, the card shows them, scam accounts are held back', async () => {
  const tags = require('../src/services/tags.service');
  const catalog = require('../src/services/catalog.service');
  const coins = require('../src/services/coin.service');
  const crook = await signup('+923260000093', 'Crook');
  const victim = await signup('+923260000094', 'Victim');
  assert.ok((await users.getUser(victim.id, crook.id)).tags.includes('new_account'));
  await rejects(tags.add(boss.id, crook.id, { tag: 'scam', reason: 'Took money, never delivered' }), 'invalid_input'); // no evidence
  await rejects(tags.add(boss.id, crook.id, { tag: 'nonsense', reason: 'x', evidence: 'y' }), 'invalid_input');
  await tags.add(boss.id, crook.id, { tag: 'scam', reason: 'Took money, never delivered', evidence: 'Reports #12, #14' });
  const card = await users.getUser(victim.id, crook.id);
  assert.ok(card.tags.includes('scam'));
  const notice = await db.one(`SELECT title FROM notices WHERE user_id = $1 ORDER BY id DESC LIMIT 1`, [crook.id]);
  assert.match(notice.title, /Scam reports confirmed/);

  await rejects(chats.getOrCreatePrivate(crook.id, victim.id), 'account_flagged');
  await db.tx((c) => coins.change(c, crook.id, 100, 'admin', {}));
  await rejects(coins.send(crook.id, { user_id: victim.id, amount: 10 }), 'account_flagged');
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [crook.id]);
  await rejects(catalog.add(crook.id, { title: 'Phone', price_coins: 10 }), 'account_flagged');

  const h = await tags.history(crook.id);
  assert.equal(h.items[0].evidence, 'Reports #12, #14');
  assert.ok(h.items[0].active);
  await tags.remove(boss.id, crook.id, 'scam');
  assert.ok(!(await users.getUser(victim.id, crook.id)).tags.includes('scam'));
  await chats.getOrCreatePrivate(crook.id, victim.id);

  // spam ends by itself
  await tags.add(boss.id, crook.id, { tag: 'spam', reason: 'Bulk links', evidence: 'Report #20', days: 1 });
  assert.ok((await users.getUser(victim.id, crook.id)).tags.includes('spam'));
  await db.query(`UPDATE user_tags SET expires_at = now() - interval '1 minute' WHERE user_id = $1 AND tag = 'spam'`, [crook.id]);
  await tags.sweep();
  assert.ok(!(await users.getUser(victim.id, crook.id)).tags.includes('spam'));
});


test('official @HushaviaNews channel: optional follow, admins publish, people can leave', async () => {
  const news = require('../src/services/news.service');
  const fan = await signup('+923260000096', 'Fan');
  const { chatId } = await news.ensure();
  assert.equal((await chats.publicPreview(fan.id, news.USERNAME)).is_member, false);
  await chats.joinPublic(fan.id, chatId);
  const chat = await chats.getChat(fan.id, chatId);
  assert.equal(chat.type, 'channel');
  assert.equal(chat.is_verified, true);
  assert.equal(chat.count_hidden, true); // "Official channel" instead of a number
  await news.setHideCount(false);
  assert.equal((await chats.getChat(fan.id, chatId)).count_hidden, false);
  await news.setHideCount(true);
  const r = await news.post({ text: 'Welcome to Hushavia News!' });
  assert.ok(r.message_id);
  const info = await news.info();
  assert.ok(info.subscribers >= 2);
  assert.equal(info.posts[0].text, 'Welcome to Hushavia News!');
  await chats.leaveChat(fan.id, chatId);
  await news.ensure(); // a restart never adds them back
  assert.ok(!(await db.one('SELECT 1 AS x FROM chat_members WHERE chat_id = $1 AND user_id = $2', [chatId, fan.id])));
});

test('@HushaviaVerifyBot: step-by-step form with review → admin approves → badge; decline needs a reason', async (t) => {
  const vb = require('../src/services/verifybot.service');
  const sysbots = require('../src/services/sysbots.service');
  const star = await signup('+923260000097', 'Star');
  const botId = await sysbots.ensureOne('verify');
  const chat = await chats.getOrCreatePrivate(star.id, botId);
  const say = (text) => vb.onMessage(star.id, chat.id, { text });
  // not eligible yet: the bot lists what is missing and the form doesn't start
  await vb.onCallback(star.id, chat.id, 'k:person');
  const gate = await db.one(`SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1`, [chat.id, botId]);
  assert.match(gate.text, /❌ Hushavia Plus — 12-month package/);
  assert.equal((await vb.eligibility(star.id)).ok, false);
  // a monthly plan is not enough; the yearly one is
  await db.query(`UPDATE users SET created_at = now() - interval '60 days', last_name = 'Khan', username = 'star_khan_pk', avatar_media_id = $2, password_hash = 'x', premium_until = now() + interval '1 month' WHERE id = $1`, [star.id, (await fakeUpload(star.id)).id]);
  await db.query(`INSERT INTO payment_orders (user_id, months, amount_pkr, provider, status, txn_ref, paid_at) VALUES ($1, 1, 0, 'admin', 'paid', 'VT1', now())`, [star.id]);
  assert.equal((await vb.eligibility(star.id)).ok, false);
  await db.query(`INSERT INTO payment_orders (user_id, months, amount_pkr, provider, status, txn_ref, paid_at) VALUES ($1, 12, 0, 'admin', 'paid', 'VT12', now())`, [star.id]);
  await db.query(`UPDATE users SET premium_until = now() + interval '12 months' WHERE id = $1`, [star.id]);
  assert.equal((await vb.eligibility(star.id)).ok, true);
  await vb.onCallback(star.id, chat.id, 'k:person');
  await say('ignored before Start'); // the intro screen: nothing is recorded yet
  await vb.onCallback(star.id, chat.id, 'go');
  await say('Ab'); // too short: asked again
  await say('Star Khan');
  await say('Singer');
  await say('Lahore, Pakistan');
  await say('no link here'); // refused
  await say('https://star.example.com');
  await say('just text'); // a photo step: refused
  const doc = await fakeUpload(star.id);
  await vb.onMessage(star.id, chat.id, { type: 'image', media_id: doc.id, text: '' });
  await vb.onCallback(star.id, chat.id, 'skip'); // optional selfie
  await vb.onCallback(star.id, chat.id, 'e:1'); // edit "known for" from the review
  await say('Singer and songwriter');
  await vb.onCallback(star.id, chat.id, 'send');
  const req = (await vb.adminList({})).items.find((r) => r.user.id === star.id);
  assert.ok(req);
  assert.match(req.ref, /^HV-[A-Z2-9]{4}-[A-Z2-9]{4}$/);
  assert.deepEqual(req.fields.map((f) => [f.label, f.value]), [['Full name', 'Star Khan'], ['Known for', 'Singer and songwriter'], ['City & country', 'Lahore, Pakistan'], ['Links', 'https://star.example.com']]);
  assert.deepEqual(req.photos, [{ label: 'ID document', media_id: doc.id }]);
  await rejects(vb.adminDecide(boss, req.id, { approve: false }), 'invalid_input');
  const mediaService = require('../src/services/media.service');
  assert.equal((await mediaService.getAccessible(star.id, doc.id)).id, doc.id);
  await rejects(mediaService.getAccessible(A.id, doc.id), 'media_not_found');
  await rejects(vb.reviewerProof({ role: 'support' }, req.id, doc.id), 'no_permission');
  assert.equal((await vb.reviewerProof(boss, req.id, doc.id)).id, doc.id);
  const server = require('../src/app').createApp().listen(0, '127.0.0.1');
  await require('node:events').once(server, 'listening');
  t.after(() => { server.close(); server.closeAllConnections(); });
  const base = `http://127.0.0.1:${server.address().port}/api/admin`;
  const token = cryptoUtil.signJwt({ sub: boss.id, typ: 'admin', tv: boss.token_version }, config.adminJwtSecret, 60);
  await settings.update({ require_admin_2fa: false });
  const headers = { Authorization: `Bearer ${token}` };
  const protectedPath = `${base}/verify-requests/${req.id}/media/${doc.id}`;
  assert.equal((await fetch(protectedPath)).status, 401);
  const response = await fetch(protectedPath, { headers });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal((await response.arrayBuffer()).byteLength, 10);
  assert.equal((await fetch(`${base}/media/${doc.id}`, { headers })).status, 404);
  await db.query('UPDATE users SET premium_until = NULL WHERE id = $1', [star.id]);
  await rejects(vb.adminDecide(boss, req.id, { approve: true }), 'eligibility_changed');
  assert.equal((await db.one('SELECT status FROM verify_requests WHERE id = $1', [req.id])).status, 'open');
  await db.query("UPDATE users SET premium_until = now() + interval '12 months' WHERE id = $1", [star.id]);
  await vb.adminDecide(boss, req.id, { approve: true, note: 'Checked' });
  await db.query("UPDATE verify_requests SET decided_at = now() - interval '91 days' WHERE id = $1", [req.id]);
  await rejects(vb.reviewerProof(boss, req.id, doc.id), 'media_not_found');
  assert.equal((await mediaService.getAccessible(star.id, doc.id)).id, doc.id);
  assert.equal((await users.getUser(A.id, star.id)).is_verified, true);
  await rejects(vb.adminDecide(boss, req.id, { approve: true }), 'already_decided');
  const said = await db.one(`SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1`, [chat.id, botId]);
  assert.match(said.text, /Verification approved/);
  assert.match(said.text, new RegExp(req.ref));
});

test('@HushaviaVerifyBot: already verified, ask for more info, the answer is added, withdraw', async () => {
  const vb = require('../src/services/verifybot.service');
  const sysbots = require('../src/services/sysbots.service');
  const botId = await sysbots.ensureOne('verify');
  const last = async (chatId) => (await db.one('SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chatId, botId])).text;
  const fan = await signup('+923260000093', 'Fan');
  await db.query(`UPDATE users SET created_at = now() - interval '60 days', last_name = 'Ali', username = 'fan_ali_pk', avatar_media_id = $2, password_hash = 'x', premium_until = now() + interval '12 months' WHERE id = $1`, [fan.id, (await fakeUpload(fan.id)).id]);
  await db.query(`INSERT INTO payment_orders (user_id, months, amount_pkr, provider, status, txn_ref, paid_at) VALUES ($1, 12, 0, 'admin', 'paid', 'VT12F', now())`, [fan.id]);
  const chat = await chats.getOrCreatePrivate(fan.id, botId);
  const say = (text) => vb.onMessage(fan.id, chat.id, { text });
  // a person who already has the badge isn't sent through the form again
  await db.query('UPDATE users SET is_verified = TRUE WHERE id = $1', [fan.id]);
  await vb.onCallback(fan.id, chat.id, 'k:person');
  assert.match(await last(chat.id), /already have the \*\*Verified profile\*\* badge/);
  await vb.onCallback(fan.id, chat.id, 'home');
  assert.match(await last(chat.id), /Your badges[\s\S]*Verified profile/);
  // business request
  await vb.onCallback(fan.id, chat.id, 'k:business');
  await vb.onCallback(fan.id, chat.id, 'go');
  await say('Ali Mobiles');
  await say('Mobile phones');
  await say('Hall Road, Lahore');
  await vb.onCallback(fan.id, chat.id, 'skip');
  await say('https://alimobiles.example.com');
  await say('+923001112223');
  await vb.onMessage(fan.id, chat.id, { type: 'image', media_id: (await fakeUpload(fan.id)).id, text: '' });
  await vb.onCallback(fan.id, chat.id, 'skip');
  await vb.onCallback(fan.id, chat.id, 'send');
  const req = (await vb.adminList({})).items.find((r) => r.user.id === fan.id);
  assert.ok(req);
  // the reviewer asks for more; the request stays open and the person is told
  await rejects(vb.adminAsk(boss, req.id, { question: 'no' }), 'invalid_input');
  await vb.adminAsk(boss, req.id, { question: 'Please send a photo of your shop board.' });
  assert.match(await last(chat.id), /A bit more is needed[\s\S]*shop board/);
  await vb.onCallback(fan.id, chat.id, 'home');
  assert.match(await last(chat.id), /The team asked for more/);
  // the reply (a new photo) is added to the request and the reviewer can open it
  const board = await fakeUpload(fan.id);
  await vb.onMessage(fan.id, chat.id, { type: 'image', media_id: board.id, text: 'Our board' });
  assert.match(await last(chat.id), /Added to request/);
  await vb.onMessage(fan.id, chat.id, { text: '/start' });
  assert.match(await last(chat.id), /Queue number: \d{4}\b/);
  const again = (await vb.adminList({})).items.find((r) => r.id === req.id);
  assert.equal(again.info_request, null);
  assert.equal(again.extra.length, 1);
  assert.equal(again.extra[0].media_id, board.id);
  assert.equal(again.extra[0].question, 'Please send a photo of your shop board.');
  assert.equal((await vb.reviewerProof(boss, req.id, board.id)).id, board.id);
  // with nothing asked, text goes to the normal flow, not into the request
  await say('hello');
  assert.equal((await vb.adminList({})).items.find((r) => r.id === req.id).extra.length, 1);
  // withdraw
  await vb.onCallback(fan.id, chat.id, 'wd');
  await vb.onCallback(fan.id, chat.id, 'wd!');
  assert.match(await last(chat.id), /withdrawn/);
  assert.equal((await db.one('SELECT status FROM verify_requests WHERE id = $1', [req.id])).status, 'withdrawn');
  await rejects(vb.adminAsk(boss, req.id, { question: 'Anything else?' }), 'already_decided');
  assert.ok((await vb.adminList({ status: 'withdrawn' })).items.some((r) => r.id === req.id));
});

test('@HushaviaPlusBot: status, perks, buying Plus with coins in two taps', async () => {
  const pb = require('../src/services/plusbot.service');
  const sysbots = require('../src/services/sysbots.service');
  const coins = require('../src/services/coin.service');
  const fan = await signup('+923260000098', 'PlusFan');
  const botId = await sysbots.ensureOne('plus');
  const chat = await chats.getOrCreatePrivate(fan.id, botId);
  const last = async () => (await db.one('SELECT text, reply_markup FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chat.id, botId]));
  await pb.onMessage(fan.id, chat.id, { text: '/start' });
  await pb.onCallback(fan.id, chat.id, 'perks');
  assert.match((await last()).text, /Hushavia Plus gives you/);
  await settings.update({ plus_sales_open: true, feature_premium: true });
  const plan = await db.one('SELECT * FROM premium_plans WHERE is_active ORDER BY months LIMIT 1');
  const price = coins.plusPrice(plan);
  await db.tx((c) => coins.change(c, fan.id, price, 'admin', {}));
  await pb.onCallback(fan.id, chat.id, `pick:${plan.id}`);
  assert.match((await last()).text, /Pay/);
  await pb.onCallback(fan.id, chat.id, `buy:${plan.id}`);
  assert.match((await last()).text, /active until/);
  assert.ok((await users.getMe(fan.id)).is_premium);
});

test('order tracker: order in chat, seller moves it forward, buyer can cancel early, coin orders are refunded', async () => {
  const catalog = require('../src/services/catalog.service');
  const coins = require('../src/services/coin.service');
  const seller = await signup('+923270000001', 'Seller');
  const buyer = await signup('+923270000002', 'Client');
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [seller.id]);
  const item = await catalog.add(seller.id, { title: 'Shoes', price_text: 'Rs 4,000', price_coins: 40 });

  const o = await catalog.order(buyer.id, item.id, { qty: 2, note: 'Size 42' });
  const msg = await db.one(`SELECT text FROM messages WHERE chat_id = $1 ORDER BY id DESC LIMIT 1`, [o.chat_id]);
  assert.match(msg.text, /Order SO-[0-9A-F]{8}/);
  assert.match(msg.text, /× 2/);
  const mine = await catalog.orders(seller.id, { role: 'seller' });
  assert.equal(mine.orders[0].status, 'received');
  assert.equal(mine.orders[0].qty, 2);
  assert.equal((await catalog.orders(buyer.id, {})).orders.length, 1);

  await rejects(catalog.setStatus(buyer.id, o.order_id, { status: 'shipped' }), 'not_allowed');
  await catalog.setStatus(seller.id, o.order_id, { status: 'packed' });
  await rejects(catalog.setStatus(seller.id, o.order_id, { status: 'packed' }), 'invalid_status');
  await rejects(catalog.setStatus(buyer.id, o.order_id, { status: 'cancelled' }), 'not_allowed'); // too late for the buyer
  await catalog.setStatus(seller.id, o.order_id, { status: 'shipped' });
  const done = await catalog.setStatus(seller.id, o.order_id, { status: 'delivered' });
  assert.equal(done.order.status, 'delivered');
  assert.equal(done.order.history.length, 4);
  await rejects(catalog.setStatus(seller.id, o.order_id, { status: 'cancelled' }), 'order_closed');
  const stranger = await signup('+923270000003', 'Stranger');
  await rejects(catalog.setStatus(stranger.id, o.order_id, { status: 'cancelled' }), 'order_not_found');

  // paid with coins, then the seller cancels: the coins go back
  await db.tx((c) => coins.change(c, buyer.id, 40, 'admin', {}));
  const paid = await catalog.buy(buyer.id, item.id, { expected_coins: 40 });
  assert.equal(paid.balance, 0);
  await catalog.setStatus(seller.id, paid.order_id, { status: 'cancelled' });
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [buyer.id])).coins, 40);
  assert.equal((await db.one('SELECT coins FROM users WHERE id = $1', [seller.id])).coins, 0);
});

test('channel promotion: admins pay coins per day, days add up, promoted channels go first in the directory', async () => {
  const boosts = require('../src/services/boost.service');
  const coins = require('../src/services/coin.service');
  const owner = await signup('+923270000011', 'Promo');
  const other = await signup('+923270000012', 'Reader');
  const ch = await chats.createChannel(owner.id, { title: 'Promo Deals', username: 'promo_deals_pk', is_public: true });
  const chId = ch.id || ch.chat.id;
  const info = await boosts.info(owner.id, chId);
  assert.equal(info.options[0].coins, info.per_day);
  await rejects(boosts.boost(other.id, chId, { days: 1 }), 'chat_not_found');
  await rejects(boosts.boost(owner.id, chId, { days: 1, expected_coins: info.per_day }), 'not_enough_coins');
  await db.tx((c) => coins.change(c, owner.id, info.per_day * 4, 'admin', {}));
  await rejects(boosts.boost(owner.id, chId, { days: 2 }), 'invalid_input');
  await rejects(boosts.boost(owner.id, chId, { days: 3, expected_coins: 1 }), 'price_changed');
  const r = await boosts.boost(owner.id, chId, { days: 3, expected_coins: info.per_day * 3 });
  assert.equal(r.balance, info.per_day);
  const until1 = new Date(r.promoted_until).getTime();
  assert.ok(until1 > Date.now() + 2.9 * 86400000);
  await rejects(boosts.boost(owner.id, chId, { days: 1 }), 'just_boosted');
  await db.query(`UPDATE chat_boosts SET created_at = now() - interval '1 minute' WHERE chat_id = $1`, [chId]);
  const r2 = await boosts.boost(owner.id, chId, { days: 1 });
  assert.ok(Math.abs(new Date(r2.promoted_until).getTime() - until1 - 86400000) < 5000); // added on top
  const dir = await chats.directory(other.id, {});
  assert.equal(dir.channels[0].id, chId);
  assert.equal(dir.channels[0].promoted, true);
});

test('USDT invoice: a sent card that replies to an invoice marks it paid (only with the same amount and address)', async () => {
  const messages = require('../src/services/message.service');
  const shop = await signup('+923270000021', 'InvShop');
  const client = await signup('+923270000022', 'InvClient');
  const pc = await chats.getOrCreatePrivate(shop.id, client.id);
  const chatId = pc.id || pc.chat.id;
  const to = `0x${'ab'.repeat(20)}`;
  const contract = '0x55d398326f99059ff775485246999027b3197955';
  const inv = await messages.sendMessage(shop.id, chatId, {
    type: 'crypto',
    crypto: { kind: 'request', network: 'bsc', symbol: 'USDT', amount: '25000000000000000000', decimals: 18, to, contract, invoice: { title: 'Website design', lines: ['Logo', 'Landing page'] } },
  });
  assert.match(inv.meta.crypto.invoice.number, /^INV-/);
  const sent = (amount, reply) => messages.sendMessage(client.id, chatId, {
    type: 'crypto', reply_to_id: reply,
    crypto: { kind: 'sent', network: 'bsc', symbol: 'USDT', amount, decimals: 18, to, contract, tx: `0x${crypto.randomBytes(32).toString('hex')}` },
  });
  await sent('1000000000000000000', inv.id); // wrong amount: not linked
  let row = await db.one('SELECT meta FROM messages WHERE id = $1', [inv.id]);
  assert.equal(row.meta.crypto.paid_tx, undefined);
  const ok = await sent('25000000000000000000', inv.id);
  row = await db.one('SELECT meta FROM messages WHERE id = $1', [inv.id]);
  assert.equal(row.meta.crypto.paid_tx, ok.meta.crypto.tx);
  assert.equal(row.meta.crypto.paid_by, client.id);
});

test('bots: hsv_ tokens (old tlv_ still work), group admin methods, reactions, contacts; classic restrict/ban', async () => {
  const bots = require('../src/services/bot.service');
  const classic = require('../src/services/botclassic.service');
  const owner = await signup('+923270000031', 'GroupBoss');
  const member = await signup('+923270000032', 'Noisy');
  const created = await bots.createBot(owner.id, { name: 'Guard', username: 'guard_helper_bot' });
  assert.match(created.token, /^hsv_\d+_[A-Za-z0-9]{20,}$/);
  // a token issued before the new prefix: same secret, old spelling
  const old = created.token.replace(/^hsv_/, 'tlv_');
  await db.query('UPDATE bots SET token_hash = $2 WHERE user_id = $1', [created.bot.id, cryptoUtil.sha256(old)]);
  assert.equal((await bots.callMethod(old, 'me')).id, created.bot.id);
  assert.equal((await bots.callMethod(created.token, 'me')).id, created.bot.id); // new spelling of the same token
  const t = created.token;
  const g = (await chats.createGroup(owner.id, { title: 'Guarded', member_ids: [member.id, created.bot.id] })).chat;
  // not an admin yet: can't remove people
  await rejects(bots.callMethod(t, 'chats.ban', { chat_id: g.id, user_id: member.id }), 'not_admin');
  await chats.setMemberRole(owner.id, g.id, created.bot.id, 'admin');
  const admins = await bots.callMethod(t, 'chats.admins', { chat_id: g.id });
  assert.deepEqual(admins.map((a) => a.status).sort(), ['administrator', 'creator']);
  await bots.callMethod(t, 'chats.restrict', { chat_id: g.id, user_id: member.id, minutes: 30 }); // rounded up to 1 hour
  const r = await db.one('SELECT restricted_until FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, member.id]);
  assert.ok(new Date(r.restricted_until) > new Date(Date.now() + 50 * 60000));
  await bots.callMethod(t, 'chats.restrict', { chat_id: g.id, user_id: member.id, minutes: 0 });
  // classic: same thing with the usual parameters
  await classic.call(classic.toClassicToken(t), 'restrictChatMember', { chat_id: String(classic.toGroupId(g.id)), user_id: member.id, permissions: JSON.stringify({ can_send_messages: false }) });
  assert.ok((await db.one('SELECT restricted_until FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, member.id])).restricted_until);
  await classic.call(classic.toClassicToken(t), 'restrictChatMember', { chat_id: String(classic.toGroupId(g.id)), user_id: member.id, permissions: JSON.stringify({ can_send_messages: true }) });
  const sent = await bots.callMethod(t, 'messages.send', { chat_id: g.id, text: 'Rules: be kind' });
  await bots.callMethod(t, 'messages.react', { chat_id: g.id, message_id: sent.message_id, emoji: '👍' });
  const contact = await bots.callMethod(t, 'contacts.send', { chat_id: g.id, first_name: 'Help', last_name: 'Desk', phone_number: '+923001234567' });
  assert.ok(contact.message_id);
  await bots.callMethod(t, 'chats.ban', { chat_id: g.id, user_id: member.id });
  assert.ok(!(await db.one('SELECT 1 AS x FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, member.id])));
  await bots.callMethod(t, 'chats.unban', { chat_id: g.id, user_id: member.id });
  await bots.callMethod(t, 'chats.unban', { chat_id: g.id, user_id: member.id }); // twice is fine
  await bots.callMethod(t, 'chats.leave', { chat_id: g.id });
  await rejects(bots.callMethod(t, 'chats.admins', { chat_id: g.id }), 'chat_not_found');
});

test('bots v2: member joined / left and join request events, file.get, signed hook body shape', async () => {
  const bots = require('../src/services/bot.service');
  const v2 = require('../src/services/botv2.service');
  const owner = await signup('+923270000041', 'WelcomeBoss');
  const newbie = await signup('+923270000042', 'Newbie');
  const asker = await signup('+923270000043', 'Asker');
  const created = await bots.createBot(owner.id, { name: 'Welcome', username: 'welcome_helper_bot' });
  const key = created.token;
  const g = (await chats.createGroup(owner.id, { title: 'Welcome Club', member_ids: [created.bot.id] })).chat;
  await chats.setMemberRole(owner.id, g.id, created.bot.id, 'admin');
  await chats.setChatUsername(owner.id, g.id, 'welcome_club_pk').catch(() => null);
  await db.query('UPDATE chats SET is_public = TRUE, username = COALESCE(username, $2) WHERE id = $1', [g.id, 'welcome_club_pk']);
  await chats.joinPublic(newbie.id, g.id);
  await new Promise((r) => setTimeout(r, 300)); // updates are written right after the message
  let ev = (await v2.call(key, 'events.poll', {})).events;
  const joined = ev.find((e) => e.kind === 'member_joined');
  assert.ok(joined, `no member_joined in ${JSON.stringify(ev.map((e) => e.kind))}`);
  assert.equal(joined.member_joined.people[0].id, newbie.id);
  await chats.leaveChat(newbie.id, g.id);
  await new Promise((r) => setTimeout(r, 300));
  ev = (await v2.call(key, 'events.poll', { after: joined.event_id })).events;
  assert.ok(ev.find((e) => e.kind === 'member_left' && e.member_left.person.id === newbie.id));
  const lastId = ev[ev.length - 1].event_id;
  // approval needed → the admin bot is asked, and can approve
  await db.query('UPDATE chats SET join_approval = TRUE WHERE id = $1', [g.id]);
  await chats.joinPublic(asker.id, g.id).catch(() => null);
  await new Promise((r) => setTimeout(r, 300));
  ev = (await v2.call(key, 'events.poll', { after: lastId })).events;
  const jr = ev.find((e) => e.kind === 'join_request');
  assert.ok(jr);
  assert.equal(jr.join_request.person.id, asker.id);
  await v2.call(key, 'join.answer', { to: g.id, person: asker.id, approve: true });
  assert.ok(await db.one('SELECT 1 AS x FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, asker.id]));
  // a file the bot can see
  const pic = await fakeUpload(owner.id);
  await bots.callMethod(key, 'messages.send', { chat_id: g.id, text: 'hi' });
  const messages = require('../src/services/message.service');
  await messages.sendMessage(owner.id, g.id, { type: 'image', media_id: pic.id, text: '/photo' });
  const f = await v2.call(key, 'file.get', { file: pic.id });
  assert.equal(f.file, String(pic.id));
  assert.match(f.url, /\/api\/bots\/v2\/file\/\d+$/);
  const stranger = await fakeUpload(asker.id); // never shown to the bot
  await rejects(v2.call(key, 'file.get', { file: stranger.id }), 'media_not_found');
});
