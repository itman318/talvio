# hushavia — Python library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Async, no dependencies, Python 3.9+.

```bash
pip install "git+https://github.com/itman318/talvio#subdirectory=backend/developers/sdk/python"
```

```python
from hushavia import Bot

bot = Bot()  # the bot's key from the HUSHAVIA_KEY environment variable

@bot.command("start")
async def start(msg):
    await msg.reply("Welcome! Pick one:", buttons=[[("📈 Signals", "signals"), ("💎 VIP", "vip")]])

@bot.button("signals")
async def signals(press):
    await press.answer()
    await press.edit("Gold Buy 3708 · SL 3700 · TP 3725")

@bot.message(r"\bprice\b")
async def price(msg):
    await msg.answer("Gold is at 3712")

bot.run()  # long polling; or bot.run_webhook(secret) behind https
```

What's in it: commands, text filters, button presses (`data` or `prefix`), inline mode, mini app data,
any event with `@bot.on("member_joined")`; sending text, buttons and keyboards, photos and files,
polls, places, contacts, typing; editing, deleting, pinning, forwarding; downloads; coin invoices
(`create_invoice`, `get_invoice`, `refund_invoice`); Login with Hushavia (`login_url`, `login_exchange`);
checking mini app launches (`mini_login`) and webhooks (`verify_hook`). Slow-downs (429) and short
network trouble are retried for you. Any other method: `await bot.call("method.name", ...)`.

Docs: https://developers.hushavia.com · Keys: the Developer Console (https://developers.hushavia.com/console)
