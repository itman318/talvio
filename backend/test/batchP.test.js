'use strict';

/**
 * Privacy & security plus, group protection and BotForge.
 * WARNING: the test database is wiped first.
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

process.env.DATABASE_URL = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
process.env.OTP_DEV_MODE = 'true';

const db = require('../src/db');
const rateLimit = require('../src/utils/rateLimit');
const auth = require('../src/services/auth.service');
const users = require('../src/services/user.service');
const chats = require('../src/services/chat.service');
const messages = require('../src/services/message.service');
const bots = require('../src/services/bot.service');
const botfather = require('../src/services/botforge.service');
const settings = require('../src/services/settings.service');

async function rejects(promise, code) {
  await assert.rejects(promise, (err) => {
    assert.equal(err.code, code, `expected ${code}, got ${err.code}: ${err.message}`);
    return true;
  });
}

let ip = 0;
async function signup(phone, firstName, username) {
  const addr = `10.20.0.${(ip += 1)}`;
  rateLimit.reset();
  const r = await auth.requestOtp(phone, addr);
  const s = await auth.verifyOtp(phone, r.dev_code, { platform: 'android', app_version: '1.0.0' }, addr);
  await users.updateProfile(s.user.id, { first_name: firstName, ...(username ? { username } : {}) });
  await db.query(`UPDATE users SET created_at = now() - interval '3 days' WHERE id = $1`, [s.user.id]);
  return { id: s.user.id };
}
const flush = (ms = 200) => new Promise((r) => setTimeout(r, ms));

let A;
let B;
let C;

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(fs.readFileSync(path.join(__dirname, '..', 'src', 'db', 'schema.sql'), 'utf8'));
  settings.clearCache();
  A = await signup('+923260000001', 'Asad', 'asad_p');
  B = await signup('+923260000002', 'Bilal', 'bilal_p');
  C = await signup('+923260000003', 'Chand', 'chand_p');
});
test.beforeEach(() => rateLimit.reset());
test.after(async () => {
  await db.close();
});

test('who can message me, bio, phone search, forwards, default timer', async () => {
  const me = await users.updatePrivacy(A.id, { messages: 'contacts', bio: 'nobody', phone_search: 'contacts', forwards: 'nobody', default_disappear_sec: 86400, session_ttl_days: 30, account_ttl_days: 180 });
  assert.equal(me.privacy.messages, 'contacts');
  assert.equal(me.security.default_disappear_sec, 86400);
  await rejects(users.updatePrivacy(A.id, { account_ttl_days: 5 }), 'invalid_input');
  await users.updateProfile(A.id, { bio: 'secret bio' });
  assert.equal((await users.getUser(B.id, A.id)).bio, '');

  // B is a stranger → can't start a chat with A
  const ab = await chats.getOrCreatePrivate(B.id, A.id);
  await rejects(messages.sendMessage(B.id, ab.id, { text: 'hi' }), 'privacy_messages');
  // after A writes first, B can reply
  await messages.sendMessage(A.id, ab.id, { text: 'hello B' });
  await messages.sendMessage(B.id, ab.id, { text: 'hi A' });
  // chats A starts get A's default timer
  assert.equal((await db.one('SELECT disappear_after_sec FROM chats WHERE id = $1', [ab.id])).disappear_after_sec, 0);
  const ac = await chats.getOrCreatePrivate(A.id, C.id);
  assert.equal((await db.one('SELECT disappear_after_sec FROM chats WHERE id = $1', [ac.id])).disappear_after_sec, 86400);

  // phone search: only A's contacts find A by number
  assert.equal((await users.searchUsers(C.id, '+923260000001')).length, 0);
  await users.addContact(A.id, C.id);
  assert.equal((await users.searchUsers(C.id, '+923260000001')).length, 1);

  // forwards: A's messages forwarded by B don't link to A
  const bc = await chats.getOrCreatePrivate(B.id, C.id);
  const msg = await db.one(`SELECT id FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id LIMIT 1`, [ab.id, A.id]);
  await messages.forwardMessages(B.id, { from_chat_id: ab.id, message_ids: [msg.id], to_chat_ids: [bc.id] });
  const f = await db.one('SELECT forwarded_from_user_id, forwarded_from_name FROM messages WHERE chat_id = $1 ORDER BY id DESC LIMIT 1', [bc.id]);
  assert.equal(f.forwarded_from_user_id, null);
  assert.equal(f.forwarded_from_name, 'Asad');
});

test('inactive devices are logged out; long-away accounts are deleted', async () => {
  await db.query(`UPDATE sessions SET last_active_at = now() - interval '40 days' WHERE user_id = $1`, [A.id]);
  await db.query(`UPDATE users SET last_seen_at = now() - interval '400 days', created_at = now() - interval '500 days' WHERE id = $1`, [C.id]);
  await db.query(`UPDATE sessions SET last_active_at = now() - interval '400 days' WHERE user_id = $1`, [C.id]);
  const r = await users.sweepInactive();
  assert.ok(r.sessions >= 1);
  assert.equal(r.accounts, 1);
  assert.equal((await db.one('SELECT status FROM users WHERE id = $1', [C.id])).status, 'deleted');
  assert.equal((await db.one('SELECT count(*)::int AS n FROM sessions WHERE user_id = $1 AND revoked_at IS NULL', [A.id])).n, 0);
});

test('group protection: human check, permissions, links, banned words, flood, quiet joins', async () => {
  const D = await signup('+923260000004', 'Dua', 'dua_p');
  const E = await signup('+923260000005', 'Ehsan', 'ehsan_p');
  const { chat: g } = await chats.createGroup(B.id, { title: 'Guarded', member_ids: [D.id] });
  await chats.updateGroup(B.id, g.id, {
    join_captcha: true, anti_flood: true, banned_words: ['scam', 'Casino'], member_perms: { polls: false, stickers: false }, hide_service: true,
  });
  const info = await chats.getChat(B.id, g.id);
  assert.deepEqual(info.banned_words, ['scam', 'casino']);
  assert.equal(info.member_perms.polls, false);
  assert.equal(info.member_perms.media, true);

  const joined = await chats.joinByInvite(E.id, info.invite_code);
  assert.equal(joined.needs_captcha, true);
  await rejects(messages.sendMessage(E.id, g.id, { text: 'hello' }), 'verify_first');
  const ok = await chats.verifyHuman(E.id, g.id);
  assert.equal(ok.needs_captcha, false);
  await messages.sendMessage(E.id, g.id, { text: 'hello all' });

  await rejects(messages.sendMessage(D.id, g.id, { text: 'join this SCAM now' }), 'banned_word');
  await rejects(messages.sendMessage(D.id, g.id, { type: 'poll', poll: { question: 'Q?', options: ['a', 'b'] } }), 'no_permission');
  await messages.sendMessage(B.id, g.id, { type: 'poll', poll: { question: 'Admins can?', options: ['a', 'b'] } }); // admins aren't limited
  for (let i = 0; i < 2; i += 1) await messages.sendMessage(D.id, g.id, { text: 'same' });
  await rejects(messages.sendMessage(D.id, g.id, { text: 'same' }), 'flood');
  await chats.updateGroup(B.id, g.id, { anti_links: true });
  await rejects(messages.sendMessage(D.id, g.id, { text: 'see example.com' }), 'no_links');

  // someone who never verifies is removed by the sweep
  const F = await signup('+923260000006', 'Faraz', 'faraz_p');
  await chats.joinByInvite(F.id, info.invite_code);
  await db.query(`UPDATE chat_members SET captcha_until = now() - interval '1 minute' WHERE chat_id = $1 AND user_id = $2`, [g.id, F.id]);
  await chats.sweepCaptcha();
  assert.equal((await db.one('SELECT count(*)::int AS n FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, F.id])).n, 0);
  // quiet group: no "joined" system messages
  assert.equal((await db.one(`SELECT count(*)::int AS n FROM messages WHERE chat_id = $1 AND meta->>'event' = 'member_joined'`, [g.id])).n, 0);
});

test('BotForge creates and manages bots from a chat', async () => {
  const bfId = await botfather.ensure();
  assert.equal(await botfather.ensure(), bfId);
  const chat = await chats.getOrCreatePrivate(B.id, bfId);
  const last = () => db.one('SELECT * FROM messages WHERE chat_id = $1 AND sender_id = $2 ORDER BY id DESC LIMIT 1', [chat.id, bfId]);
  const after = async (id) => {
    for (let i = 0; i < 40; i += 1) {
      const reply = await db.one('SELECT * FROM messages WHERE chat_id = $1 AND sender_id = $2 AND id > $3 ORDER BY id LIMIT 1', [chat.id, bfId, id]);
      if (reply) return reply;
      await flush(100);
    }
    assert.fail('BotForge did not answer');
  };
  const send = async (text) => {
    rateLimit.reset();
    const mine = await messages.sendMessage(B.id, chat.id, { text });
    return after(mine.id);
  };
  assert.match((await send('/start')).text, /build and manage/);
  assert.match((await send('/newbot')).text, /choose a name/);
  assert.match((await send('Price Alert')).text, /username/);
  assert.match((await send('not valid')).text, /⚠️/);
  const done = await send('price_alert_bot');
  assert.match(done.text, /Congratulations/);
  assert.doesNotMatch(JSON.stringify(done), /hsv_\d+_/);
  assert.match(done.text, /New key/);
  const created = await db.one('SELECT id FROM users WHERE username = $1', ['price_alert_bot']);
  const { token } = await bots.regenerateToken(B.id, created.id);
  const me = await bots.callMethod(token, 'me');
  assert.equal(me.username, 'price_alert_bot');

  const pick = await send('/setcommands');
  const choice = pick.reply_markup.inline_keyboard[0][0];
  assert.equal(choice.callback_data, `ecmd:${me.id}`);
  await bots.pressButton(B.id, pick.id, { data: choice.callback_data });
  assert.match((await after(pick.id)).text, /one per line/);
  assert.match((await send('start - Begin\n/gold - Gold price')).text, /2 commands saved/);
  assert.deepEqual((await bots.callMethod(token, 'commands.get')).map((c) => c.command), ['start', 'gold']);

  const list = await send('/mybots');
  await bots.pressButton(B.id, list.id, { data: `bot:${me.id}` });
  await flush();
  // the card is edited in the background: wait for it (up to 3 s)
  let card = await db.one('SELECT text, reply_markup FROM messages WHERE id = $1', [list.id]);
  for (let i = 0; i < 30 && !/@price_alert_bot/.test(card.text); i += 1) {
    await flush(100);
    card = await db.one('SELECT text, reply_markup FROM messages WHERE id = $1', [list.id]);
  }
  assert.match(card.text, /@price_alert_bot/);
  await bots.pressButton(B.id, list.id, { data: `priv:${me.id}` });
  // the button runs in the background: wait for it (up to 3 s) instead of a fixed pause
  for (let i = 0; i < 30 && (await db.one('SELECT group_privacy FROM bots WHERE user_id = $1', [me.id])).group_privacy; i += 1) await flush(100);
  assert.equal((await db.one('SELECT group_privacy FROM bots WHERE user_id = $1', [me.id])).group_privacy, false);
  const beforeRevoke = await last();
  await bots.pressButton(B.id, list.id, { data: `rev:${me.id}` });
  assert.match((await after(beforeRevoke.id)).text, /New key/);
  assert.equal((await bots.callMethod(token, 'me')).id, me.id);
  await bots.regenerateToken(B.id, me.id);
  await rejects(bots.callMethod(token, 'me'), 'invalid_token');
  assert.match((await send('/cancel')).text, /Stopped|Nothing/);
});

test('Plus: prices in the buyer currency, perks enforced', async () => {
  const pay = require('../src/services/payment.service');
  await settings.update({ plus_usd_only: false });
  const pk = await pay.premiumInfo(B.id); // +92 phone → PKR
  assert.equal(pk.currency, 'PKR');
  assert.match(pk.plans[0].price_text, /^Rs /);
  await db.query(`UPDATE users SET phone = '+15550001111' WHERE id = $1`, [B.id]);
  const us = await pay.premiumInfo(B.id);
  assert.equal(us.currency, 'USD');
  assert.equal(us.plans[0].price_text, '$3.99');
  assert.equal(us.methods.length, 0);
  assert.ok(us.payments_note);
  await db.query(`UPDATE users SET phone = NULL WHERE id = $1`, [B.id]);
  assert.equal((await pay.premiumInfo(B.id, { locale: 'en-GB,en;q=0.9' })).currency, 'GBP');
  assert.equal((await pay.premiumInfo(B.id, { country: 'de' })).plans[0].price_text, '€3.79');
  await settings.update({ plus_sales_open: true });
  await rejects(pay.checkout(B.id, { plan_id: us.plans[0].id, provider: 'manual', country: 'US' }), 'provider_unavailable');

  const long = 'x'.repeat(200);
  await rejects(users.updateProfile(B.id, { bio: long }), 'invalid_input');
  await db.query(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, [B.id]);
  await users.updateProfile(B.id, { bio: long });
  const lim = await pay.limitsFor(B.id);
  assert.equal(lim.pinned_chats, 15);
  assert.equal(lim.exclusive_stickers, true);
});

test('Tavi animated stickers: free ones for everybody, the rest with Plus', async () => {
  const chat = await chats.getOrCreatePrivate(A.id, B.id);
  const m = await messages.sendMessage(A.id, chat.id, { type: 'sticker', tavi: 'wave', emoji: '👋' });
  assert.equal(m.meta.sticker.tavi, 'wave');
  await rejects(messages.sendMessage(A.id, chat.id, { type: 'sticker', tavi: 'celebrate' }), 'premium_required');
  await rejects(messages.sendMessage(A.id, chat.id, { type: 'sticker', tavi: 'dance' }), 'invalid_sticker');
  await db.query(`UPDATE users SET premium_until = now() + interval '1 day' WHERE id = $1`, [A.id]);
  assert.equal((await messages.sendMessage(A.id, chat.id, { type: 'sticker', tavi: 'celebrate' })).meta.sticker.tavi, 'celebrate');
});

test('global search: my chats, people, bots, public groups & channels; discover', async () => {
  const search = require('../src/services/search.service');
  const G = await signup('+923260000010', 'Gul', 'gul_trader');
  const { chat: grp } = await chats.createGroup(G.id, { title: 'Gold Traders PK' });
  await chats.setChatUsername(G.id, grp.id, 'goldtraderspk');
  const ch = await chats.createChannel(G.id, { title: 'Gold Signals', username: 'goldsignals' });
  await bots.createBot(G.id, { name: 'Gold Price', username: 'goldprice_bot', about: 'Live gold rates' });
  const r = await search.search(B.id, { q: 'gold' });
  assert.equal(r.groups[0].username, 'goldtraderspk');
  assert.equal(r.channels[0].username, 'goldsignals');
  assert.equal(r.bots[0].username, 'goldprice_bot');
  assert.equal(r.bots[0].about, 'Live gold rates');
  assert.equal((await search.search(B.id, { q: 'gul_tr' })).people[0].username, 'gul_trader');
  // the owner finds them under "chats" instead
  const mine = await search.search(G.id, { q: 'gold' });
  assert.ok(mine.chats.some((c) => c.id === grp.id));
  assert.equal(mine.groups.length, 0);
  const only = await search.search(B.id, { q: 'gold', type: 'channels' });
  assert.equal(only.groups.length, 0);
  assert.equal(only.channels.length, 1);
  const d = await search.search(B.id, { q: '' });
  assert.equal(d.discover, true);
  assert.ok(d.channels.some((c) => c.chat_id === (ch.id || ch.chat?.id)));
});

test('groups: sender badges, member tags; similar channels', async () => {
  const H = await signup('+923260000020', 'Hina', 'hina_p');
  const I = await signup('+923260000021', 'Imran', 'imran_p');
  const { chat: g } = await chats.createGroup(H.id, { title: 'Badges', member_ids: [I.id] });
  const m1 = await messages.sendMessage(H.id, g.id, { text: 'owner here' });
  assert.equal(m1.sender_badge.kind, 'owner');
  await chats.setMemberTag(H.id, g.id, I.id, 'Mentor');
  const m2 = await messages.sendMessage(I.id, g.id, { text: 'hi' });
  assert.deepEqual(m2.sender_badge, { kind: 'tag', text: 'Mentor' });
  await rejects(chats.setMemberTag(I.id, g.id, H.id, 'x'), 'not_admin');
  const members = await chats.getMembers(H.id, g.id);
  assert.equal(members.find((x) => x.user.id === I.id).tag, 'Mentor');

  const a = await chats.createChannel(H.id, { title: 'Forex A', username: 'forexchan_a' });
  const b = await chats.createChannel(H.id, { title: 'Forex B', username: 'forexchan_b' });
  await chats.joinPublic(I.id, a.id);
  await chats.joinPublic(I.id, b.id);
  const sim = await chats.similarChannels(I.id, a.id);
  assert.equal(sim.channels[0].chat_id, b.id);
});

test('Group Guard: forwarded spam, mention spam, 3 strikes and the raid shield', async () => {
  const O = await signup('+923260000041', 'Owais', 'owais_g');
  const M = await signup('+923260000042', 'Mehak', 'mehak_g');
  const N = await signup('+923260000043', 'Nimra', 'nimra_g');
  const P = await signup('+923260000044', 'Pari', 'pari_g');
  const { chat: g } = await chats.createGroup(O.id, { title: 'Guard test', member_ids: [M.id, N.id, P.id] });
  const mn = await chats.getOrCreatePrivate(P.id, N.id);
  const ad = await messages.sendMessage(N.id, mn.id, { text: 'cheap followers at https://spam-followers.pk' });

  // links can no longer slip in through "forward"
  await chats.updateGroup(O.id, g.id, { anti_links: true });
  await rejects(messages.forwardMessages(P.id, { from_chat_id: mn.id, message_ids: [ad.id], to_chat_ids: [g.id] }), 'no_links');
  await chats.updateGroup(O.id, g.id, { anti_links: false, anti_forward: true, anti_mentions: true, guard_penalty: 'mute', raid_shield: true });
  const hi = await messages.sendMessage(N.id, mn.id, { text: 'hello' });
  await rejects(messages.forwardMessages(P.id, { from_chat_id: mn.id, message_ids: [hi.id], to_chat_ids: [g.id] }), 'no_forwards');
  const info = await chats.getChat(O.id, g.id);
  assert.equal(info.guard_penalty, 'mute');
  assert.equal(info.anti_forward, true);

  // 3rd warning in a day → muted for 24 h; the admin log shows it
  await assert.rejects(messages.sendMessage(M.id, g.id, { text: '@aaa @bbb @ccc @ddd @eee @fff' }), /warning 1 of 3/);
  await assert.rejects(messages.sendMessage(M.id, g.id, { text: '@aaa @bbb @ccc @ddd @eee @fff' }), /warning 2 of 3/);
  await assert.rejects(messages.sendMessage(M.id, g.id, { text: '@aaa @bbb @ccc @ddd @eee @fff' }), /muted in this group for 24 hours/);
  await rejects(messages.sendMessage(M.id, g.id, { text: 'hi' }), 'restricted');
  const log = await chats.listEvents(O.id, g.id);
  assert.ok(log.some((e) => e.action === 'guard_muted' && e.target.id === M.id));
  assert.equal(log.filter((e) => e.action === 'guard_blocked' && e.target.id === M.id).length, 3);
  await messages.sendMessage(O.id, g.id, { text: '@aaa @bbb @ccc @ddd @eee @fff admins are never limited' });

  // "remove" penalty
  await chats.updateGroup(O.id, g.id, { guard_penalty: 'remove' });
  for (let i = 0; i < 2; i += 1) await rejects(messages.sendMessage(N.id, g.id, { text: '@a1a @b1b @c1c @d1d @e1e @f1f' }), 'mentions');
  await assert.rejects(messages.sendMessage(N.id, g.id, { text: '@a1a @b1b @c1c @d1d @e1e @f1f' }), /removed from the group/);
  assert.equal((await db.one('SELECT count(*)::int AS n FROM chat_members WHERE chat_id = $1 AND user_id = $2', [g.id, N.id])).n, 0);

  // raid shield: the 10th join within a minute switches on the human check
  const code = (await chats.getChat(O.id, g.id)).invite_code;
  let last;
  for (let i = 0; i < 10; i += 1) {
    const u = await signup(`+9232600005${String(i).padStart(2, '0')}`, `Raider${i}`);
    last = await chats.joinByInvite(u.id, code);
  }
  assert.equal(last.needs_captcha, true);
  assert.equal((await chats.getChat(O.id, g.id)).join_captcha, true);
  assert.equal((await db.one(`SELECT count(*)::int AS n FROM messages WHERE chat_id = $1 AND meta->>'event' = 'raid_shield'`, [g.id])).n, 1);
});

test('removed members stay out until unbanned; admin panel has full control of a group', async () => {
  const { hashPassword } = require('../src/utils/crypto'); // eslint-disable-line global-require
  const ctl = require('../src/services/admincontrol.service'); // eslint-disable-line global-require
  const stickers = require('../src/services/sticker.service'); // eslint-disable-line global-require
  const root = await db.one(`INSERT INTO admins (email, password_hash, name, role) VALUES ('rootp@example.com', $1, 'Root', 'super_admin') RETURNING *`, [hashPassword('x-very-long-password')]);
  const O = await signup('+923260000061', 'Omar', 'omar_b');
  const S = await signup('+923260000062', 'Saba', 'saba_b');
  const T = await signup('+923260000063', 'Talha', 'talha_b');
  const { chat: g } = await chats.createGroup(O.id, { title: 'Ban test', member_ids: [S.id, T.id] });
  const code = (await chats.getChat(O.id, g.id)).invite_code;

  // removed → can't come back by link; unban → can
  await chats.removeMember(O.id, g.id, S.id);
  await rejects(chats.joinByInvite(S.id, code), 'banned_from_chat');
  const list = await chats.listBanned(O.id, g.id);
  assert.equal(list.length, 1);
  assert.equal(list[0].user.id, S.id);
  await rejects(chats.listBanned(T.id, g.id), 'not_admin');
  await chats.unbanMember(O.id, g.id, S.id);
  await chats.joinByInvite(S.id, code);

  // an admin adding a removed person brings them back (and unbans them)
  await chats.removeMember(O.id, g.id, S.id);
  const added = await chats.addMembers(O.id, g.id, [S.id]);
  assert.deepEqual(added.added, [S.id]);
  assert.equal(await chats.isBanned(g.id, S.id), false);

  // admin panel: settings, admins, removal, unban, invite reset, notices
  const d = await ctl.groupDetail(g.id);
  assert.equal(d.settings.anti_links, false);
  assert.equal(d.counts.members, 3);
  await ctl.setGroupSettings(root, g.id, { anti_links: true, raid_shield: true, slow_mode_sec: 30, guard_penalty: 'mute', banned_words: ['Scam'] });
  const d2 = await ctl.groupDetail(g.id);
  assert.equal(d2.settings.anti_links, true);
  assert.equal(d2.settings.slow_mode_sec, 30);
  assert.deepEqual(d2.settings.banned_words, ['scam']);
  await rejects(ctl.setGroupSettings(root, g.id, { slow_mode_sec: 7 }), 'invalid_input');
  await rejects(ctl.setGroupSettings(root, g.id, { signatures: true }), 'invalid_input'); // channels only

  await ctl.setGroupRole(root, g.id, T.id, 'admin');
  assert.equal((await chats.getMembers(O.id, g.id)).find((m) => m.user.id === T.id).role, 'admin');
  await rejects(ctl.setGroupRole(root, g.id, O.id, 'member'), 'no_rights');
  await ctl.setGroupRole(root, g.id, T.id, 'member');

  await require('../src/services/admin.service').removeGroupMember(root, g.id, S.id); // eslint-disable-line global-require
  await rejects(chats.joinByInvite(S.id, code), 'banned_from_chat');
  assert.equal((await ctl.groupDetail(g.id)).banned[0].reason, 'admin_panel');
  await ctl.unbanGroupMember(root, g.id, S.id);

  const fresh = await ctl.resetInvite(root, g.id);
  assert.notEqual(fresh.invite_code, code);
  await rejects(chats.joinByInvite(S.id, code), 'invite_invalid');

  await ctl.postNotice(root, g.id, { text: 'Please keep it friendly' });
  assert.equal((await db.one(`SELECT count(*)::int AS n FROM messages WHERE chat_id = $1 AND meta->>'event' = 'team_notice'`, [g.id])).n, 1);
  await ctl.noticeUser(root, T.id, { title: 'Hello from the team', text: 'Welcome!' });
  assert.equal((await db.one("SELECT count(*)::int AS n FROM notices WHERE user_id = $1 AND title = 'Hello from the team'", [T.id])).n, 1);
  assert.ok((await db.one("SELECT count(*)::int AS n FROM admin_logs WHERE admin_id = $1", [root.id])).n >= 8, 'every action is in the activity log');

  // sticker packs: switch off / Plus-only by hand
  await stickers.ensureOfficialPacks();
  const packs = await ctl.listStickerPacks({});
  const free = packs.find((p) => p.official && !p.premium);
  await ctl.updateStickerPack(root, free.id, { disabled: true });
  assert.ok(!(await stickers.myPacks(T.id)).some((p) => p.id === free.id), 'switched-off pack is gone for users');
  await ctl.updateStickerPack(root, free.id, { disabled: false, premium: true });
  await stickers.ensureOfficialPacks(); // a restart keeps the admin's choice
  assert.equal((await ctl.listStickerPacks({})).find((p) => p.id === free.id).premium, true);
  await rejects(ctl.deleteStickerPack(root, free.id), 'official_pack');
  await ctl.updateStickerPack(root, free.id, { premium: false });
  assert.ok(Array.isArray(await ctl.listStories({})));
  assert.ok(Array.isArray(await ctl.listMedia({ kind: 'image' })));
});

test('admin panel: server status, message search (groups only), a user’s groups, spam clean-up, bots', async () => {
  const { hashPassword } = require('../src/utils/crypto'); // eslint-disable-line global-require
  const ctl = require('../src/services/admincontrol.service'); // eslint-disable-line global-require
  const root = await db.one(`INSERT INTO admins (email, password_hash, name, role) VALUES ('rootq2@example.com', $1, 'Root', 'super_admin') RETURNING *`, [hashPassword('x-very-long-password')]);
  const st = await ctl.systemStatus();
  assert.equal(typeof st.otp_dev_mode, 'boolean');
  assert.ok(st.memory.total > 0);

  const O = await signup('+923260000071', 'Owner', 'owner_s');
  const X = await signup('+923260000072', 'Xspam', 'xspam_s');
  const { chat: g } = await chats.createGroup(O.id, { title: 'Search me', member_ids: [X.id] });
  await messages.sendMessage(X.id, g.id, { text: 'buy cheap followers now' });
  const dm = await chats.getOrCreatePrivate(O.id, X.id);
  await messages.sendMessage(X.id, dm.id, { text: 'cheap followers private' });
  const found = await ctl.searchMessages({ q: 'cheap followers' });
  assert.equal(found.length, 1, 'private chats are never searched');
  assert.equal(found[0].chat.id, g.id);
  await rejects(ctl.searchMessages({ q: 'a' }), 'invalid_input');
  assert.equal((await ctl.searchMessages({ user_id: X.id })).length, 1);

  const theirs = await ctl.userChats(X.id);
  assert.equal(theirs.length, 1);
  assert.equal(theirs[0].sent, 1);
  const purged = await ctl.purgeUser(root, X.id, { remove_from_groups: true });
  assert.equal(purged.messages_deleted, 1);
  assert.equal(purged.removed_from, 1);
  assert.equal((await ctl.searchMessages({ q: 'cheap followers' })).length, 0);
  await rejects(chats.joinByInvite(X.id, (await chats.getChat(O.id, g.id)).invite_code), 'banned_from_chat');
  assert.ok((await db.one('SELECT text FROM messages WHERE chat_id = $1 ORDER BY id DESC LIMIT 1', [dm.id])).text.includes('private'), 'private chat untouched');

  const made = await bots.createBot(O.id, { name: 'Spam bot', username: 'spammy_test_bot' });
  const botId = made.bot ? made.bot.id : made.id;
  const bd = await ctl.botDetail(botId);
  assert.equal(bd.system, false);
  await ctl.deleteBotAdmin(root, botId);
  assert.equal((await ctl.botDetail(botId)).deleted, true);
  const forge = await db.one("SELECT id FROM users WHERE lower(username) = 'botforge'");
  if (forge) await rejects(ctl.deleteBotAdmin(root, forge.id), 'system_bot');
});

async function nextBotReply(chatId, botId, afterId) {
  for (let i = 0; i < 40; i += 1) {
    const row = await db.one(
      'SELECT * FROM messages WHERE chat_id = $1 AND sender_id = $2 AND id > $3 ORDER BY id LIMIT 1',
      [chatId, botId, afterId],
    );
    if (row) return row;
    await flush(75);
  }
  assert.fail(`No bot reply in chat ${chatId} after message ${afterId}`);
}

async function sendToBot(userId, chatId, botId, text) {
  const sent = await messages.sendMessage(userId, chatId, { text });
  return nextBotReply(chatId, botId, sent.id);
}

test('BotForge transfer callback revokes the key and detaches the webhook; owner can emergency reset', async () => {
  const owner = await signup('+12025550110', 'Handoff Owner', 'handoff_owner_p');
  const recipient = await signup('+12025550111', 'Handoff Recipient', 'handoff_recipient_p');
  const created = await bots.createBot(owner.id, { name: 'Handoff fixture', username: 'handoff_fixture_bot' });
  const bot = created.bot.id;
  await bots.callMethod(created.token, 'webhook.set', { url: 'https://provider.invalid/hook', secret_token: 'fixture' });
  const forge = await botfather.ensure();
  const chat = await chats.getOrCreatePrivate(owner.id, forge);
  const pick = await sendToBot(owner.id, chat.id, forge, '/transfer');
  assert.equal(pick.reply_markup?.inline_keyboard[0][0].callback_data, `xfer:${bot}`);
  await bots.pressButton(owner.id, pick.id, { data: `xfer:${bot}` });
  assert.match((await nextBotReply(chat.id, forge, pick.id)).text, /Who should own/);
  const confirm = await sendToBot(owner.id, chat.id, forge, '@handoff_recipient_p');
  assert.match(confirm.text, /@handoff_recipient_p/);
  assert.equal(confirm.reply_markup?.inline_keyboard[0][0].callback_data, `xferyes:${bot}`);
  await bots.pressButton(owner.id, confirm.id, { data: `xferyes:${bot}` });
  assert.match((await nextBotReply(chat.id, forge, confirm.id)).text, /belongs to its new owner/);
  const recipientChat = await chats.getOrCreatePrivate(recipient.id, forge);
  assert.match((await nextBotReply(recipientChat.id, forge, 0)).text, /Settings → My bots.*New key/);
  assert.deepEqual(await db.one('SELECT owner_id, webhook_url, webhook_secret FROM bots WHERE user_id = $1', [bot]),
    { owner_id: recipient.id, webhook_url: null, webhook_secret: null });
  await rejects(bots.callMethod(created.token, 'me'), 'invalid_token');
  await rejects(bots.regenerateToken(owner.id, bot), 'bot_not_found');
  const first = await bots.regenerateToken(recipient.id, bot);
  await bots.callMethod(first.token, 'webhook.set', { url: 'https://provider.invalid/hook', secret_token: 'fixture' });
  const emergency = await bots.regenerateToken(recipient.id, bot, { disconnect: true });
  assert.equal((await bots.callMethod(emergency.token, 'webhook.info')).url, '');
  assert.equal((await db.one('SELECT webhook_secret FROM bots WHERE user_id = $1', [bot])).webhook_secret, null);
  await rejects(bots.callMethod(first.token, 'me'), 'invalid_token');
});

test('HushaviaCodes sends generic offline notification while authorized chat keeps the code', async (t) => {
  require('../src/realtime/socket');
  const push = require('../src/services/push.service');
  const calls = [];
  t.mock.method(push, 'sendToUsers', async (_ids, notice, data) => { calls.push({ notice, data }); });
  const sys = require('../src/services/sysbots.service');
  const id = await sys.ensureOne('login');
  const code = '314159'; // synthetic fixture; never printed or sent to a provider
  await sys.sendLoginCode(B.id, code, '127.0.0.1');
  for (let i = 0; i < 40 && !calls.some((c) => c.data.security_notice); i += 1) await flush(50);
  const safe = calls.find((c) => c.data.security_notice);
  assert.ok(safe);
  assert.equal(safe.notice.body, 'New security alert');
  assert.equal(JSON.stringify(calls).includes(code), false);
  const chat = await chats.getOrCreatePrivate(B.id, id);
  const { messages: rows } = await messages.listMessages(B.id, chat.id, {});
  assert.equal(rows.some((r) => r.meta?.security_notice && r.text.includes(code)), true);
});

test('Play bot profile preserves balances and rejects stale Plus purchase callbacks', async (t) => {
  const config = require('../src/config');
  const original = config.playBotProfile;
  t.after(() => { config.playBotProfile = original; });
  config.playBotProfile = true;
  const sys = require('../src/services/sysbots.service');
  const wallet = await sys.ensureOne('wallet');
  const plus = await sys.ensureOne('plus');
  const wc = await chats.getOrCreatePrivate(B.id, wallet);
  const pc = await chats.getOrCreatePrivate(B.id, plus);
  const before = await db.one('SELECT coins, premium_until FROM users WHERE id = $1', [B.id]);
  const stale = await sys.say('plus', pc.id, 'Pay coins for a plan?', [[{ text: 'Pay now', callback_data: 'buy:1' }]]);
  const { messages: history } = await messages.listMessages(B.id, pc.id, {});
  assert.equal(history.find((m) => m.id === stale.id).reply_markup, null);
  await bots.pressButton(B.id, stale.id, { data: 'buy:1' });
  assert.match((await nextBotReply(pc.id, plus, stale.id)).text, /Your coins/);
  assert.match((await sendToBot(B.id, wc.id, wallet, '/deposit')).text, /show your balance/);
  assert.deepEqual(await db.one('SELECT coins, premium_until FROM users WHERE id = $1', [B.id]), before);
});

test('ButtonsBot calendar rejects rollover and invalid meridiem', () => {
  const { parseTime } = require('../src/services/buttonbot.service');
  const now = new Date('2026-12-01T18:00:00Z');
  for (const input of ['31.02 09:00', '00.12 09:00', '12.13 09:00', 'today 12.12 09:00', '13:00 pm', '00:00 am', '24:00', '12:60']) {
    assert.equal(parseTime(input, now), null, input);
  }
  assert.equal(parseTime('29.02.2028 9:00 am', now).toISOString(), '2028-02-29T04:00:00.000Z');
  assert.equal(parseTime('tomorrow 12:00 am', now).toISOString(), '2026-12-01T19:00:00.000Z');
});


test('SupportBot input survives a fresh worker, and SpamBot deduplicates appeals and receives replies', async () => {
  const sys = require('../src/services/sysbots.service');
  const support = require('../src/services/support.service');
  const { execFile } = require('node:child_process');
  const run = require('node:util').promisify(execFile);
  const requester = await signup('+12025550112', 'Support Requester');
  const appellant = await signup('+12025550113', 'Spam Appellant');
  const bot = await sys.ensureOne('support');
  const chat = await chats.getOrCreatePrivate(requester.id, bot);
  const prior = await support.createTicket(requester.id, { subject: 'Existing request', message: 'First ticket', device: sys.TAG });
  assert.match((await sendToBot(requester.id, chat.id, bot, '/new')).text, /write your new question/);
  await run(process.execPath, ['-e', `
    const sys = require('./src/services/sysbots.service');
    const messages = require('./src/services/message.service');
    require('./src/services/bot.service');
    const db = require('./src/db');
    (async () => {
      const bot = await sys.ensureOne('support');
      const chat = await require('./src/services/chat.service').getOrCreatePrivate(${requester.id}, bot);
      const sent = await messages.sendMessage(${requester.id}, chat.id, { text: 'New request after restart' });
      for (let i = 0; i < 50; i += 1) {
        const reply = await db.one('SELECT text FROM messages WHERE chat_id = $1 AND sender_id = $2 AND id > $3 ORDER BY id LIMIT 1',
          [chat.id, bot, sent.id]);
        if (reply) {
          require('node:assert/strict').match(reply.text, /Request #\\d+ received/);
          await db.close();
          return;
        }
        await new Promise((r) => setTimeout(r, 50));
      }
      process.exitCode = 1;
      await db.close();
    })().catch(async (err) => { console.error(err); process.exitCode = 1; await db.close(); });
  `], { cwd: path.join(__dirname, '..'), timeout: 10000 });
  const fresh = await db.one('SELECT id FROM support_tickets WHERE user_id = $1 AND subject = $2', [requester.id, 'New request after restart']);
  assert.ok(fresh);
  assert.notEqual(fresh.id, prior.ticket.id);
  const status = await sendToBot(requester.id, chat.id, bot, '/status');
  const action = `reply:${prior.ticket.id}`;
  assert.ok(status.reply_markup?.inline_keyboard.flat().some((b) => b.callback_data === action));
  await bots.pressButton(requester.id, status.id, { data: action });
  assert.match((await nextBotReply(chat.id, bot, status.id)).text, /Type your reply/);
  const reply = 'Reply to the older request';
  assert.match((await sendToBot(requester.id, chat.id, bot, reply)).text, new RegExp(`Added to request #${prior.ticket.number}`));
  assert.equal((await db.one('SELECT ticket_id FROM support_messages WHERE text = $1', [reply])).ticket_id, prior.ticket.id);
  await rejects(support.userReply(appellant.id, prior.ticket.id, { text: 'Not mine' }), 'ticket_not_found');

  const spam = await sys.ensureOne('spam');
  const appealChat = await chats.getOrCreatePrivate(appellant.id, spam);
  await db.query("UPDATE users SET restricted_until = now() + interval '1 hour', restrict_reason = 'fixture' WHERE id = $1", [appellant.id]);
  const firstAppeal = await sendToBot(appellant.id, appealChat.id, spam, '/appeal Please check the restriction');
  assert.match(firstAppeal.text, /answer here/);
  const duplicate = await sendToBot(appellant.id, appealChat.id, spam, '/appeal Please review this again');
  const tickets = await db.many("SELECT id, number FROM support_tickets WHERE user_id = $1 AND device = 'spam-bot'", [appellant.id]);
  assert.equal(tickets.length, 1);
  assert.match(duplicate.text, new RegExp(`Appeal #${tickets[0].number} is already in review`));
  const admin = await db.one("INSERT INTO admins (email, name, role, password_hash) VALUES ('fixture@example.invalid','Fixture','super_admin','fixture') RETURNING id");
  await support.adminReply(admin, tickets[0].id, { text: 'Reviewed the fixture', status: 'resolved' });
  assert.match((await nextBotReply(appealChat.id, spam, duplicate.id)).text, /Reviewed the fixture/);
  assert.match((await sendToBot(appellant.id, appealChat.id, spam, '/status')).text, new RegExp(`Appeal #${tickets[0].number}.*Solved`));
  assert.equal((await db.one("SELECT restricted_until > now() AS limited FROM users WHERE id = $1", [appellant.id])).limited, true);
});

test('SupportBot suggests a matching FAQ answer before filing a new request', async () => {
  const sys = require('../src/services/sysbots.service'); // eslint-disable-line global-require
  const hits = await sys.suggestAnswers('My login code did not arrive, where is the code?');
  assert.ok(hits.length >= 1, 'a clear question finds an answer');
  assert.match(hits[0].q, /login code/i);
  assert.equal((await sys.suggestAnswers('hello')).length, 0, 'small talk finds nothing');
});
