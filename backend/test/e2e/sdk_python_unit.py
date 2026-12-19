"""The Python library without a server: routers, middleware, filters, conversation steps, jobs.
Run: python3 test/e2e/sdk_python_unit.py   (from backend/, with developers/sdk/python on the path)"""
import asyncio
import datetime as dt
import os
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "developers", "sdk", "python"))
from hushavia import F, FileStorage, Router, State, States, Bot  # noqa: E402
from hushavia.jobs import next_daily, parse_days  # noqa: E402

KEY = "hsv_7_" + "a" * 24
CHAT, USER, OTHER = 500, 11, 12


class FakeBot(Bot):
    def __init__(self, **kw):
        super().__init__(KEY, base="http://localhost:9", **kw)
        self.sent = []

    async def call(self, method, **params):
        self.sent.append((method, params))
        return {"id": len(self.sent)}


def msg(text, user=USER, kind="direct", attachment=None, chat=CHAT):
    return {"kind": "message", "event_id": 1, "message": {
        "id": 100, "text": text, "conversation": {"id": chat, "kind": kind},
        "author": {"id": user, "name": "Ali"}, "attachment": attachment}}


def press(data, user=USER):
    return {"kind": "button_press", "event_id": 2, "press": {
        "id": "p1", "data": data, "message_id": 100, "conversation": {"id": CHAT, "kind": "direct"},
        "author": {"id": user, "name": "Ali"}}}


def texts(bot):
    return [p["text"] for m, p in bot.sent if m == "message.send"]


class Signup(States):
    name = State()
    phone = State()


