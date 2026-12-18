# hushavia — Python library for Hushavia bots

The official library for bots on [Hushavia](https://hushavia.com). Async, no dependencies, Python 3.9+.

```bash
pip install https://hushavia.com/developers/sdk/python/hushavia-0.4.0-py3-none-any.whl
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

## Delivery and restart recovery in 0.3.0

Polling handles up to 100 events per batch and preserves arrival order within each chat. It only moves the cursor after all handlers finish. Three consecutive failed batches stop the poller with the error. Fix the handler and restart. Permanent API errors such as an active webhook stop polling immediately.

Use a distinct storage file or Redis prefix for each bot. The default memory store lasts for one process. The SDK remembers completed event IDs in a bounded cache, with 4096 storage slots across restarts. A later event can reuse a slot. This is at-least-once delivery. Use unique order IDs and database constraints for external actions. Route each chat to one worker. Redis shares state and does not serialize concurrent writers across machines.

For webhooks, pass the original signed bytes. Return 401 for a false signature result, 2xx after successful processing and 503 on exceptions or overload. The built-in server does this automatically. The queue allows 256 outstanding deliveries. Use one polling process per bot. Call stop() and await the polling task on shutdown. With your own webhook server, stop accepting requests first, then await bot.drain().

Uploads from file paths stream from disk. Keep the file unchanged until the call finishes. Text, photo and file sends reuse the same client ID for HTTP retries. In a handler the default ID uses the event ID and send order. For parallel or conditional sends, provide a stable, distinct ID per action.

## Named timers

Register the same job name on every startup, before starting jobs or polling. The store keeps the deadline and completion status. The application supplies the callback and arguments. Overdue jobs run once at startup. Failed callbacks retry after 30 seconds. Use one scheduler per prefix and make the callback safe to repeat if the process stops before completion is saved. Use a fresh name for a new one-time reminder.

```python
from hushavia import Bot, FileStorage, RedisStorage

async def start(remind):
    bot = Bot(storage=FileStorage("orders.json"))
    # Or pass RedisStorage(connected_redis_asyncio_client, "mybot:prod")
    await bot.schedule("reminder-42", 60, remind)
    await bot.schedule("daily-scan", 86400, remind, repeat=True)
    await bot.start_polling()
```

Example of a stable send ID: `await bot.send(chat, "Ready", client_id="order-42-ready")`.

## New in 0.4.0

In an empty directory run `python -m hushavia init menu` or `python -m hushavia init echo`. Set HUSHAVIA_KEY in your environment and run `python bot.py`. The CLI never overwrites bot.py.

```python
from hushavia import Menu, I18n, Router, TestBot

def welcome():
    router = Router()
    tr = I18n({"en": {"welcome": "Hello {name}"}})
    @router.command("start")
    async def start(msg):
        menu = Menu(2).add("Help", "help").add("Site", link="https://hushavia.com")
        await msg.reply(tr.t("en", "welcome", name=msg.author.name), buttons=menu.build())
    return router

async def test():
    bot = TestBot().plugin(welcome)
    assert await bot.feed("/start")
    assert bot.calls[0][0] == "message.send"
```

Use `bot.plugin(welcome)` on a real Bot too. Factories return a fresh Router. Menu.build(page, size, prefix) uses zero-based pages and emits callbacks like page:1. Pass a validated page to the builder in your button handler. I18n tries the requested locale, base language and default catalog. TestBot accepts a mapping of method names to fixture responses.

Group helpers include `admins`, `conversation_size`, `ban`, `unban`, `mute` (0 lifts the mute), `answer_join`, `promote`, `demote` and `leave`. Promotion replaces permissions. Only explicitly enabled rights are granted. Check the caller's authority before invoking moderation actions.

```python
await bot.promote(chat, user, {"invite_users": True})
await bot.send_album(chat, [{"type": "photo", "file": "cover.jpg"},
                            {"type": "video", "media": video_id}])
```

Send 2–10 photos/videos or an audio-only album. Use file for a trusted local path or (filename, bytes), media for an existing ID. Use send_voice, send_audio, send_video and replace_media for individual items. New server methods require the corresponding Hushavia API update.
