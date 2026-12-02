'use strict';

/**
 * The admin panel's address. On the live server it is not "/admin" but a random path such as
 * "/console-k4w9t2xq7m" that only the admins know (bots and scanners look for /admin first).
 *  - ADMIN_PATH in the server settings wins (set it as a GitHub secret to choose your own);
 *  - otherwise one is made once, kept in the database, and emailed to every admin;
 *  - forgot it? POST /api/admin/where {email} emails it again to that admin (nothing is shown on screen).
 * Tests and local development keep "/admin".
 */
const crypto = require('crypto');
const db = require('../db');
const config = require('../config');
const rateLimit = require('../utils/rateLimit');

let current = config.isProd ? null : '/admin';

const clean = (p) => {
  const s = String(p || '').trim().replace(/^\/+|\/+$/g, '');
  return /^[a-zA-Z0-9][a-zA-Z0-9_-]{5,63}$/.test(s) ? `/${s}` : null;
};

function get() {
  return current;
}

async function emailAddress(to, path) {
  const mail = require('./mail.service'); // eslint-disable-line global-require
  const link = `${config.publicUrl}${path}/`;
  const subject = 'Your Hushavia admin panel address';
  const text = `The Hushavia admin panel is now at:\n${link}\n\nThe old /admin address no longer opens it. Keep this address private and bookmark it.`;
  const body = `
      <h1 style="margin:0 0 8px;font-size:22px;line-height:1.3;font-weight:700;color:#1A1830">Your admin panel address</h1>
      <p style="margin:0 0 14px;font-size:15px;line-height:1.6;color:#6B6880">For security the admin panel no longer opens at /admin. Use this address and bookmark it:</p>
      <p style="margin:0 0 18px"><a href="${link}" style="display:inline-block;background:#6D4AFF;color:#ffffff;text-decoration:none;font-weight:700;padding:12px 18px;border-radius:10px">${link.replace(/^https?:\/\//, '')}</a></p>
      <p style="margin:0;font-size:13.5px;line-height:1.6;color:#6B6880">Keep it private. Anyone who opens it still needs your password (and your 2FA code once 2FA is on).</p>`;
  await mail.send(to, subject, text, mail.layout({ preheader: 'The admin panel has a new private address.', title: subject, body }));
}

async function init() {
  if (!config.isProd) return current;
  const fromEnv = clean(process.env.ADMIN_PATH);
  if (fromEnv) {
    current = fromEnv;
    return current;
  }
  await db.query('CREATE TABLE IF NOT EXISTS sys_secrets (key VARCHAR(64) PRIMARY KEY, value TEXT NOT NULL, at TIMESTAMPTZ NOT NULL DEFAULT now())');
  const row = await db.one(`SELECT value FROM sys_secrets WHERE key = 'admin_path'`);
  if (row && clean(row.value)) {
    current = clean(row.value);
    return current;
  }
  const made = `/console-${crypto.randomBytes(8).toString('base64url').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 10)}`;
  const saved = await db.one(
    `INSERT INTO sys_secrets (key, value) VALUES ('admin_path', $1) ON CONFLICT (key) DO NOTHING RETURNING value`,
    [made],
  );
  current = saved ? made : clean((await db.one(`SELECT value FROM sys_secrets WHERE key = 'admin_path'`)).value);
  if (saved) {
    const admins = await db.many(`SELECT email FROM admins WHERE is_active`).catch(() => db.many('SELECT email FROM admins'));
    for (const a of admins) await emailAddress(a.email, current).catch((e) => console.error('admin address email failed', e.message)); // eslint-disable-line no-console
  }
  return current;
}

/** "Where is the admin panel?" — emailed to the admin's own address only; the answer never says if it matched. */
async function sendTo(emailRaw, ip) {
  rateLimit.enforce(`adminwhere:${ip}`, 5, 60 * 60 * 1000, 'Too many requests. Try again later.');
  const email = String(emailRaw || '').trim().toLowerCase();
  if (!email || !current) return { ok: true };
  rateLimit.enforce(`adminwhere-email:${email}`, 3, 60 * 60 * 1000, 'Too many requests. Try again later.');
  const a = await db.one('SELECT email FROM admins WHERE lower(email) = $1', [email]);
  if (a) await emailAddress(a.email, current).catch(() => {});
  return { ok: true };
}

module.exports = { get, init, sendTo, clean };
