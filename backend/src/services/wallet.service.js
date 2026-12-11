'use strict';

/**
 * The server never sees wallet keys. It only keeps the PUBLIC addresses a person chose to share,
 * so friends can pay them from a chat, and checks the shape of "crypto" chat cards.
 */
const crypto = require('crypto');
const db = require('../db');
const settings = require('./settings.service');
const v = require('../utils/validate');
const { badRequest, forbidden, notFound } = require('../utils/errors');

const NETWORKS = ['tron', 'eth', 'bsc', 'polygon', 'arbitrum', 'base', 'avalanche', 'btc', 'ltc', 'doge', 'sol'];
const UTXO = {
  btc: { hrp: 'bc', p2pkh: [0x00], p2sh: [0x05] },
  ltc: { hrp: 'ltc', p2pkh: [0x30], p2sh: [0x32, 0x05] },
  doge: { hrp: null, p2pkh: [0x1e], p2sh: [0x16] },
};
const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';

// Each network's own coin: a card without a token contract always shows this name (a card can't call
// a plain transfer "USDT").
const NATIVE = {
  tron: ['TRX', 6], eth: ['ETH', 18], bsc: ['BNB', 18], polygon: ['POL', 18], arbitrum: ['ETH', 18], base: ['ETH', 18],
  avalanche: ['AVAX', 18], btc: ['BTC', 8], ltc: ['LTC', 8], doge: ['DOGE', 8], sol: ['SOL', 9],
};
// Tokens we know (the same list as the app). Anyone can make a token called "USDT"; only these are the
// real ones, so only these keep their name without a warning.
const KNOWN_TOKENS = {
  tron: { TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t: ['USDT', 6] },
  'tron-test': { TXYZopYRdj2D9XRtbG411XZZ3kM5VkAeBf: ['USDT', 6] }, // Nile test network
  eth: { '0xdac17f958d2ee523a2206206994597c13d831ec7': ['USDT', 6], '0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48': ['USDC', 6] },
  bsc: { '0x55d398326f99059ff775485246999027b3197955': ['USDT', 18], '0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d': ['USDC', 18] },
  polygon: { '0xc2132d05d31c914a87c6611c10748aeb04b58e8f': ['USDT', 6], '0x3c499c542cef5e3811e1192ce70d8cc03d5c3359': ['USDC', 6] },
  arbitrum: { '0xfd086bc7cd5c481dcc9c85ebe478a1c0b69fcbb9': ['USDT', 6], '0xaf88d065e77c8cc2239327c5edb3a432268e5831': ['USDC', 6] },
  base: { '0x833589fcd6edb6e08f4c7c32d4f71b54bda02913': ['USDC', 6] },
  avalanche: { '0x9702230a8ea53601f5cd2dc00fdbc13d4df4a8c7': ['USDT', 6], '0xb97ef9ef8734c71904d8002f8b6bc66dd9c48a6e': ['USDC', 6] },
};

/** [symbol, decimals] of a known token, or null. */
function knownToken(network, contract, testnet = false) {
  const list = KNOWN_TOKENS[testnet ? `${network}-test` : network] || {};
  return list[network === 'tron' ? contract : String(contract).toLowerCase()] || null;
}

function isTron(a) {
  if (typeof a !== 'string' || !/^T[1-9A-HJ-NP-Za-km-z]{33}$/.test(a)) return false;
  let n = 0n;
  for (const ch of a) n = n * 58n + BigInt(B58.indexOf(ch));
  const hex = n.toString(16).padStart(50, '0');
  const b = Buffer.from(hex, 'hex');
  if (b.length !== 25 || b[0] !== 0x41) return false;
  const sum = crypto.createHash('sha256').update(crypto.createHash('sha256').update(b.subarray(0, 21)).digest()).digest().subarray(0, 4);
  return sum.equals(b.subarray(21));
}

const isEvm = (a) => typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a);

