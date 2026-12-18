# hushavia — Python library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Async, no dependencies, Python 3.9+.

```bash
pip install https://hushavia.com/developers/sdk/python/hushavia-0.2.1-py3-none-any.whl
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

## Filters

Join with `&` (and), `|` (or), `~` (not). A plain regex string or any function `f(event) -> bool` works too.

```python
from hushavia import F

@bot.message(F.text.lower().startswith("buy ") & (F.conversation.kind == "direct"))
async def buy(msg): ...

@bot.message(F.attachment.kind == "photo")
async def photo(msg): ...

@bot.command("ban", F.author.id.in_({ADMIN_ID}))
async def ban(msg): ...
```

`F.anything.on.the.event` then `==`, `!=`, `<`, `>`, `.startswith()`, `.endswith()`, `.contains()`, `.in_()`,
`.regexp()`, `.func(fn)`; `.lower()`, `.strip()`, `.len()` change the value first. On its own, `F.attachment`
means "has one".

## Routers and middleware

```python
from hushavia import Router

shop = Router()          # e.g. in shop.py

@shop.button(prefix="item:")
async def item(press): ...

@shop.middleware          # runs around this router's handlers
async def only_vip(event, next):
    if event.author.id not in VIP:
        return await event.answer("VIP only")   # not calling next() stops it here
    return await next()

bot.include(shop)         # routers can include routers too

@bot.middleware           # on the bot: runs for every event
async def language(event, next):
    event.lang = "en"     # handlers see event.lang
    return await next()
```

## Conversations (steps)

```python
from hushavia import State, States, FileStorage

class Signup(States):
    name = State()
    phone = State()

bot = Bot(storage=FileStorage("states.json"))   # keeps steps across restarts (default: in memory)

@bot.command("signup")
async def signup(msg):
    await msg.state.set(Signup.name)
    await msg.answer("Your name?")

@bot.message(state=Signup.name)
async def name(msg):
    await msg.state.update(name=msg.text)
    await msg.state.set(Signup.phone)
    await msg.answer("Your phone number?")

@bot.message(F.text.regexp(r"^\+?\d{10,13}$"), state=Signup.phone)
async def phone(msg):
    data = await msg.state.update(phone=msg.text)
    await msg.state.clear()
    await msg.answer(f"Thanks {data['name']}!")

@bot.command("cancel", state="*")        # works in the middle of any steps
async def cancel(msg):
    await msg.state.clear()
    await msg.answer("Cancelled")
```

A step belongs to one person in one chat. The current step's handlers (and `state="*"` ones) are tried
first; handlers without `state` after them. `state=Signup` means any of its steps.

## Scheduled jobs

```python
@bot.every(minutes=5)
async def check_prices(): ...

@bot.daily("08:30", tz="Asia/Karachi", days="mon-fri")
async def morning():
    await bot.send(CHANNEL_ID, "Good morning! Today's levels: …")

job = bot.later(60, remind, chat_id)    # once, in 60 seconds; job.cancel() to stop it
```

Jobs run while the bot runs (`run()`, `run_webhook()`; with your own web server call `bot.start_jobs()`).
A failing job goes to `@bot.error` and runs again next time.

Docs: https://developers.hushavia.com · Keys: the Developer Console (https://developers.hushavia.com/console)
