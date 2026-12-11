'use strict';

/**
 * Regression tests for the second deep check (Dec 2026):
 *  1/2 voice chat: removed members are out at once, restricted members are listeners,
 *      muted people never show as speaking
 *  4   a bot in privacy mode can't forward group messages it couldn't see
 *  8   story replies keep their picture after the story expires
 *  9   the ad click endpoint only serves running, approved ads and skips the owner's taps
 * WARNING: the test database is wiped first.
 */
const os = require('os');
const path = require('path');
const fs = require('fs');

process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'hsv-r2-'));
process.env.UPLOAD_DIR = path.join(TMP, 'uploads');

const test = require('node:test');
const assert = require('node:assert/strict');

const db = require('../src/db');
const bus = require('../src/bus');
const rateLimit = require('../src/utils/rateLimit');
const cryptoUtil = require('../src/utils/crypto');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const messages = require('../src/services/message.service');
const settings = require('../src/services/settings.service');
const vcs = require('../src/services/voicechat.service');
const bots = require('../src/services/bot.service');
const media = require('../src/services/media.service');
const stories = require('../src/services/story.service');
const ads = require('../src/services/ads.service');

let n = 0;
async function signup(phone, firstName) {
  const addr = `10.61.0.${(n += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName });
  await db.query(`UPDATE users SET created_at = now() - interval '3 days' WHERE id = $1`, [s.user.id]);
  return { id: s.user.id };
}
function fakeUpload(name, mime) {
  const dir = path.join(process.env.UPLOAD_DIR, 'x');
  fs.mkdirSync(dir, { recursive: true });
  const p = path.join(dir, cryptoUtil.randomToken(8) + path.extname(name));
  fs.writeFileSync(p, 'data');
  return { path: p, size: 4, mimetype: mime, originalname: name };
}
const flush = (ms = 200) => new Promise((r) => setTimeout(r, ms));

let A;
let B;
let C;
let boss;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  A = await signup('+923310000001', 'Asad');
  B = await signup('+923310000002', 'Bilal');
  C = await signup('+923310000003', 'Chand');
  boss = await db.one(`INSERT INTO admins (email, password_hash, name, role) VALUES ('r2@example.com', $1, 'Root', 'super_admin') RETURNING *`, [
    cryptoUtil.hashPassword('BossPassword1'),
  ]);
});
test.beforeEach(() => rateLimit.reset());
test.after(async () => {
  await db.close();
  fs.rmSync(TMP, { recursive: true, force: true });
});

test('voice chat: a removed member is out of the room and can no longer signal', async () => {
  const g = (await chats.createGroup(A.id, { title: 'Room', member_ids: [B.id, C.id] })).chat;
  await vcs.start(A.id, g.id);
  await vcs.join(B.id, g.id);
  await vcs.join(C.id, g.id);
  assert.equal((await vcs.relay(B.id, { chat_id: g.id, to: C.id, data: { kind: 'offer' } })).ok, true);
  await chats.removeMember(A.id, g.id, B.id);
  const vc = (await vcs.get(A.id, g.id)).voice_chat;
  assert.ok(!vc.participants.some((p) => p.user.id === B.id), 'B left the room with the group');
  assert.equal((await vcs.relay(B.id, { chat_id: g.id, to: C.id, data: { kind: 'offer' } })).ok, false);
  assert.equal((await vcs.relay(C.id, { chat_id: g.id, to: B.id, data: { kind: 'offer' } })).ok, false);
  assert.equal((await vcs.relay(C.id, { chat_id: g.id, to: A.id, data: 'x' })).ok, false, 'signals must be objects');
  await vcs.leave(C.id, g.id);
  await vcs.leave(A.id, g.id);
});

test('voice chat: a restricted member is a listener and never shows as speaking', async () => {
  const g = (await chats.createGroup(A.id, { title: 'Talk', member_ids: [B.id, C.id] })).chat;
  await vcs.start(A.id, g.id);
  await vcs.join(B.id, g.id);
  await vcs.update(B.id, g.id, { muted: false });
  // muted in the group while in the room: B becomes a listener at once
  await chats.restrictMember(A.id, g.id, B.id, 60);
  let me = (await vcs.get(B.id, g.id)).voice_chat.participants.find((p) => p.user.id === B.id);
  assert.equal(me.muted, true);
  assert.equal(me.can_speak, false);
  await assert.rejects(vcs.update(B.id, g.id, { muted: false }), (e) => ['cannot_speak', 'restricted'].includes(e.code));
  // someone restricted before joining joins as a listener
  await chats.restrictMember(A.id, g.id, C.id, 60);
  await vcs.join(C.id, g.id);
  me = (await vcs.get(C.id, g.id)).voice_chat.participants.find((p) => p.user.id === C.id);
  assert.equal(me.can_speak, false);
  // a muted person's "speaking" ring is not passed on
  const seen = [];
  const on = (e) => {
    if (e.event === 'vc:speaking') seen.push(e.payload);
  };
  bus.on('rt:emit', on);
  await vcs.speaking(B.id, { chat_id: g.id, speaking: true });
  await vcs.speaking(A.id, { chat_id: g.id, speaking: true }); // A is muted too (everyone joins muted)
  await vcs.update(A.id, g.id, { muted: false });
  await vcs.speaking(A.id, { chat_id: g.id, speaking: true });
  bus.off('rt:emit', on);
  assert.equal(seen.length, 1);
  assert.equal(seen[0].user_id, A.id);
  await vcs.end(A.id, g.id);
});

test('bot privacy mode: a bot only forwards group messages it was allowed to see', async () => {
  const r = await bots.createBot(A.id, { name: 'Helper', username: 'r2_helper_bot' });
  const token = r.token || r.classic_token;
  const botId = r.bot.id;
  await db.query('UPDATE bots SET group_privacy = TRUE WHERE user_id = $1', [botId]);
  const g = (await chats.createGroup(A.id, { title: 'Private talk', member_ids: [B.id, botId] })).chat;
  const dm = await chats.getOrCreatePrivate(A.id, botId);
  const secret = await messages.sendMessage(B.id, g.id, { type: 'text', text: 'my secret plan' });
  const cmd = await messages.sendMessage(B.id, g.id, { type: 'text', text: '/help please' });
  await flush();
  await assert.rejects(
    bots.callMethod(token, 'messages.forward', { from_chat_id: g.id, message_id: secret.id, chat_id: dm.id }),
    (e) => e.code === 'message_not_found',
  );
  const ok = await bots.callMethod(token, 'messages.forward', { from_chat_id: g.id, message_id: cmd.id, chat_id: dm.id });
  assert.ok(ok);
  // with privacy off, everything in the group can be forwarded
  await db.query('UPDATE bots SET group_privacy = FALSE WHERE user_id = $1', [botId]);
  assert.ok(await bots.callMethod(token, 'messages.forward', { from_chat_id: g.id, message_id: secret.id, chat_id: dm.id }));
});

test('story replies keep their picture after the story expires', async () => {
  await users.addContact(A.id, B.id);
  await users.addContact(B.id, A.id);
  const img = await media.registerUpload(A.id, fakeUpload('s.jpg', 'image/jpeg'), { kind: 'image' });
  const s = await stories.create(A.id, { media_id: img.id, caption: 'Sunset', privacy: 'contacts' });
  await stories.reply(B.id, s.id, { text: 'Nice!' });
  await db.query(`UPDATE stories SET expires_at = now() - interval '1 hour' WHERE id = $1`, [s.id]);
  assert.ok(await media.getAccessible(B.id, img.id), 'B still sees the story in the reply');
  await assert.rejects(media.getAccessible(C.id, img.id), (e) => e.code === 'media_not_found');
  // the owner deleting the story takes it away
  await db.query('UPDATE stories SET deleted_at = now() WHERE id = $1', [s.id]);
  await assert.rejects(media.getAccessible(B.id, img.id), (e) => e.code === 'media_not_found');
});

test('ad clicks: only running, approved ads give out their link; owner taps are not counted', async () => {
  const camp = await ads.adminSave(boss.id, null, { advertiser: 'Shop', text: 'Big sale this week', button_text: 'Shop', url: 'https://example.com/sale', price_pkr: 15000 });
  const live = await ads.recordClick(B.id, camp.id);
  assert.equal(live.url, 'https://example.com/sale');
  await db.query(`UPDATE ad_campaigns SET status = 'paused' WHERE id = $1`, [camp.id]);
  assert.equal((await ads.recordClick(C.id, camp.id)).url, null);
  await db.query(`UPDATE ad_campaigns SET status = 'active', review = 'rejected' WHERE id = $1`, [camp.id]);
  assert.equal((await ads.recordClick(C.id, camp.id)).url, null);
  await db.query(`UPDATE ad_campaigns SET review = 'approved', owner_id = $2 WHERE id = $1`, [camp.id, A.id]);
  const before = (await db.one('SELECT clicks FROM ad_campaigns WHERE id = $1', [camp.id])).clicks;
  await ads.recordClick(A.id, camp.id);
  assert.equal((await db.one('SELECT clicks FROM ad_campaigns WHERE id = $1', [camp.id])).clicks, before);
});