const CS = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
function bech32Ok(addr, hrp) {
  if (addr !== addr.toLowerCase() && addr !== addr.toUpperCase()) return false;
  const a = addr.toLowerCase();
  const pos = a.lastIndexOf('1');
  if (pos < 1 || a.slice(0, pos) !== hrp || a.length > 90 || pos + 7 > a.length) return false;
  const data = [];
  for (const ch of a.slice(pos + 1)) {
    const v = CS.indexOf(ch);
    if (v < 0) return false;
    data.push(v);
  }
  const GEN = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  let c = 1;
  for (const x of [...[...hrp].map((h) => h.charCodeAt(0) >> 5), 0, ...[...hrp].map((h) => h.charCodeAt(0) & 31), ...data]) {
    const b = c >>> 25;
    c = ((c & 0x1ffffff) << 5) ^ x;
    for (let i = 0; i < 5; i += 1) if ((b >> i) & 1) c ^= GEN[i];
  }
  c >>>= 0;
  return (data[0] === 0 && c === 1) || (data[0] > 0 && data[0] <= 16 && c === 0x2bc830a3);
}

function base58Version(a) {
  if (typeof a !== 'string' || !/^[1-9A-HJ-NP-Za-km-z]{25,35}$/.test(a)) return null;
  let n = 0n;
  for (const ch of a) n = n * 58n + BigInt(B58.indexOf(ch));
  let hex = n.toString(16);
  if (hex.length % 2) hex = `0${hex}`;
  const zeros = a.match(/^1*/)[0].length;
  const b = Buffer.concat([Buffer.alloc(zeros), Buffer.from(hex, 'hex')]);
  if (b.length !== 25) return null;
  const sum = crypto.createHash('sha256').update(crypto.createHash('sha256').update(b.subarray(0, 21)).digest()).digest().subarray(0, 4);
  return sum.equals(b.subarray(21)) ? b[0] : null;
}

/** A Bitcoin / Litecoin / Dogecoin address of that network. */
function isUtxoAddress(network, a) {
  const c = UTXO[network];
  if (!c || typeof a !== 'string') return false;
  if (c.hrp && a.toLowerCase().startsWith(`${c.hrp}1`)) return bech32Ok(a, c.hrp);
  const ver = base58Version(a);
  return ver !== null && (c.p2pkh.includes(ver) || c.p2sh.includes(ver));
}

/** Plain Base58 of exactly [len] bytes (Solana: 32 = address, 64 = transaction signature). */
function base58Len(a, len) {
  if (typeof a !== 'string' || !/^[1-9A-HJ-NP-Za-km-z]+$/.test(a)) return false;
  let n = 0n;
  for (const ch of a) n = n * 58n + BigInt(B58.indexOf(ch));
  let hex = n === 0n ? '' : n.toString(16);
  if (hex.length % 2) hex = `0${hex}`;
  return a.match(/^1*/)[0].length + hex.length / 2 === len;
}
const isSol = (a) => base58Len(a, 32);

function validFor(network, a) {
  if (network === 'tron') return isTron(a);
  if (network === 'sol') return isSol(a);
  if (UTXO[network]) return isUtxoAddress(network, a);
  return isEvm(a);
}

async function setMine(userId, body = {}) {
  await settings.requireFeature('feature_wallet', 'Wallet');
  const share = body.share === true;
  const tron = share && body.tron ? String(body.tron) : null;
  const evm = share && body.evm ? String(body.evm) : null;
  if (tron && !isTron(tron)) throw badRequest('invalid_address', 'Not a TRON address');
  if (evm && !isEvm(evm)) throw badRequest('invalid_address', 'Not a valid address');
  const utxo = {};
  for (const n of Object.keys(UTXO)) {
    utxo[n] = share && body[n] ? String(body[n]) : null;
    if (utxo[n] && !isUtxoAddress(n, utxo[n])) throw badRequest('invalid_address', `Not a valid ${n.toUpperCase()} address`);
  }
  const sol = share && body.sol ? String(body.sol) : null;
  if (sol && !isSol(sol)) throw badRequest('invalid_address', 'Not a Solana address');
  await db.query('UPDATE users SET wallet_tron = $2, wallet_evm = $3, wallet_btc = $4, wallet_ltc = $5, wallet_doge = $6, wallet_sol = $7, updated_at = now() WHERE id = $1',
    [userId, tron, evm, utxo.btc, utxo.ltc, utxo.doge, sol]);
  return { share: !!(tron || evm), tron, evm, ...utxo, sol };
}

