# hushavia — Node.js library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Node 18+, no dependencies, with types.

```bash
npm install hushavia
```

```js
const { Bot } = require('hushavia');
const bot = new Bot(); // the bot's key from HUSHAVIA_KEY

bot.command('start', (msg) =>
  msg.reply('Welcome! Pick one:', { buttons: [[['📈 Signals', 'signals'], ['💎 VIP', 'vip']]] }));

bot.button('signals', async (press) => {
  await press.answer();
  await press.edit('Gold Buy 3708 · SL 3700 · TP 3725');
});

bot.message(/\bprice\b/i, (msg) => msg.answer('Gold is at 3712'));

bot.run(); // long polling; or bot.runWebhook(secret) behind https
```

The same features as the Python library: commands, text filters, buttons (`'data'`, `{ prefix }`, RegExp),
inline mode, mini app data, any event with `bot.on(kind, fn)`; text, buttons, keyboards, photos, files, polls,
places, contacts, typing; edit, delete, pin, forward, react; downloads; coin invoices; Login with Hushavia
(`loginUrl`, `loginExchange`); `miniLogin` and `verifyHook`. Slow-downs (429) and short network trouble are
retried. Anything else: `await bot.call('method.name', { ... })`.

## Filters

```js
const { F, and, or, not } = require('hushavia');

bot.message(F.text.lower().startsWith('buy ').and(F.conversation.kind.eq('direct')), (msg) => { /* … */ });
bot.message(F.attachment.kind.eq('photo'), (msg) => { /* … */ });
bot.command('ban', F.author.id.in([ADMIN_ID]), (msg) => { /* … */ });
bot.message(or(/^gold$/i, F.text.eq('xau')), not(F.attachment), (msg) => { /* … */ });
```

`F.anything.on.the.event` then `.eq() .ne() .gt() .gte() .lt() .lte() .in() .startsWith() .endsWith()
.includes() .match() .func()`; `.lower() .trim() .length()` change the value first. On its own,
`F.attachment` means "has one". Several filters on one handler must all match.

## Routers and middleware

```js
const { Router } = require('hushavia');

const shop = new Router();                 // e.g. in shop.js
shop.button({ prefix: 'item:' }, (press) => { /* … */ });
shop.use(async (event, next) => {          // runs around this router's handlers
  if (!VIP.has(event.author.id)) return event.answer('VIP only'); // not calling next() stops it here
  return next();
});
bot.include(shop);                         // routers can include routers too

bot.use(async (event, next) => { event.lang = 'en'; return next(); }); // on the bot: every event
```

## Conversations (steps)

```js
const { states, FileStorage } = require('hushavia');
const Signup = states('Signup', ['name', 'phone']);
const bot = new Bot(undefined, { storage: new FileStorage('states.json') }); // default: in memory

bot.command('signup', async (msg) => { await msg.state.set(Signup.name); await msg.answer('Your name?'); });
bot.message({ state: Signup.name }, async (msg) => {
  await msg.state.update({ name: msg.text });
  await msg.state.set(Signup.phone);
  await msg.answer('Your phone number?');
});
bot.message(F.text.match(/^\+?\d{10,13}$/), { state: Signup.phone }, async (msg) => {
  const data = await msg.state.update({ phone: msg.text });
  await msg.state.clear();
  await msg.answer(`Thanks ${data.name}!`);
});
bot.command('cancel', { state: '*' }, async (msg) => { await msg.state.clear(); await msg.answer('Cancelled'); });
```

A step belongs to one person in one chat. The current step's handlers (and `state: '*'` ones) are tried
first; handlers without `state` after them. `{ state: Signup }` means any of its steps.

## Scheduled jobs

```js
bot.every({ minutes: 5 }, async () => { /* … */ });
bot.daily('08:30', { tz: 'Asia/Karachi', days: 'mon-fri' }, () => bot.send(CHANNEL_ID, 'Good morning!'));
const job = bot.later(60, remind, chatId); // once, in 60 seconds; job.cancel() to stop it
```

Jobs run while the bot runs (`run()`, `runWebhook()`; with your own web server call `bot.startJobs()`).
A failing job goes to `bot.catch(...)` and runs again next time.