async def main():
    # ------------------------------------------------------------- filters
    bot = FakeBot()

    @bot.message(F.text.lower().startswith("buy ") & (F.conversation.kind == "direct"))
    async def buy(m):
        await m.answer("buying " + m.text[4:])

    @bot.message(F.attachment.kind == "photo")
    async def photo(m):
        await m.answer("nice photo")

    @bot.message(F.text.len() > 20, ~F.text.contains("!"))
    async def long(m):
        await m.answer("long")

    @bot.message(r"^gold$")
    async def gold(m):
        await m.answer("XAUUSD")

    @bot.message(lambda m: m.author.id == OTHER)
    async def other(m):
        await m.answer("hi other")

    await bot.process(msg("BUY gold"))
    await bot.process(msg("buy gold", kind="group"))   # not direct → nothing above matches it
    await bot.process(msg("", attachment={"kind": "photo", "file_id": "f"}))
    await bot.process(msg("x" * 25))
    await bot.process(msg("x" * 25 + "!"))
    await bot.process(msg("GOLD"))
    await bot.process(msg("anything", user=OTHER))
    assert texts(bot) == ["buying gold", "nice photo", "long", "XAUUSD", "hi other"], texts(bot)
    assert repr(F.text.startswith("a") & ~F.photo).startswith("<Filter")
    assert await (F.author.id.in_({USER})).check(bot._wrap("message", msg("x")))
    assert not await (F.nothing.here == 1).check(bot._wrap("message", msg("x")))
    assert await (F.missing == None).check(bot._wrap("message", msg("x")))  # noqa: E711

    # ------------------------------------------------------------- commands first, routers, middleware
    bot = FakeBot()
    order = []

    @bot.middleware
    async def outer(event, nxt):
        order.append("outer")
        if getattr(getattr(event, "author", None), "id", None) == 666:
            return None  # banned: nothing runs
        event.lang = "en"
        return await nxt()

    @bot.message()
    async def anything(m):
        await m.answer("any " + m.lang)

    @bot.command("start")
    async def start(m):
        await m.answer("start " + m.args)

    shop = Router("shop")
    admin = Router("admin")

    @shop.middleware
    async def shop_mw(event, nxt):
        order.append("shop")
        return await nxt()

    @admin.middleware
    async def only_admins(event, nxt):
        order.append("admin")
        if event.author.id != OTHER:
            await event.answer("admins only")
            return None
        return await nxt()

    @admin.command("ban")
    async def ban(m):
        await m.answer("banned " + m.args)

    @shop.button(prefix="item:")
    async def item(p):
        await p.edit("item " + p.data[5:])

    @shop.button()
    async def other_press(p):
        await p.answer("other")

    bot.include(shop)
    shop.include(admin)
    try:
        admin.include(shop)
        raise AssertionError("a loop of routers must fail")
    except ValueError:
        pass

    await bot.process(msg("/start hello"))
    assert texts(bot)[-1] == "start hello", texts(bot)   # the command beats the earlier catch-all
    await bot.process(msg("/ban 99"))
    assert texts(bot)[-1] == "admins only" and order[-3:] == ["outer", "shop", "admin"], (texts(bot), order)
    await bot.process(msg("/ban 99", user=OTHER))
    assert texts(bot)[-1] == "banned 99"
    await bot.process(msg("hello"))
    assert texts(bot)[-1] == "any en"
    n = len(bot.sent)
    await bot.process(msg("hello", user=666))
    assert len(bot.sent) == n, "middleware stopped it"
    await bot.process(press("item:7"))
    assert bot.sent[-2][0] == "message.edit" and bot.sent[-2][1]["text"] == "item 7", bot.sent[-2:]
    # the handler didn't answer the press, so the library did (the spinner stops)
    assert bot.sent[-1][0] == "button.reply", bot.sent[-1]
    await bot.process(press("zzz"))
    assert bot.sent[-1] == ("button.reply", {"press": "p1", "notice": "other", "alert": None, "link": None}), bot.sent[-1]

    # errors: the handler fails, the error handler gets it, the press is still answered
    bot = FakeBot()
    seen = []

    @bot.button("boom")
    async def boom(p):
        raise RuntimeError("bad")

    @bot.error
    async def on_error(e, event):
        seen.append((str(e), event["kind"]))

    await bot.process(press("boom"))
    assert seen == [("bad", "button_press")] and bot.sent[-1][0] == "button.reply"

    # ------------------------------------------------------------- conversation steps
    for storage in (None, FileStorage(os.path.join(tempfile.mkdtemp(), "states.json"))):
        bot = FakeBot(storage=storage)

        @bot.command("signup")
        async def signup(m):
            await m.state.set(Signup.name)
            await m.answer("Your name?")

        @bot.command("cancel", state="*")
        async def cancel(m):
            await m.state.clear()
            await m.answer("Cancelled")

        @bot.message(state=Signup.name)
        async def got_name(m):
            await m.state.update(name=m.text)
            await m.state.set(Signup.phone)
            await m.answer("Your phone?")

        @bot.message(F.text.regexp(r"^\+?\d{10,13}$"), state=Signup.phone)
        async def got_phone(m):
            data = await m.state.update(phone=m.text)
            await m.state.clear()
            await m.answer(f"Saved {data['name']} {data['phone']}")

        @bot.message(state=Signup.phone)
        async def bad_phone(m):
            await m.answer("That is not a phone number")

        @bot.message()
        async def echo(m):
            await m.answer("echo " + m.text)

        await bot.process(msg("hello"))
        await bot.process(msg("/signup"))
        await bot.process(msg("Ali"))
        await bot.process(msg("Ahmed", user=OTHER))  # another person is not in the steps
        await bot.process(msg("abc"))
        await bot.process(msg("+923001234567"))
        await bot.process(msg("again"))
        await bot.process(msg("/signup"))
        await bot.process(msg("/cancel"))
        await bot.process(msg("after"))
        assert texts(bot) == ["echo hello", "Your name?", "Your phone?", "echo Ahmed", "That is not a phone number",
                              "Saved Ali +923001234567", "echo again", "Your name?", "Cancelled", "echo after"], texts(bot)
        if storage is not None:  # survives a restart
            await bot.state(CHAT, USER).set(Signup.phone)
            await bot.state(CHAT, USER).update(name="Sara")
            again = FileStorage(storage._path)
            st, data = await again.get(f"{CHAT}:{USER}")
            assert st == "Signup.phone" and data == {"name": "Sara"}, (st, data)
    assert Signup.name == "Signup.name" and {str(s) for s in Signup.all()} == {"Signup.name", "Signup.phone"}

    # ------------------------------------------------------------- jobs
    assert parse_days("mon-fri") == {0, 1, 2, 3, 4} and parse_days("sat,sun") == {5, 6} and parse_days("fri-mon") == {4, 5, 6, 0}
    from zoneinfo import ZoneInfo
    pk = ZoneInfo("Asia/Karachi")
    friday_9pm_pk = dt.datetime(2026, 12, 18, 16, 0, tzinfo=dt.timezone.utc)  # 21:00 in Karachi, a Friday
    nxt = next_daily(friday_9pm_pk, 8, 30, pk, parse_days("mon-fri"))
    assert nxt.isoformat() == "2026-12-21T08:30:00+05:00", nxt  # Monday morning
    nxt = next_daily(friday_9pm_pk, 22, 0, pk, parse_days(None))
    assert nxt.isoformat() == "2026-12-18T22:00:00+05:00", nxt

    bot = FakeBot()
    ticks, once, fails = [], [], []

    @bot.every(1, now=True)
    async def tick():
        ticks.append(1)

    @bot.every(1)
    async def broken():
        raise ValueError("job failed")

    @bot.error
    async def job_error(e, event):
        fails.append(event.get("job"))

    bot.start_jobs()
    job = bot.later(0.2, lambda x: once.append(x), "done")
    cancelled = bot.later(0.2, lambda: once.append("never"))
    cancelled.cancel()
    await asyncio.sleep(2.3)
    bot.stop()
    assert len(ticks) >= 3, ticks
    assert once == ["done"], once
    assert "broken" in fails and len(fails) >= 2, fails  # it keeps running after failing
    assert job.task.done()
    # A slow chat must finish in order before the next poll acknowledges anything.
    from hushavia import RedisStorage
    import hmac
    import json
    class RedisDouble:
        def __init__(self):
            self.d = {}

        async def get(self, k):
            return self.d.get(k)

        async def set(self, k, value):
            self.d[k] = value.encode()

        async def delete(self, k):
            self.d.pop(k, None)

    redis = RedisDouble()
    durable = RedisStorage(redis, "example")
    queue = FakeBot(storage=durable, concurrency=2)
    queue.me = {"username": "test"}
    done = []

    @queue.message()
    async def process_one(message):
        await asyncio.sleep(.002)
        done.append(int(message.text))

    async def poll(method, **args):
        if args["after"] == 0:
            return {"events": [dict(msg(str(i)), event_id=i) for i in range(1,21)]}
        assert args["after"] == 20 and done == list(range(1,21))
        queue.stop()
        return {}

    queue.call = poll
    await asyncio.wait_for(queue.start_polling(), 4)
    fired = []
    await queue.schedule("order-1", .01, lambda: fired.append("original"))
    await queue.state(CHAT, USER).update(city="Sydney")
    again = FakeBot(storage=RedisStorage(redis, "example"))
    assert (await again.state(CHAT, USER).data())["city"] == "Sydney"
    await again.schedule("order-1", 90, lambda: fired.append("restored"))
    again.start_jobs()
    await asyncio.sleep(.1)
    again.stop()
    assert fired == ["restored"]

    @again.message()
    async def once(message):
        await asyncio.sleep(.005)
        fired.append(message.text)

    def hook(num):
        raw = json.dumps(dict(msg(str(num)), event_id=num)).encode()
        sig = "sha256=" + hmac.digest(b"secret",raw,"sha256").hex()
        return again.handle_webhook(raw, sig, "secret")

    await hook(20)
    await asyncio.gather(hook(21), hook(21))
    assert fired == ["restored", "21"]
    print("PASS Python ordered polling, restart, timer and duplicate hooks")

    print("PASS hushavia (python library) routers, middleware, filters, steps, jobs")
    await business_and_coins()
    slow_down_check()


