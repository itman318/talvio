# hushavia — Node.js library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Node 18+, no dependencies, with types.

```bash
npm install "https://hushavia.com/developers/sdk/js/hushavia-0.2.0.tgz"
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

Docs: https://developers.hushavia.com