Guide: https://hushavia.com/developers/library/ · Bot API: https://hushavia.com/developers/

## Delivery and restart recovery in 0.3.0

Polling handles up to 100 events per batch and preserves arrival order within each chat. It only moves the cursor after all handlers finish. Three consecutive failed batches stop the poller with the error. Fix the handler and restart. Permanent API errors such as an active webhook stop polling immediately.

Use a distinct storage file or Redis prefix for each bot. The default memory store lasts for one process. The SDK remembers completed event IDs in a bounded cache, with 4096 storage slots across restarts. A later event can reuse a slot. This is at-least-once delivery. Use unique order IDs and database constraints for external actions. Route each chat to one worker. Redis shares state and does not serialize concurrent writers across machines.

For webhooks, pass the original signed bytes. Return 401 for a false signature result, 2xx after successful processing and 503 on exceptions or overload. The built-in server does this automatically. The queue allows 256 outstanding deliveries. Use one polling process per bot. Call stop() and await the polling task on shutdown. With your own webhook server, stop accepting requests first, then await bot.drain().

Uploads from file paths stream from disk. Keep the file unchanged until the call finishes. Text, photo and file sends reuse the same client ID for HTTP retries. In a handler the default ID uses the event ID and send order. For parallel or conditional sends, provide a stable, distinct ID per action.

## Named timers

Register the same job name on every startup, before starting jobs or polling. The store keeps the deadline and completion status. The application supplies the callback and arguments. Overdue jobs run once at startup. Failed callbacks retry after 30 seconds. Use one scheduler per prefix and make the callback safe to repeat if the process stops before completion is saved. Use a fresh name for a new one-time reminder.

```js
const { Bot, FileStorage, RedisStorage } = require('hushavia');
async function start(remind) {
  const bot = new Bot(process.env.HUSHAVIA_KEY, { storage: new FileStorage('orders.json') });
  // Or pass new RedisStorage(connectedRedisClient, 'mybot:prod')
  await bot.schedule('reminder-42', 60, remind);
  await bot.schedule('daily-scan', 86400, remind, { repeat: true });
  await bot.startPolling();
}
```

Example of a stable send ID: `await bot.send(chat, 'Ready', { clientId: 'order-42-ready' })`.

## New in 0.4.0

Run `npx hushavia init menu` or `npx hushavia init echo` in your project. Set HUSHAVIA_KEY in the environment and run `node bot.cjs`. The CLI never overwrites bot.cjs.

```js
const { Menu, I18n, Router, TestBot } = require('hushavia');
function welcome() {
  const tr = new I18n({ en: { welcome: 'Hello {name}' } });
  return new Router().command('start', msg => {
    const menu = new Menu(2).add('Help', 'help').add('Site', { link: 'https://hushavia.com' });
    return msg.reply(tr.t('en', 'welcome', { name: msg.author.name }), { buttons: menu.build() });
  });
}
async function test() {
  const bot = new TestBot().plugin(welcome);
  await bot.feed('/start');
  require('node:assert/strict').equal(bot.calls[0][0], 'message.send');
}
```

Use `bot.plugin(welcome)` on a real Bot too. Factories return a fresh Router. Menu.build(page, size, prefix) uses zero-based pages and emits callbacks like page:1. Validate the page in your button handler. I18n tries the requested locale, base language and default catalog. TestBot accepts a mapping of method names to fixture responses.

Group helpers include admins, conversationSize, ban, unban, mute (0 lifts the mute), answerJoin, promote, demote and leave. Promotion replaces permissions. Only explicitly enabled rights are granted. Check the caller's authority before invoking moderation actions.

```js
await bot.promote(chat, user, { invite_users: true });
await bot.sendAlbum(chat, [{ type: 'photo', file: 'cover.jpg' },
                           { type: 'video', media: videoId }]);
```

Send 2–10 photos/videos or an audio-only album. Use file for a trusted local path or a Buffer with filename, media for an existing ID. Use sendVoice, sendAudio, sendVideo and replaceMedia for individual items. New server methods require the corresponding Hushavia API update.
