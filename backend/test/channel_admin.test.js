'use strict';

/** REST integration against a throwaway local PostgreSQL database. */
const assert = require('node:assert/strict');
const { execFile } = require('node:child_process');
const { once } = require('node:events');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { promisify } = require('node:util');

const dbUrl = process.env.TEST_DATABASE_URL || 'postgres://chat:chat@127.0.0.1:5432/chatapp_test';
const testDatabase = new URL(dbUrl);
assert.ok(['localhost', '127.0.0.1', '[::1]'].includes(testDatabase.hostname)
  && testDatabase.pathname.endsWith('_test'), 'use a disposable local *_test database');
process.env.DATABASE_URL = dbUrl;
process.env.OTP_DEV_MODE = 'true';
const uploads = fs.mkdtempSync(path.join(os.tmpdir(), 'channel-admin-'));
process.env.UPLOAD_DIR = uploads;

const db = require('../src/db');
const { createApp } = require('../src/app');
const settings = require('../src/services/settings.service');
const rateLimit = require('../src/utils/rateLimit');
const sysbots = require('../src/services/sysbots.service');
const buttonbot = require('../src/services/buttonbot.service');
const schema = fs.readFileSync(path.join(__dirname, '../src/db/schema.sql'), 'utf8');

let server, base, owner, publisher, writer, moderator, reader, guest, channel, invite;
const run = promisify(execFile);
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO7+X1sAAAAASUVORK5CYII=', 'base64');

async function call(user, method, route, body, status = 200) {
  const headers = user ? { Authorization: `Bearer ${user.access_token}` } : {};
  if (body !== undefined && !(body instanceof FormData)) headers['Content-Type'] = 'application/json';
  const result = await fetch(base + '/api' + route, {
    method, headers, body: body instanceof FormData ? body : body === undefined ? undefined : JSON.stringify(body),
  });
  if (!result.headers.get('content-type')?.includes('application/json')) {
    assert.equal(result.status, status, route);
    return { result, bytes: Buffer.from(await result.arrayBuffer()) };
  }
  const json = await result.json();
  assert.equal(result.status, status, `${method} ${route}: ${JSON.stringify(json)}`);
  return json;
}

async function signup(n, name) {
  rateLimit.reset();
  const phone = `+12025550${String(100 + n)}`;
  const otp = await call(null, 'POST', '/auth/otp/request', { phone });
  const session = await call(null, 'POST', '/auth/otp/verify', { phone, code: otp.dev_code, device: { name: 'Fixture' } });
  await call(session, 'PATCH', '/me', { first_name: name });
  return session;
}

function role(member, rights) {
  return call(owner, 'PUT', `/chats/${channel}/members/${member.user.id}/role`, { role: 'admin', rights });
}

