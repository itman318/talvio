# hushavia — Node.js library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Node 18+, no dependencies, with types.

```bash
npm install "https://hushavia.com/developers/sdk/js/hushavia-0.1.0.tgz"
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

Docs: https://developers.hushavia.com
