'use strict';
// Runs on the server inside the app folder (with its env). Turns sponsored posts on for a test and
// puts the team's own "Hushavia Plus" ad under one channel only. Prints ids and yes/no — nothing private.
//   node ads-demo.js on  <channel title>   → ads on, minimum subscribers 0, the test ad running
//   node ads-demo.js off                   → test ad ended, minimum subscribers back to 1000
const path = require('path');
const app = process.env.APP_DIR || '/opt/hushavia/app';
const r = (m) => require(path.join(app, 'src', m));
const db = r('db');
const settings = r('services/settings.service');
const ads = r('services/ads.service');
const payments = r('services/payment.service');

const ADVERTISER = 'Hushavia Plus';

(async () => {
  const [mode, ...rest] = process.argv.slice(2);
  const title = rest.join(' ') || 'OutlookFX';
  const old = await db.one(`SELECT id FROM ad_campaigns WHERE owner_id IS NULL AND advertiser = $1 ORDER BY id DESC LIMIT 1`, [ADVERTISER]);
  if (mode === 'off') {
    if (old) await db.query(`UPDATE ad_campaigns SET status = 'ended' WHERE id = $1`, [old.id]);
    await settings.update({ ads_min_subscribers: 1000 }, null);
    console.log(`test ad ${old ? old.id : '-'} ended · minimum subscribers back to 1000`);
    return;
  }
  const ch = await db.one(`SELECT id, is_public, ads_off, member_count, created_by AS owner_id FROM chats WHERE type = 'channel' AND lower(title) = lower($1) ORDER BY id LIMIT 1`, [title]);
  if (!ch) { console.log(`no channel titled ${title}`); process.exitCode = 1; return; }
  await settings.update({ feature_ads: true, ads_min_subscribers: 0 }, null);
  const body = {
    advertiser: ADVERTISER,
    text: 'No ads, uploads up to 500 MB and more for your account. Try Hushavia Plus.',
    button_text: 'Get Plus',
    url: 'https://hushavia.com',
    target_chat_ids: [ch.id],
    min_subscribers: 0,
    status: 'active',
  };
  const ad = await ads.adminSave(null, old ? old.id : null, body);
  const ownerSeesAds = ch.owner_id ? (await payments.limitsFor(ch.owner_id)).ads : null;
  console.log(`channel ${ch.id}: public=${ch.is_public} ads_off=${ch.ads_off} subscribers=${ch.member_count}`);
  console.log(`ad ${ad.id}: status=${ad.status} targets=${JSON.stringify(ad.target_chat_ids)}`);
  console.log(`settings: feature_ads=${(await settings.getAll()).feature_ads} ads_min_subscribers=${(await settings.getAll()).ads_min_subscribers}`);
  console.log(`the channel's owner sees ads: ${ownerSeesAds}`);
})().catch((e) => { console.log(`failed: ${e.code || ''} ${e.message}`); process.exitCode = 1; }).finally(() => setTimeout(() => process.exit(), 300));
