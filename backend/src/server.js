'use strict';

const http = require('http');
const fs = require('fs');
const config = require('./config');
const db = require('./db');
const { createApp } = require('./app');
const socket = require('./realtime/socket');
const push = require('./services/push.service');
const callService = require('./services/call.service');
const secretService = require('./services/secret.service');

let secretSweepTick = 0;
const messageService = require('./services/message.service');

fs.mkdirSync(config.uploadDir, { recursive: true });

// last safety net: one forgotten promise must never take the whole server down
process.on('unhandledRejection', (err) => {
  console.error('unhandled rejection:', err && err.stack ? err.stack : err); // eslint-disable-line no-console
});

const app = createApp();
const server = http.createServer(app);
socket.init(server);
push.init();

require('./services/sticker.service').ensureOfficialPacks().catch((err) => console.error('sticker packs:', err.message)); // eslint-disable-line no-console

// behind nginx (TRUST_PROXY) only nginx may reach the app: listen on this machine alone, so nobody can
// talk to it directly and pretend to be the proxy — even if the firewall is ever opened by mistake
require('./services/adminpath.service').init()
  .then((p) => { if (p === '/admin') console.log('admin panel: /admin'); }) // eslint-disable-line no-console
  .catch((err) => console.error('admin address setup error', err.message)); // eslint-disable-line no-console
server.listen(config.port, process.env.HOST || (config.isProd && config.trustProxy ? '127.0.0.1' : undefined), () => {
  require('./services/botforge.service').ensure()
    .then(() => require('./services/idbot.service').ensure())
    .then(() => require('./services/sysbots.service').ensure())
    .then(() => require('./services/news.service').ensure())
    .catch((err) => console.error('id bot setup error', err)); // eslint-disable-line no-console
  // eslint-disable-next-line no-console
  console.log(`Hushavia API listening on http://localhost:${config.port}`);
  // older photos get their instant previews a few hundred at a time, a minute after start
  setTimeout(async () => {
    try {
      // a few hundred at a time until every older photo/video has its preview
      for (let i = 0; i < 50 && (await require('./services/media.service').backfillThumbs(200)) > 0; i += 1);
    } catch (_) { /* next start */ }
  }, 60000).unref();
  if (config.otp.devMode) console.log(config.isProd ? `OTP dev mode is ON — codes are returned only for the ${config.otp.devAllow.length} OTP_DEV_ALLOW test address(es)` : 'OTP dev mode is ON — codes are returned in the API response'); // eslint-disable-line no-console
});

function shutdown(signal) {
  // eslint-disable-next-line no-console
  console.log(`${signal} received, shutting down...`);
  clearInterval(scheduler); // no background jobs on a closing database
  server.close(() => {
    // a pool client still busy (a slow query) must not hold the exit until the 10 s kill below
    // the bot API log keeps a few seconds of counts in memory: write them before the database closes
    const flushed = require('./services/botlog.service').flush().catch(() => {}); // eslint-disable-line global-require
    Promise.race([flushed.then(() => db.close()), new Promise((r) => setTimeout(r, 3000).unref())]).finally(() => process.exit(0));
  });
  // open websockets and keep-alive connections kept the old process alive for the full 10 s on every
  // deploy (and it then ended as "failed"): close them so the new server takes over within a second
  try { require('./realtime/socket').disconnectAll(); } catch (_) { /* not started */ }
  if (server.closeIdleConnections) server.closeIdleConnections();
  setTimeout(() => { if (server.closeAllConnections) server.closeAllConnections(); }, 1500).unref();
  setTimeout(() => process.exit(1), 10000).unref();
}

// Publish scheduled messages every 15 seconds.
const scheduler = setInterval(() => {
  messageService.runDueScheduled().catch((err) => console.error('scheduler error', err)); // eslint-disable-line no-console
  callService.sweep().catch((err) => console.error('call sweep error', err)); // eslint-disable-line no-console
  messageService.sweepPolls().catch(() => {});
  secretSweepTick = (secretSweepTick + 1) % 240; // about once an hour
  if (secretSweepTick % 4 === 0) messageService.sweepExpired().catch((err) => console.error('disappearing sweep error', err)); // eslint-disable-line no-console
  require('./services/payment.service').sweep().catch(() => {});
  require('./services/deposit.service').scan().catch((err) => console.error('deposit scan', err && err.message)); // eslint-disable-line no-console
  if (secretSweepTick % 4 === 3) require('./services/ads.service').sweep().catch(() => {}); // pay channel owners, end spent ads
  if (secretSweepTick % 2 === 1) require('./services/coinplus.service').sweep().catch(() => {}); // giveaway draws, subscriptions that ran out
  if (secretSweepTick % 20 === 2) require('./services/qr.service').sweep().catch(() => {});
  if (secretSweepTick % 20 === 7) require('./services/login.service').sweep().catch(() => {}); // used / expired login codes
  if (secretSweepTick % 20 === 12) require('./services/botlog.service').sweep().catch(() => {}); // bot API logs older than 7 days
  require('./services/bot.service').sweep().catch((err) => console.error('bot sweep error', err)); // eslint-disable-line no-console
  // birthday reminders: once a day, after 05:00 UTC
  if (secretSweepTick % 40 === 5 && new Date().getUTCHours() >= 5) require('./services/user.service').sendBirthdayReminders().catch(() => {});
  if (secretSweepTick % 240 === 7) require('./services/user.service').sweepInactive().catch((err) => console.error('inactive sweep error', err)); // eslint-disable-line no-console
  require('./services/chat.service').sweepCaptcha().catch(() => {});
  if (secretSweepTick % 240 === 11) require('./services/support.service').sweep().catch(() => {});
  if (secretSweepTick % 240 === 13) require('./services/fakeguard.service').recheckMonetized().catch(() => {}); // hourly: real audience still there?
  if (secretSweepTick % 240 === 29) require('./services/tags.service').sweep().catch(() => {}); // hourly: expired spam / harassment tags
  if (secretSweepTick === 1) secretService.sweep().catch((err) => console.error('secret sweep error', err)); // eslint-disable-line no-console
}, 15000);
scheduler.unref();

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
