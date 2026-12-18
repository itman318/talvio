"""Offline SDK tests, with optional isolated Redis integration."""
import asyncio
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "developers/sdk/python"))
from hushavia import Menu, Router, I18n, TestBot, RedisStorage


def plugin():
    router = Router()
    tr = I18n({"en": {"hi": "Hi {name}"}, "fr": {"hi": "Salut {name}"}})
    assert tr.t("de", "hi", name="Sam") == "Hi Sam"

    @router.command("start")
    async def start(m):
        await m.reply(tr.t("fr-CA", "hi", name="Sam"))

    return router


async def main():
    menu = Menu(1).add("A", "a").add("B", link="https://example.org")
    assert menu.build(1, 1)[1][0]["data"] == "page:0"
    bot = TestBot().plugin(plugin)
    assert await bot.feed("/start")
    assert bot.calls[-1][1]["text"] == "Salut Sam"
    await bot.promote(1, 2, {"invite_users": True})
    assert bot.calls[-1] == ("member.promote", {"to": 1, "person": 2, "rights": {"invite_users": True}})
    await bot.send_album(1, [{"type": "photo", "media": "1"}, {"type": "video", "file": ("a.mp4", b"x")}])
    assert bot.calls[-1][1]["_files"]["part1"][1] == b"x"
    try:
        await bot.send_album(1, [{"type": "audio", "media": "1"}, {"type": "video", "media": "2"}])
        raise AssertionError("mixed audio")
    except ValueError:
        pass
    client = None
    if os.getenv("SDK_REDIS_TEST"):
        import redis.asyncio as redis
        client = redis.Redis(host="127.0.0.1")
        storage = RedisStorage(client, "phase5:py")
        await storage.put("state", "checkout", {"n": 3})
        assert await RedisStorage(client, "phase5:other").get("state") == (None, {})
        assert await storage.get("state") == ("checkout", {"n": 3})
        await storage.put("state", None, {})
        assert await storage.get("state") == (None, {})
        bot = TestBot(storage=storage).plugin(plugin)
    bot.calls.clear()
    start = time.monotonic()
    for offset in range(0, 5000, 100):
        events = [{"event_id": i, "kind": "message", "message": {
            "id": i, "conversation": {"id": i % 25}, "author": {"id": 1}, "text": "/start"}}
                  for i in range(offset+1, offset+101)]
        await asyncio.gather(*(bot._guarded(e) for e in events))
    assert len(bot.calls) == 5000 and not bot._locks and not bot._pending
    print("Python: 5000 deliveries in", round(time.monotonic()-start, 3), "seconds, Redis:", bool(client))
    if client is not None:
        restarted = TestBot(storage=storage).plugin(plugin)
        await restarted._guarded(events[-1])
        assert not restarted.calls
        await client.aclose()


asyncio.run(main())