/** Someone's shared addresses — only for people they can chat with (never if either blocked the other). */
async function getFor(userId, otherIdRaw) {
  await settings.requireFeature('feature_wallet', 'Wallet');
  const otherId = v.id(otherIdRaw, 'user_id');
  const u = await db.one(`SELECT id, wallet_tron, wallet_evm, wallet_btc, wallet_ltc, wallet_doge, wallet_sol FROM users WHERE id = $1 AND status = 'active'`, [otherId]);
  if (!u) throw notFound('user_not_found', 'User not found');
  if (await require('./user.service').isBlockedEither(userId, otherId)) throw forbidden('blocked', 'Not available'); // eslint-disable-line global-require
  // shared with people they have a private chat with, not with any account that knows their id
  if (otherId !== userId) {
    const together = await db.one(
      `SELECT 1 AS x FROM chats c
         JOIN chat_members a ON a.chat_id = c.id AND a.user_id = $1
         JOIN chat_members b ON b.chat_id = c.id AND b.user_id = $2
       WHERE c.type = 'private' LIMIT 1`,
      [userId, otherId],
    );
    if (!together) return { tron: null, evm: null, btc: null, ltc: null, doge: null, sol: null };
  }
  return { tron: u.wallet_tron || null, evm: u.wallet_evm || null, btc: u.wallet_btc || null, ltc: u.wallet_ltc || null, doge: u.wallet_doge || null, sol: u.wallet_sol || null };
}

/** Checks a crypto card before it is stored. Amounts are whole units as a decimal string. */
async function cardMeta(body = {}) {
  await settings.requireFeature('feature_wallet', 'Wallet');
  const c = body.crypto || {};
  const kind = v.oneOf(c.kind, ['sent', 'request'], 'kind');
  const network = v.oneOf(c.network, NETWORKS, 'network');
  const symbol = v.str(c.symbol, { field: 'symbol', min: 1, max: 12, required: true });
  const amount = String(c.amount || '');
  if (!/^[1-9]\d{0,77}$/.test(amount)) throw badRequest('invalid_amount', 'Invalid amount');
  const decimals = Number(c.decimals);
  if (!Number.isInteger(decimals) || decimals < 0 || decimals > 36) throw badRequest('invalid_amount', 'Invalid decimals');
  const okAddr = (a) => validFor(network, a);
  const to = String(c.to || '');
  if (!okAddr(to)) throw badRequest('invalid_address', 'Invalid address');
  const contract = c.contract && !UTXO[network] && network !== 'sol' ? String(c.contract) : null;
  if (contract && !okAddr(contract)) throw badRequest('invalid_address', 'Invalid token address');
  let tx = null;
  if (kind === 'sent') {
    tx = String(c.tx || '');
    const ok = network === 'sol' ? base58Len(tx, 64) : network === 'tron' || UTXO[network] ? /^[0-9a-f]{64}$/i.test(tx) : /^0x[0-9a-f]{64}$/i.test(tx);
    if (!ok) throw badRequest('invalid_tx', 'Invalid transaction id');
  }
  const note = c.note ? v.str(String(c.note), { field: 'note', max: 140 }) : null;
  // TRON's test network (free test coins): the card says so and never passes for real money
  const testnet = network === 'tron' && c.testnet === true;
  let name = symbol;
  let places = decimals;
  let unknownToken = false;
  if (!contract) {
    [name, places] = NATIVE[network];
  } else {
    const k = knownToken(network, contract, testnet);
    if (k) [name, places] = k;
    else unknownToken = true;
  }
  const out = { kind, network, symbol: name, amount, decimals: places, to, contract, tx, note };
  if (testnet) out.testnet = true;
  if (unknownToken) out.unknown_token = true;
  // an invoice: a payment request with a title, its own number and optional lines (a business bill)
  if (kind === 'request' && c.invoice && typeof c.invoice === 'object') {
    const iv = c.invoice;
    const title = v.str(String(iv.title || ''), { field: 'invoice title', min: 1, max: 80 });
    const lines = Array.isArray(iv.lines)
      ? iv.lines.slice(0, 20).map((l) => v.str(String(l || ''), { field: 'invoice line', max: 80 })).filter(Boolean)
      : [];
    const due = iv.due && /^\d{4}-\d{2}-\d{2}$/.test(String(iv.due)) ? String(iv.due) : null;
    const number = `INV-${Date.now().toString(36).toUpperCase().slice(-6)}${Math.floor(Math.random() * 36 * 36).toString(36).toUpperCase().padStart(2, '0')}`;
    out.invoice = { title, lines, due, number };
  }
  return { crypto: out };
}

