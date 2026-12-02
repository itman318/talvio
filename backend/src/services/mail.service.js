'use strict';

const config = require('../config');

/**
 * Sends an email through the configured provider (MAIL_PROVIDER):
 *  - console: prints to the server log (development)
 *  - brevo:   Brevo (Sendinblue) HTTP API — BREVO_API_KEY (free plan: a few hundred emails a day)
 *  - resend:  Resend HTTP API — RESEND_API_KEY
 *  - smtp:    any SMTP server (Gmail app password, Zoho, your host) — SMTP_HOST/PORT/USER/PASS,
 *             needs the optional "nodemailer" package
 */
async function send(to, subject, text, html) {
  const m = config.mail;
  if (m.provider === 'console') {
    // eslint-disable-next-line no-console
    console.log(`[MAIL → ${to}] ${subject}\n${text}`);
    return;
  }
  if (m.provider === 'brevo') return sendBrevo(to, subject, text, html);
  if (m.provider === 'resend') return sendResend(to, subject, text, html);
  if (m.provider === 'smtp') return sendSmtp(to, subject, text, html);
  throw new Error(`Unknown MAIL_PROVIDER: ${m.provider}`);
}

function parseFrom(from) {
  const match = /^\s*(.*?)\s*<([^>]+)>\s*$/.exec(from);
  return match ? { name: match[1] || undefined, email: match[2] } : { email: from.trim() };
}

async function sendBrevo(to, subject, text, html) {
  if (!config.mail.brevoKey) throw new Error('BREVO_API_KEY is not set');
  const res = await fetch('https://api.brevo.com/v3/smtp/email', {
    method: 'POST',
    headers: { 'api-key': config.mail.brevoKey, 'content-type': 'application/json', accept: 'application/json' },
    body: JSON.stringify({ sender: parseFrom(config.mail.from), to: [{ email: to }], subject, textContent: text, htmlContent: html || undefined }),
    signal: AbortSignal.timeout(10000),
  });
  if (!res.ok) throw new Error(`Brevo responded ${res.status}: ${(await res.text()).slice(0, 200)}`);
}

async function sendResend(to, subject, text, html) {
  if (!config.mail.resendKey) throw new Error('RESEND_API_KEY is not set');
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { authorization: `Bearer ${config.mail.resendKey}`, 'content-type': 'application/json' },
    body: JSON.stringify({ from: config.mail.from, to: [to], subject, text, html: html || undefined }),
    signal: AbortSignal.timeout(10000),
  });
  if (!res.ok) throw new Error(`Resend responded ${res.status}: ${(await res.text()).slice(0, 200)}`);
}

let transport;
async function sendSmtp(to, subject, text, html) {
  const m = config.mail;
  if (!m.smtpHost) throw new Error('SMTP_HOST is not set');
  if (!transport) {
    let nodemailer;
    try {
      nodemailer = require('nodemailer'); // optional dependency
    } catch (_) {
      throw new Error('MAIL_PROVIDER=smtp needs the "nodemailer" package: npm install nodemailer');
    }
    transport = nodemailer.createTransport({
      host: m.smtpHost,
      port: m.smtpPort,
      secure: m.smtpPort === 465,
      auth: m.smtpUser ? { user: m.smtpUser, pass: m.smtpPass } : undefined,
    });
  }
  await transport.sendMail({ from: m.from, to, subject, text, html: html || undefined });
}

// ------------------------------------------------------------------ templates
// Plain tables and inline styles only: that is what Gmail, Outlook and phone mail apps all draw the same.
const BRAND = { violet: '#6D4AFF', mint: '#2FBFA8', ink: '#1A1830', muted: '#6B6880', line: '#ECEAF3', bg: '#F4F3F8' };

const esc = (x) => String(x).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

