'use strict';

/**
 * Emails the offsite-backup password to every active admin (once, when it is first made).
 * Usage: node scripts/backup-key-email.js /etc/hushavia/backup.pass
 */
const fs = require('fs');
const db = require('../src/db');
const mail = require('../src/services/mail.service');

(async () => {
  const pass = fs.readFileSync(process.argv[2], 'utf8').trim();
  const admins = await db.many('SELECT email FROM admins WHERE is_active');
  const subject = 'Hushavia backup password — save this';
  const text = `Your server now sends an encrypted copy of every daily backup to Backblaze B2.\n\nBackup password:\n${pass}\n\nSave it in a password manager. Without it the backups cannot be opened, not even by you. Then you can delete this email.`;
  const body = `
      <h1 style="margin:0 0 8px;font-size:22px;line-height:1.3;font-weight:700;color:#1A1830">Your backup password</h1>
      <p style="margin:0 0 14px;font-size:15px;line-height:1.6;color:#6B6880">Every night the server now sends an encrypted copy of the database and all photos, voice messages and files to Backblaze B2. This password unlocks those copies:</p>
      <p style="margin:0 0 18px;font-family:Menlo,Consolas,monospace;font-size:16px;font-weight:700;background:#F1EEFB;color:#1A1830;padding:14px 16px;border-radius:10px;word-break:break-all">${pass}</p>
      <p style="margin:0;font-size:13.5px;line-height:1.6;color:#6B6880"><b>Save it in a password manager.</b> Without it the backups cannot be opened — not even by you. After saving it you can delete this email.</p>`;
  let sent = 0;
  for (const a of admins) {
    try {
      await mail.send(a.email, subject, text, mail.layout({ preheader: 'Needed to restore your encrypted backups.', title: subject, body }));
      sent += 1;
    } catch (e) {
      console.error('backup password email failed:', e.message); // eslint-disable-line no-console
    }
  }
  console.log(`backup password emailed to ${sent} admin(s)`); // eslint-disable-line no-console
  await db.close();
  process.exit(sent ? 0 : 1);
})();