function previewText(meta) {
  const c = meta && meta.crypto;
  if (!c) return '💸 Crypto';
  const units = BigInt(c.amount);
  const base = 10n ** BigInt(c.decimals);
  const frac = (units % base).toString().padStart(c.decimals, '0').slice(0, 6).replace(/0+$/, '');
  const amt = `${units / base}${frac ? `.${frac}` : ''}`;
  const sym = `${c.symbol}${c.testnet ? ' (test network)' : ''}${c.unknown_token ? ' (unverified token)' : ''}`;
  if (c.kind === 'request' && c.invoice) return `🧾 Invoice: ${amt} ${sym}${c.paid_tx ? ' · payment sent' : ''}`;
  return c.kind === 'request' ? `💸 Request: ${amt} ${sym}` : `💸 Sent ${amt} ${sym}`;
}

/**
 * A "sent" card that replies to a payment request / invoice in the same chat marks that request as paid
 * (with the transfer id). The apps still check the transfer on the network before they say Confirmed.
 */
async function linkPayment(chatId, senderId, replyToId, meta) {
  const c = meta && meta.crypto;
  if (!replyToId || !c || c.kind !== 'sent') return null;
  const req = await db.one(`SELECT * FROM messages WHERE id = $1 AND chat_id = $2 AND type = 'crypto' AND deleted_at IS NULL`, [replyToId, chatId]);
  const r = req && req.meta && req.meta.crypto;
  if (!r || r.kind !== 'request') return null;
  // already paid: only the same payer can replace it (their earlier transfer failed and they paid again)
  if (r.paid_tx && (Number(r.paid_by) !== Number(senderId) || r.paid_tx === c.tx)) return null;
  if (Number(req.sender_id) === Number(senderId)) return null; // you don't pay your own bill
  if (r.network !== c.network || String(r.to).toLowerCase() !== String(c.to).toLowerCase() || r.amount !== c.amount) return null;
  if (String(r.contract || '').toLowerCase() !== String(c.contract || '').toLowerCase()) return null;
  if (!!r.testnet !== !!c.testnet) return null;
  // one transfer pays one invoice: the same transfer id can't mark another request paid too
  const used = await db.one(
    `SELECT 1 AS x FROM messages WHERE type = 'crypto' AND meta->'crypto'->>'paid_tx' = $1 AND id <> $2 AND deleted_at IS NULL LIMIT 1`,
    [String(c.tx), req.id],
  );
  if (used) return null;
  const meta2 = { ...req.meta, crypto: { ...r, paid_tx: c.tx, paid_by: Number(senderId), paid_at: new Date().toISOString() } };
  return db.one(`UPDATE messages SET meta = $2 WHERE id = $1 AND COALESCE(meta->'crypto'->>'paid_tx', '') = $3 RETURNING *`, [req.id, JSON.stringify(meta2), r.paid_tx || '']);
}

module.exports = { setMine, getFor, cardMeta, previewText, linkPayment, isTron, isEvm, isUtxoAddress, isSol, knownToken, NETWORKS };