/** The frame every Hushavia email shares: logo bar, white card, quiet footer. */
function layout({ preheader, title, body, appName = 'Hushavia' }) {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light only"><meta name="supported-color-schemes" content="light only">
<title>${esc(title)}</title></head>
<body style="margin:0;padding:0;background:${BRAND.bg};-webkit-text-size-adjust:100%">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;color:transparent">${esc(preheader)}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="${BRAND.bg}" style="background:${BRAND.bg}">
<tr><td align="center" style="padding:32px 16px">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="max-width:480px">
    <tr><td style="padding:0 4px 18px">
      <table role="presentation" cellpadding="0" cellspacing="0" border="0"><tr>
        <td width="36" height="36" align="center" valign="middle" bgcolor="${BRAND.violet}" style="width:36px;height:36px;border-radius:11px;background:${BRAND.violet};color:#fff;font:700 18px/36px -apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif">H</td>
        <td style="padding-left:10px;font:700 18px/1 -apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:${BRAND.ink};letter-spacing:-.2px">${esc(appName)}</td>
      </tr></table>
    </td></tr>
    <tr><td bgcolor="#FFFFFF" style="background:#ffffff;border:1px solid ${BRAND.line};border-radius:18px;padding:32px 28px;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:${BRAND.ink}">
      <div style="height:4px;width:56px;border-radius:4px;background:${BRAND.violet};margin:0 0 22px"></div>
      ${body}
    </td></tr>
    <tr><td style="padding:20px 8px 0;font:12px/1.6 -apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#9A97AA;text-align:center">
      This is an automatic message from ${esc(appName)} — replies to it are not read.<br>
      Need help? Open ${esc(appName)} → Settings → Help &amp; support.
    </td></tr>
  </table>
</td></tr></table>
</body></html>`;
}

const p = (html, extra = '') => `<p style="margin:0 0 14px;font-size:15px;line-height:1.6;color:${BRAND.muted};${extra}">${html}</p>`;

/** The login-code email. */
function codeEmail(code, appName = 'Hushavia') {
  const digits = String(code);
  const subject = `${digits} is your ${appName} login code`;
  const text = [
    `Your ${appName} login code: ${digits}`,
    '',
    'Enter it in the app to finish logging in. It expires in 5 minutes and works only once.',
    '',
    `Never share this code. ${appName} staff will never ask you for it — anyone who has it can log in to your account.`,
    '',
    "Didn't ask for a code? You can ignore this email: nobody can log in without it.",
  ].join('\n');
  const body = `
      <h1 style="margin:0 0 8px;font-size:22px;line-height:1.3;font-weight:700;color:${BRAND.ink}">Your login code</h1>
      ${p('Enter this code in the app to finish logging in.')}
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:6px 0 18px">
        <tr><td align="center" bgcolor="#F3F0FF" style="background:#F3F0FF;border:1px solid #E2DBFF;border-radius:14px;padding:18px 12px">
          <div style="font:700 34px/1.1 'SFMono-Regular',Menlo,Consolas,'Courier New',monospace;letter-spacing:10px;color:${BRAND.ink};padding-left:10px">${esc(digits)}</div>
          <div style="font-size:12.5px;color:${BRAND.muted};margin-top:8px">Expires in 5 minutes · works once</div>
        </td></tr>
      </table>
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 16px">
        <tr><td bgcolor="#FFF7E8" style="background:#FFF7E8;border-radius:12px;padding:12px 14px;font-size:13.5px;line-height:1.55;color:#6B5222">
          <b style="color:#4A3810">Keep it private.</b> ${esc(appName)} will never ask you for this code — not by message, call or email. Anyone who has it can log in to your account.
        </td></tr>
      </table>
      ${p("Didn't ask for a code? You can ignore this email — nobody can log in without it.", 'margin:0;font-size:13.5px')}`;
  return { subject, text, html: layout({ preheader: `Your login code is ${digits}. It expires in 5 minutes.`, title: subject, body, appName }) };
}

/** Someone asked to remove the two-step verification password (after the waiting period). */
function resetEmail(when, appName = 'Hushavia') {
  const date = new Date(when).toUTCString().replace(' GMT', ' UTC');
  const subject = `Two-step verification reset requested for your ${appName} account`;
  const text = [
    `Someone asked to reset the two-step verification password of your ${appName} account.`,
    '',
    `If this wasn't you, open ${appName} on a device where you are logged in: Settings → Privacy & security → Two-step verification → Cancel reset.`,
    '',
    `Otherwise the password will be removed on ${date}.`,
  ].join('\n');
  const body = `
      <h1 style="margin:0 0 8px;font-size:22px;line-height:1.3;font-weight:700;color:${BRAND.ink}">Two-step verification reset</h1>
      ${p(`Someone asked to remove the two-step verification password of your ${esc(appName)} account.`)}
      <table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:4px 0 16px">
        <tr><td bgcolor="#F3F0FF" style="background:#F3F0FF;border-radius:12px;padding:14px 16px;font-size:14px;line-height:1.55;color:${BRAND.ink}">
          The password will be removed on <b>${esc(date)}</b>.
        </td></tr>
      </table>
      ${p(`<b style="color:${BRAND.ink}">Wasn't you?</b> Open ${esc(appName)} on a device where you are logged in and go to <b style="color:${BRAND.ink}">Settings → Privacy &amp; security → Two-step verification → Cancel reset</b>.`, 'margin:0;font-size:14px')}`;
  return { subject, text, html: layout({ preheader: `The password will be removed on ${date} unless you cancel.`, title: subject, body, appName }) };
}

module.exports = { send, codeEmail, resetEmail, layout };
