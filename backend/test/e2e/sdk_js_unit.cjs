'use strict';
// The Node library without a server: routers, middleware, filters, conversation steps, jobs.
// Run: node test/e2e/sdk_js_unit.cjs  (from backend/)
const assert = require('assert/strict');
const os = require('os');
const fs = require('fs');
const path = require('path');
const lib = require('../../developers/sdk/js');
const { Bot, Router, F, and, or, not, states, FileStorage } = lib;
const { parseDays, nextDaily } = require('../../developers/sdk/js/router');

const KEY = 'hsv_7_' + 'a'.repeat(24);
const CHAT = 500; const USER = 11; const OTHER = 12;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class FakeBot extends Bot {
  constructor(o = {}) { super(KEY, { base: 'http://localhost:9', ...o }); this.sent = []; }
  async call(method, params = {}) { this.sent.push([method, params]); return { id: this.sent.length }; }
}
const msg = (text, { user = USER, kind = 'direct', attachment = null } = {}) => ({ kind: 'message', event_id: 1,
  message: { id: 100, text, conversation: { id: CHAT, kind }, author: { id: user, name: 'Ali' }, attachment } });
const press = (data, user = USER) => ({ kind: 'button_press', event_id: 2,
  press: { id: 'p1', data, message_id: 100, conversation: { id: CHAT, kind: 'direct' }, author: { id: user, name: 'Ali' } } });
const texts = (bot) => bot.sent.filter(([m]) => m === 'message.send').map(([, p]) => p.text);