async function shouldEventually(fn) {
  for (let i = 0; i < 30; i += 1) {
    const value = await fn();
    if (value) return value;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  assert.fail('operation did not finish');
}

async function worker(crash) {
  const command = `
    const db = require('./src/db');
    const service = require('./src/services/message.service');
    const actual = db.tx;
    if (process.argv[1] === 'before') db.tx = (fn) => actual(async (c) => {
      await fn(c);
      process.exit(71);
    });
    if (process.argv[1] === 'after') db.tx = async (fn) => {
      await actual(fn);
      process.exit(72);
    };
    service.runDueScheduled().then(async (n) => {
      await db.close();
      console.log(n);
    }, (e) => { console.error(e); process.exit(1); });
  `;
  return run(process.execPath, ['-e', command, crash || 'no'], { cwd: path.join(__dirname, '..'), timeout: 15000 });
}

test.before(async () => {
  await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
  await db.query(schema);
  settings.clearCache();
  server = createApp().listen(0, '127.0.0.1');
  await once(server, 'listening');
  base = `http://127.0.0.1:${server.address().port}`;
  const people = [];
  for (const [i, name] of ['Owner', 'Publisher', 'Writer', 'Moderator', 'Reader', 'Guest'].entries()) {
    people.push(await signup(i, name));
  }
  [owner, publisher, writer, moderator, reader, guest] = people;
  const created = await call(owner, 'POST', '/chats/channel', { title: 'Fixture Channel' });
  channel = (created.chat || created).id;
  const inv = await call(owner, 'POST', `/chats/${channel}/invites`, {});
  invite = inv.code;
  for (const member of [publisher, writer, moderator, reader]) {
    await call(member, 'POST', `/chats/invite/${invite}/join`, {});
  }
  await role(publisher, { post_messages: true, change_info: false, invite_users: false });
  await role(writer, { post_messages: false, change_info: false, invite_users: false });
  await role(moderator, { post_messages: false, change_info: false, invite_users: true, ban_users: true });
});

test.after(async () => {
  if (server) {
    server.close();
    server.closeAllConnections();
  }
  await db.close();
  fs.rmSync(uploads, { recursive: true, force: true });
});

test('channel join approval, moderator invite rights, and owner-only earnings use existing REST permissions', async () => {
  const route = `/chats/${channel}`;
  await call(moderator, 'PATCH', route, { join_approval: true }, 403);
  await call(owner, 'PATCH', route, { signatures: true, join_approval: true });
  assert.equal((await call(guest, 'POST', `/chats/invite/${invite}/join`, {})).requested, true);
  assert.equal((await call(publisher, 'GET', route + '/join-requests', undefined, 403)).error.code, 'no_right');
  assert.equal((await call(moderator, 'GET', route + '/join-requests'))[0].user.id, guest.user.id);
  await call(moderator, 'POST', `${route}/join-requests/${guest.user.id}/approve`, {});
  assert.equal((await call(guest, 'GET', route)).id, channel);
  assert.equal((await call(owner, 'GET', route + '/monetization')).eligible, false);
  await call(moderator, 'GET', route + '/monetization', undefined, 403);
  await call(moderator, 'POST', route + '/subscription', { price: 5 }, 403);
  await call(moderator, 'POST', route + '/ads', { off: true }, 403);
  await settings.update({
    monetize_min_subscribers: 0, monetize_min_days: 0, monetize_min_posts: 0,
    monetize_min_avg_views: 0, monetize_require_2fa: false,
  }, null);
  await call(owner, 'PUT', route + '/username', { username: 'channel_fixture' });
  assert.equal((await call(owner, 'POST', route + '/monetization', { on: true })).monetized, true);
  assert.equal((await call(owner, 'POST', route + '/subscription', { price: 5 })).sub_price, 5);
  assert.equal((await call(owner, 'POST', route + '/ads', { off: true })).ads_off, true);
  await settings.update({ feature_coins: false }, null);
  await call(owner, 'POST', route + '/subscription', { price: 10 }, 403);
  await settings.update({ feature_coins: true }, null);
});

test('review a Button Maker photo and inert buttons, preserve it through return, decline and revision', async () => {
  const route = `/chats/${channel}`;
  const form = new FormData();
  form.set('kind', 'image');
  form.set('file', new Blob([PNG], { type: 'image/png' }), 'fixture.png');
  const media = await call(writer, 'POST', '/media', form);
  const bot = await sysbots.ensureOne('buttons');
  const botChat = await call(writer, 'POST', '/chats/private', { user_id: bot });
  // Seed the already composed bot draft; the final callback uses the same REST endpoint as Android.
  const buttons = { inline_keyboard: [[{ text: 'Details', url: 'https://example.invalid/details' }, { text: 'Code', copy_text: { text: 'FIXTURE' } }]] };
  await db.query('INSERT INTO buttonbot_state (user_id, data) VALUES ($1, $2)', [writer.user.id, {
    step: 'ready', post: { type: 'image', media_id: media.id, text: 'Complete first caption' }, markup: buttons,
  }]);
  await buttonbot.onCallback(writer.user.id, botChat.id, 'bb:pub');
  const picker = (await call(writer, 'GET', `/chats/${botChat.id}/messages`)).messages
    .find((m) => m.reply_markup?.inline_keyboard.flat().some((b) => b.callback_data === `bb:to:${channel}`));
  assert.ok(picker);
  await call(writer, 'POST', `/messages/${picker.id}/callback`, { data: `bb:to:${channel}` });
  const entry = await shouldEventually(async () => (await call(publisher, 'GET', route + '/queue')).posts[0]);
  const draft = `${route}/queue/${entry.id}`;
  let preview = await call(publisher, 'GET', draft);
  assert.equal(preview.text, 'Complete first caption');
  assert.equal(preview.author.id, writer.user.id);
  assert.deepEqual(preview.buttons[0].map((b) => [b.text, b.url, b.copy_text]),
    [['Details', 'https://example.invalid/details', null], ['Code', null, 'FIXTURE']]);
  const file = preview.media.url.slice(4);
  const downloaded = await call(publisher, 'GET', file);
  assert.deepEqual(downloaded.bytes, PNG);
  assert.equal(downloaded.result.headers.get('cache-control'), 'no-store');
  assert.equal(downloaded.result.headers.get('content-type'), 'image/png');
  assert.deepEqual((await call(moderator, 'GET', route + '/queue')).posts, []);
  await call(moderator, 'GET', draft, undefined, 404);
  await call(moderator, 'GET', file, undefined, 404);
  await call(reader, 'GET', file, undefined, 403);
  await call(publisher, 'GET', `/media/${media.id}`, undefined, 404);
  await call(writer, 'POST', draft + '/publish', { revision: preview.revision }, 403);
  await call(publisher, 'POST', draft + '/review', { status: 'returned', reason: '   ' }, 400);
  await call(publisher, 'POST', draft + '/review', { revision: preview.revision, status: 'returned', reason: 'Expand the caption' });
  preview = await call(writer, 'GET', draft);
  assert.equal(preview.status, 'returned');
  assert.equal(preview.review_reason, 'Expand the caption');
  assert.equal(preview.media.id, media.id);
  await call(publisher, 'POST', draft + '/publish', { revision: preview.revision }, 409);
  await call(writer, 'PATCH', draft, { revision: preview.revision, text: 'Expanded caption' });
  preview = await call(publisher, 'GET', draft);
  await call(publisher, 'POST', draft + '/review', { revision: preview.revision, status: 'declined', reason: 'Use final wording' });
  preview = await call(writer, 'GET', draft);
  assert.equal(preview.status, 'declined');
  assert.equal(preview.review_reason, 'Use final wording');
  assert.equal((await call(reader, 'GET', route + '/messages')).messages.filter((m) => m.type !== 'system').length, 0);
  await call(writer, 'PATCH', draft, { revision: preview.revision, text: 'Final caption' });
  await call(publisher, 'POST', draft + '/publish', { revision: preview.revision }, 409);
  preview = await call(publisher, 'GET', draft);
  const published = await call(publisher, 'POST', draft + '/publish', { revision: preview.revision });
  assert.equal(published.author_signature, 'Writer');
  assert.equal(published.text, 'Final caption');
  assert.equal(published.media.id, media.id);
  assert.deepEqual(published.reply_markup, buttons);
  await call(publisher, 'GET', file, undefined, 404);
  assert.deepEqual((await call(publisher, 'GET', route + '/queue')).posts, []);
});

test('shared channel schedule edits, permission failure, reschedule and retry across interrupted workers', async () => {
  rateLimit.reset();
  const route = `/chats/${channel}`;
  const future = new Date(Date.now() + 3600000).toISOString();
  const queued = await call(publisher, 'POST', route + '/messages', { text: 'Scheduled original', schedule_at: future });
  const id = queued.scheduled.id;
  const item = `${route}/scheduled/${id}`;
  let [row] = await call(owner, 'GET', route + '/scheduled');
  assert.equal(row.author.id, publisher.user.id);
  assert.deepEqual(await call(moderator, 'GET', route + '/scheduled'), []);
  await call(moderator, 'PATCH', item, { text: 'Denied' }, 404);
  const group = await call(owner, 'POST', '/chats/group', { title: 'Private schedule fixture', member_ids: [publisher.user.id] });
  const groupRoute = `/chats/${(group.chat || group).id}`;
  const own = await call(publisher, 'POST', groupRoute + '/messages', { text: 'Private to author', schedule_at: future });
  assert.deepEqual(await call(owner, 'GET', groupRoute + '/scheduled'), []);
  await call(owner, 'DELETE', `${groupRoute}/scheduled/${own.scheduled.id}`, undefined, 404);
  row = await call(owner, 'PATCH', item, { text: 'Scheduled edited', revision: row.revision });
  await call(owner, 'PATCH', item, { text: 'Stale', revision: row.revision - 1 }, 409);
  await call(owner, 'PATCH', item, { schedule_at: new Date(Date.now() + 1800000).toISOString(), revision: row.revision });
  await role(publisher, { post_messages: false, change_info: false, invite_users: false });
  await db.query("UPDATE scheduled_messages SET send_at = now() - interval '1 minute' WHERE id = $1", [id]);
  await worker();
  [row] = await call(owner, 'GET', route + '/scheduled');
  assert.equal(row.status, 'failed');
  assert.match(row.error, /approval|permission/i);
  await call(owner, 'PATCH', item, { retry: true, revision: row.revision }, 403);
  await role(publisher, { post_messages: true, change_info: false, invite_users: false });
  row = await call(owner, 'PATCH', item, { retry: true, revision: row.revision });
  assert.equal(row.status, 'pending');
  assert.equal(row.error, null);
  await assert.rejects(worker('before'), (e) => e.code === 71);
  const visible = async () => (await call(reader, 'GET', route + '/messages')).messages.filter((m) => m.text === 'Scheduled edited');
  assert.deepEqual(await visible(), []);
  assert.equal((await call(owner, 'GET', route + '/scheduled'))[0].status, 'pending');
  await Promise.all([worker(), worker()]);
  assert.equal((await visible()).length, 1);
  const committed = await db.one('SELECT status, message_id FROM scheduled_messages WHERE id = $1', [id]);
  assert.deepEqual(committed, { status: 'sent', message_id: (await visible())[0].id });
  assert.deepEqual(await call(owner, 'GET', route + '/scheduled'), []);

  const after = await call(publisher, 'POST', route + '/messages', { text: 'Committed before shutdown', schedule_at: future });
  await db.query('UPDATE scheduled_messages SET send_at = now() WHERE id = $1', [after.scheduled.id]);
  await assert.rejects(worker('after'), (e) => e.code === 72);
  await worker();
  const delivered = (await call(reader, 'GET', route + '/messages')).messages.filter((m) => m.text === 'Committed before shutdown');
  assert.equal(delivered.length, 1);
  assert.deepEqual(await db.one('SELECT status, message_id FROM scheduled_messages WHERE id = $1', [after.scheduled.id]),
    { status: 'sent', message_id: delivered[0].id });
});

test('migration reconciles old sent claims with confirmed messages and exposes interrupted claims', async () => {
  const route = `/chats/${channel}`;
  const old = await db.one(`INSERT INTO scheduled_messages (chat_id, sender_id, payload, send_at, status)
    VALUES ($1, $2, '{"text":"old"}', now(), 'sent') RETURNING id`, [channel, owner.user.id]);
  const posted = await call(owner, 'POST', route + '/messages', { text: 'Old message', client_id: `sched-${old.id}` });
  const missing = await db.one(`INSERT INTO scheduled_messages (chat_id, sender_id, payload, send_at, status)
    VALUES ($1, $2, '{"text":"interrupted"}', now(), 'sent') RETURNING id`, [channel, owner.user.id]);
  await db.query(schema);
  assert.deepEqual(await db.one('SELECT status, message_id FROM scheduled_messages WHERE id = $1', [old.id]),
    { status: 'sent', message_id: posted.id });
  const failed = (await call(owner, 'GET', route + '/scheduled')).find((s) => s.id === missing.id);
  assert.equal(failed.status, 'failed');
  assert.match(failed.error, /interrupted/);
});
