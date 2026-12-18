'use strict';
const assert = require('node:assert/strict');
const { TestBot, Menu, Router, I18n, RedisStorage } = require('../../developers/sdk/js');
function plugin() {
  const tr = new I18n({ en: { hi: 'Hi {name}' }, fr: { hi: 'Salut {name}' } });
  assert.equal(tr.t('de', 'hi', { name: 'Sam' }), 'Hi Sam');
  return new Router().command('start', m => m.reply(tr.t('fr-CA', 'hi', { name: 'Sam' })));
}
(async () => {
  const menu = new Menu(1).add('A', 'a').add('B', { link: 'https://example.org' });
  assert.equal(menu.build(1, 1)[1][0].data, 'page:0');
  let bot = new TestBot().plugin(plugin);
  assert.ok(await bot.feed('/start'));
  assert.equal(bot.calls[0][1].text, 'Salut Sam');
  await bot.promote(1, 2, { invite_users: true });
  assert.deepEqual(bot.calls.at(-1).slice(0, 2), ['member.promote', { to: 1, person: 2, rights: { invite_users: true } }]);
  await bot.sendAlbum(1, [{ type: 'photo', media: '1' }, { type: 'video', file: Buffer.from('x'), filename: 'a.mp4' }]);
  assert.equal(bot.calls.at(-1)[2][0].field, 'part1');
  assert.throws(() => bot.sendAlbum(1, [{ type: 'audio', media: '1' }, { type: 'video', media: '2' }]));
  let client, storage;
  if (process.env.SDK_REDIS_TEST) {
    client = require('redis').createClient({ url: 'redis://127.0.0.1:6379' });
    await client.connect();
    storage = new RedisStorage(client, 'phase5:js');
    await storage.put('state', 'checkout', { n: 3 });
    assert.deepEqual(await new RedisStorage(client, 'phase5:other').get('state'), [null, {}]);
    assert.deepEqual(await storage.get('state'), ['checkout', { n: 3 }]);
    await storage.put('state', null, {});
    assert.deepEqual(await storage.get('state'), [null, {}]);
    bot = new TestBot({}, { storage }).plugin(plugin);
  }
  bot.calls.length = 0;
  let events;
  const start = Date.now();
  for (let offset = 0; offset < 5000; offset += 100) {
    events = Array.from({ length: 100 }, (_, n) => {
      const id = offset + n + 1;
      return { event_id: id, kind: 'message', message: { id, conversation: { id: id % 25 }, author: { id: 1 }, text: '/start' } };
    });
    await Promise.all(events.map(event => bot._schedule(event)));
  }
  assert.equal(bot.calls.length, 5000);
  assert.equal(bot.chains.size + bot.pending, 0);
  console.log('Node: 5000 deliveries in', Date.now() - start, 'ms, Redis:', !!client);
  if (client) {
    const restarted = new TestBot({}, { storage }).plugin(plugin);
    await restarted._schedule(events.at(-1));
    assert.equal(restarted.calls.length, 0);
    await client.quit();
  }
})().catch(err => { console.error(err); process.exit(1); });