async def business_and_coins():
    """0.7: business messages answer as the owner; effects, gifts, paid posts and promotions call the right methods."""
    bot = FakeBot()
    got = []

    @bot.business_message(F.text.contains("price"))
    async def price(m):
        got.append((m.business, m.text))
        await m.reply("Rs 25,000")

    @bot.message()
    async def normal(m):
        got.append(("message", m.text))

    event = {"kind": "business_message", "event_id": 9, "business_message": {"connection": "conn1", "message": {
        "id": 77, "text": "price?", "conversation": {"id": 900, "kind": "direct"}, "author": {"id": 5, "name": "Buyer"},
        "effect": None, "paid": None}}}
    assert await bot.process(event)
    assert got == [("conn1", "price?")], got
    method, params = bot.sent[-1]
    assert method == "message.send" and params["business"] == "conn1" and params["reply_to"] == 77 and params["to"] == 900, params
    await bot.process(msg("hello"))
    assert got[-1] == ("message", "hello")
    bot.sent.clear()
    await bot.send(CHAT, "You won!", effect="confetti")
    await bot.send_gift(USER, 20, "thanks")
    await bot.gift_budget()
    await bot.send_paid(CHAT, price=15, file_id="88", payload="set-7")
    await bot.send_paid(CHAT, b"\x89PNG", 9, "chart", filename="c.png")
    await bot.paid_buyers(5)
    await bot.boosts(CHAT)
    await bot.business_connection("conn1")
    await bot.typing(CHAT, business="conn1")
    names = [m for m, _ in bot.sent]
    assert names == ["message.send", "gift.send", "gift.budget", "paid.send", "paid.send", "paid.buyers", "conversation.boosts",
                     "business.get", "activity.show"], names
    assert bot.sent[0][1]["effect"] == "confetti"
    assert bot.sent[1][1] == {"person": USER, "amount": 20, "note": "thanks"}
    assert bot.sent[3][1]["file_id"] == "88" and bot.sent[3][1]["price"] == 15
    assert bot.sent[4][1]["price"] == 9 and "_files" in bot.sent[4][1]
    assert bot.sent[8][1]["business"] == "conn1"
    try:
        await bot.send_paid(CHAT, file_id="88")
        raise AssertionError("price is required")
    except ValueError:
        pass
    print("PASS hushavia (python library) 0.7: business messages, effects, gifts, paid posts, promotions")


def slow_down_check():
    """429: a short wait is waited out and retried; a long one comes back at once as the error."""
    import http.server
    import threading
    import time
    from hushavia._http import Http, APIError
    hits = []

    class H(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            hits.append(self.path)
            wait = 120 if "long" in self.path else 1
            if "short" in self.path and len(hits) > 1:
                body, code = b'{"ok":true,"data":{"done":1}}', 200
            else:
                body, code = ('{"ok":false,"error":{"code":"slow_down","message":"Slow down","retry_after":%d}}' % wait).encode(), 429
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    http_ = Http(KEY, f"http://127.0.0.1:{srv.server_port}")
    t = time.time()
    try:
        http_.call("long.wait")
        raise AssertionError("expected the slow-down error")
    except APIError as e:
        assert e.retry_after == 120 and time.time() - t < 5, (e.retry_after, time.time() - t)
    hits.clear()
    assert http_.call("short.wait") == {"done": 1} and len(hits) == 2
    srv.shutdown()
    print("PASS hushavia (python library) slow-downs: short ones waited, long ones returned")


asyncio.run(main())