(async () => {
  // ------------------------------------------------------------- filters
  let bot = new FakeBot();
  bot.message(F.text.lower().startsWith('buy ').and(F.conversation.kind.eq('direct')), (m) => m.answer('buying ' + m.text.slice(4)));
  bot.message(F.attachment.kind.eq('photo'), (m) => m.answer('nice photo'));
  bot.message(F.text.length().gt(20), not(F.text.includes('!')), (m) => m.answer('long'));
  bot.message(/^gold$/i, (m) => m.answer('XAUUSD'));
  bot.message((m) => m.author.id === OTHER, (m) => m.answer('hi other'));
  bot.message(or(F.text.eq('a'), F.text.eq('b')), and(F.author.id.in([USER])), (m) => m.answer('a or b'));
  await bot.process(msg('BUY gold'));
  await bot.process(msg('buy gold', { kind: 'group' }));
  await bot.process(msg('', { attachment: { kind: 'photo', file_id: 'f' } }));
  await bot.process(msg('x'.repeat(25)));
  await bot.process(msg('x'.repeat(25) + '!'));
  await bot.process(msg('GOLD'));
  await bot.process(msg('anything', { user: OTHER }));
  await bot.process(msg('b'));
  assert.deepEqual(texts(bot), ['buying gold', 'nice photo', 'long', 'XAUUSD', 'hi other', 'a or b']);
  const m0 = bot._wrap('message', msg('x'));
  assert.equal(await F.nothing.here.eq(1).check(m0), false);
  assert.equal(await F.missing.eq(undefined).check(m0), true);
  assert.equal(await F.text.check(m0), true);
  assert.equal(await F.attachment.check(m0), false);

  // ------------------------------------------------------------- commands first, routers, middleware
  bot = new FakeBot();
  const order = [];
  bot.use(async (event, next) => {
    order.push('outer');
    if (event.author && event.author.id === 666) return undefined;
    event.lang = 'en';
    return next();
  });
  bot.message((m) => m.answer('any ' + m.lang));
  bot.command('start', (m) => m.answer('start ' + m.args));
  const shop = new Router('shop'); const admin = new Router('admin');
  shop.use(async (e, next) => { order.push('shop'); return next(); });
  admin.use(async (e, next) => {
    order.push('admin');
    if (e.author.id !== OTHER) { await e.answer('admins only'); return undefined; }
    return next();
  });
  admin.command('ban', (m) => m.answer('banned ' + m.args));
  shop.button({ prefix: 'item:' }, (p) => p.edit('item ' + p.data.slice(5)));
  shop.button((p) => p.answer('other'));
  bot.include(shop); shop.include(admin);
  assert.throws(() => admin.include(shop));
  await bot.process(msg('/start hello')); assert.equal(texts(bot).at(-1), 'start hello');
  await bot.process(msg('/ban 99')); assert.equal(texts(bot).at(-1), 'admins only'); assert.deepEqual(order.slice(-3), ['outer', 'shop', 'admin']);
  await bot.process(msg('/ban 99', { user: OTHER })); assert.equal(texts(bot).at(-1), 'banned 99');
  await bot.process(msg('hello')); assert.equal(texts(bot).at(-1), 'any en');
  let n = bot.sent.length; await bot.process(msg('hello', { user: 666 })); assert.equal(bot.sent.length, n);
  await bot.process(press('item:7'));
  assert.equal(bot.sent.at(-2)[0], 'message.edit'); assert.equal(bot.sent.at(-2)[1].text, 'item 7');
  assert.equal(bot.sent.at(-1)[0], 'button.reply'); // answered for the handler
  await bot.process(press('zzz')); assert.equal(bot.sent.at(-1)[1].notice, 'other');
  n = bot.sent.length; await bot.process(press('zzz')); assert.equal(bot.sent.length, n + 1, 'answered once');

  bot = new FakeBot(); const seen = [];
  bot.button('boom', () => { throw new Error('bad'); });
  bot.catch((e, ev) => seen.push([e.message, ev.kind]));
  await bot.process(press('boom'));
  assert.deepEqual(seen, [['bad', 'button_press']]); assert.equal(bot.sent.at(-1)[0], 'button.reply');

  // ------------------------------------------------------------- conversation steps
  const Signup = states('Signup', ['name', 'phone']);
  assert.equal(Signup.name, 'Signup.name');
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'hsv-')), 'states.json');
  for (const storage of [undefined, new FileStorage(file)]) {
    bot = new FakeBot({ storage });
    bot.command('signup', async (m) => { await m.state.set(Signup.name); await m.answer('Your name?'); });
    bot.command('cancel', { state: '*' }, async (m) => { await m.state.clear(); await m.answer('Cancelled'); });
    bot.message({ state: Signup.name }, async (m) => { await m.state.update({ name: m.text }); await m.state.set(Signup.phone); await m.answer('Your phone?'); });
    bot.message(F.text.match(/^\+?\d{10,13}$/), { state: Signup.phone }, async (m) => {
      const d = await m.state.update({ phone: m.text }); await m.state.clear(); await m.answer(`Saved ${d.name} ${d.phone}`);
    });
    bot.message({ state: Signup.phone }, (m) => m.answer('That is not a phone number'));
    bot.message((m) => m.answer('echo ' + m.text));
    for (const [t, u] of [['hello'], ['/signup'], ['Ali'], ['Ahmed', OTHER], ['abc'], ['+923001234567'], ['again'], ['/signup'], ['/cancel'], ['after']]) {
      await bot.process(msg(t, { user: u || USER }));
    }
    assert.deepEqual(texts(bot), ['echo hello', 'Your name?', 'Your phone?', 'echo Ahmed', 'That is not a phone number',
      'Saved Ali +923001234567', 'echo again', 'Your name?', 'Cancelled', 'echo after']);
    if (storage) {
      await bot.state(CHAT, USER).set(Signup.phone); await bot.state(CHAT, USER).update({ name: 'Sara' });
      const [st, data] = await new FileStorage(file).get(`${CHAT}:${USER}`);
      assert.equal(st, 'Signup.phone'); assert.deepEqual(data, { name: 'Sara' });
    }
  }
  // a whole group as the state
  bot = new FakeBot();
  bot.message({ state: Signup }, (m) => m.answer('in signup'));
  bot.message((m) => m.answer('outside'));
  await bot.process(msg('x')); await bot.state(CHAT, USER).set(Signup.phone); await bot.process(msg('y'));
  assert.deepEqual(texts(bot), ['outside', 'in signup']);

  // ------------------------------------------------------------- jobs
  assert.deepEqual([...parseDays('mon-fri')].sort(), [0, 1, 2, 3, 4]);
  assert.deepEqual([...parseDays('fri-mon')].sort(), [0, 4, 5, 6]);
  const fri9pmPk = Date.UTC(2026, 11, 18, 16, 0); // 21:00 in Karachi, a Friday
  assert.equal(new Date(nextDaily(fri9pmPk, 8, 30, 'Asia/Karachi', parseDays('mon-fri'))).toISOString(), '2026-12-21T03:30:00.000Z');
  assert.equal(new Date(nextDaily(fri9pmPk, 22, 0, 'Asia/Karachi', parseDays())).toISOString(), '2026-12-18T17:00:00.000Z');
  // summer time: New York, the day the clocks change (8 March 2026)
  assert.equal(new Date(nextDaily(Date.UTC(2026, 2, 7, 20), 9, 0, 'America/New_York', parseDays())).toISOString(), '2026-03-08T13:00:00.000Z');
  assert.throws(() => new FakeBot().daily('25:00', () => {}));
  assert.throws(() => new FakeBot().daily('08:00', { tz: 'Nowhere/City' }, () => {}));

  bot = new FakeBot(); const ticks = []; const once = []; const fails = [];
  bot.every({ seconds: 1, now: true }, function tick() { ticks.push(1); });
  bot.every({ seconds: 1 }, function broken() { throw new Error('job failed'); });
  bot.catch((e, ev) => fails.push(ev.job));
  bot.startJobs();
  const job = bot.later(0.2, (x) => once.push(x), 'done');
  bot.later(0.2, () => once.push('never')).cancel();
  await sleep(2300);
  bot.stop();
  assert.ok(ticks.length >= 3, String(ticks.length));
  assert.deepEqual(once, ['done']);
  assert.ok(fails.filter((f) => f === 'broken').length >= 2, String(fails));
  assert.equal(job.done, true);
  const db = new Map();
  const redis = { get: async k => db.get(k), set: async (k,v) => db.set(k,v), del: async k => db.delete(k) };
  const store = () => new lib.RedisStorage(redis, 'example');
  const queue = new FakeBot({ storage: store(), concurrency: 2 });
  queue.me = { username: 'test' };
  const done = [];
  queue.message(async m => { await sleep(2); done.push(Number(m.text)); });
  const ids = Array.from({ length: 20 }, (_,i) => i+1);
  queue.call = async (method, { after }) => {
    if (!after) return { events: ids.map(i => ({ ...msg(String(i)), event_id: i })) };
    assert.equal(after,20);
    assert.deepEqual(done,ids);
    queue.stop();
    return {};
  };
  await queue.startPolling();
  const fired = [];
  await queue.schedule('order-1', .01, () => fired.push('original'));
  await queue.state(CHAT, USER).update({ city:'Sydney' });
  const again = new FakeBot({ storage: store() });
  assert.equal((await again.state(CHAT, USER).data()).city,'Sydney');
  await again.schedule('order-1', 90, () => fired.push('restored'));
  again.startJobs();
  await sleep(100);
  again.stop();
  assert.deepEqual(fired,['restored']);
  again.message(async m => { await sleep(5); fired.push(m.text); });
  const hook = num => {
    const raw = Buffer.from(JSON.stringify({ ...msg(String(num)),event_id:num }));
    const sig = 'sha256=' + require('node:crypto').createHmac('sha256','secret').update(raw).digest('hex');
    return again.handleWebhook(raw,sig,'secret');
  };
  await hook(20);
  await Promise.all([hook(21),hook(21)]);
  assert.deepEqual(fired,['restored','21']);
  console.log('PASS Node ordered polling, restart, timer and duplicate hooks');
  console.log('PASS hushavia (node library) routers, middleware, filters, steps, jobs');

  // 0.7: business messages answer as the owner; effects, gifts, paid posts and promotions call the right methods
  {
    const b = new FakeBot();
    const got = [];
    b.businessMessage(F.text.includes('price'), async (m) => { got.push([m.business, m.text]); await m.reply('Rs 25,000'); });
    b.message((m) => { got.push(['message', m.text]); });
    assert.equal(await b.process({ kind: 'business_message', event_id: 9, business_message: { connection: 'conn1', message: {
      id: 77, text: 'price?', conversation: { id: 900, kind: 'direct' }, author: { id: 5, name: 'Buyer' } } } }), true);
    assert.deepEqual(got, [['conn1', 'price?']]);
    const [method, params] = b.sent.at(-1);
    assert.equal(method, 'message.send'); assert.equal(params.business, 'conn1'); assert.equal(params.reply_to, 77); assert.equal(params.to, 900);
    await b.process(msg('hello'));
    assert.deepEqual(got.at(-1), ['message', 'hello']);
    b.sent.length = 0;
    await b.send(CHAT, 'You won!', { effect: 'confetti' });
    await b.sendGift(USER, 20, 'thanks');
    await b.giftBudget();
    await b.sendPaid(CHAT, { fileId: '88' }, 15, 'chart', { payload: 'set-7' });
    await b.sendPaid(CHAT, Buffer.from('png'), 9, 'chart', { filename: 'c.png' });
    await b.paidBuyers(5);
    await b.boosts(CHAT);
    await b.businessConnection('conn1');
    await b.typing(CHAT, 'typing', { business: 'conn1' });
    assert.deepEqual(b.sent.map(([m]) => m), ['message.send', 'gift.send', 'gift.budget', 'paid.send', 'paid.send', 'paid.buyers', 'conversation.boosts', 'business.get', 'activity.show']);
    assert.equal(b.sent[0][1].effect, 'confetti');
    assert.deepEqual(b.sent[1][1], { person: USER, amount: 20, note: 'thanks' });
    assert.equal(b.sent[3][1].file_id, '88'); assert.equal(b.sent[3][1].payload, 'set-7');
    assert.equal(b.sent[4][1].price, 9);
    assert.equal(b.sent[8][1].business, 'conn1');
    console.log('PASS hushavia (node library) 0.7: business messages, effects, gifts, paid posts, promotions');
  }

  // 429: a short wait is waited out and retried; a long one comes back at once as the error
  const http = require('http');
  const hits = [];
  const srv = http.createServer((req, res) => {
    req.resume(); req.on('end', () => {
      hits.push(req.url);
      const ok = req.url.includes('short') && hits.length > 1;
      res.writeHead(ok ? 200 : 429, { 'Content-Type': 'application/json' });
      res.end(ok ? '{"ok":true,"data":{"done":1}}' : JSON.stringify({ ok: false, error: { code: 'slow_down', message: 'Slow down', retry_after: req.url.includes('long') ? 120 : 1 } }));
    });
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  const real = new Bot(KEY, { base: `http://127.0.0.1:${srv.address().port}` });
  const t0 = Date.now();
  await assert.rejects(real.call('long.wait'), (e) => e.retryAfter === 120 && Date.now() - t0 < 5000);
  hits.length = 0;
  assert.deepEqual(await real.call('short.wait'), { done: 1 }); assert.equal(hits.length, 2);
  srv.close();
  console.log('PASS hushavia (node library) slow-downs: short ones waited, long ones returned');
})().catch((e) => { console.error(e); process.exit(1); });

