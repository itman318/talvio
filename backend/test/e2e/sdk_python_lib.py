"""The official Python library (backend/developers/sdk/python) against the disposable local server.

A person (through the app's own API) writes to the bot and taps its buttons; the library's handlers
answer. Env: BOT_TOKEN (classic, converted to the native key), TEST_USER_ID, TEST_CHAT_ID.
"""
import asyncio
import json
import os
import sys
import time
from pathlib import Path
from urllib import request

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "developers/sdk/python"))
os.environ["HUSHAVIA_API_BASE"] = "http://localhost:4000"  # the address the server puts in file links
import hushavia  # noqa: E402

classic = os.environ["BOT_TOKEN"]
bot_id, secret = classic.split(":", 1)
KEY = f"hsv_{bot_id}_{secret}"
CHAT = int(os.environ["TEST_CHAT_ID"])
USER = os.environ["TEST_USER_ID"]
user_token = json.loads(Path("drive-state.json").read_text())["tokens"][USER]


def app(method, path, body=None):
    """What the Hushavia app does for the person."""
    req = request.Request(f"http://127.0.0.1:4000/api{path}", method=method,
                          data=json.dumps(body).encode() if body is not None else None,
                          headers={"Authorization": "Bearer " + user_token, "Content-Type": "application/json"})
    with request.urlopen(req, timeout=10) as r:
        return json.loads(r.read() or b"{}")


def bot_messages():
    rows = app("GET", f"/chats/{CHAT}/messages?limit=30")["messages"]
    return [m for m in rows if str(m.get("sender_id")) == bot_id]


async def wait_for(check, what, seconds=12):
    end = time.time() + seconds
    while time.time() < end:
        got = await asyncio.to_thread(check)
        if got:
            return got
        await asyncio.sleep(0.4)
    raise AssertionError("timed out waiting for " + what)


async def main():
    # bad keys are refused before anything is sent
    try:
        hushavia.Bot("nope")
    except ValueError:
        pass
    else:
        raise AssertionError("accepted a bad key")

    bot = hushavia.Bot(KEY)
    seen = {"errors": 0}

    @bot.command("start")
    async def start(msg):
        assert msg.args == "from-lib"
        await msg.reply("Welcome from the library", buttons=[[("📈 Signals", "signals"), ("Item 7", "item:7")]])

    @bot.button("signals")
    async def signals(press):
        await press.answer("Loading")
        await press.edit("Gold Buy 3708 · SL 3700")

    @bot.button(prefix="item:")
    async def item(press):
        await press.send("You picked " + press.data.split(":", 1)[1])

    @bot.message(r"\bping\b")
    async def ping(msg):
        await bot.typing(msg.chat_id)
        await msg.answer("pong")

    @bot.message()
    async def boom(msg):
        if not seen["errors"]:
            raise RuntimeError("retry a temporary handler failure")
        seen["recovered"] = True

    @bot.error
    async def on_error(e, event):
        seen["errors"] += 1

    me = await bot.get_me()
    assert me["username"]
    await bot.set_commands({"start": "Begin", "help": "How it works"})
    assert [c["name"] for c in await bot.call("commands.get")] == ["start", "help"]

    polling = asyncio.create_task(bot.start_polling(wait=2))
    await asyncio.sleep(0.5)

    await asyncio.to_thread(app, "POST", f"/chats/{CHAT}/messages", {"text": "/start from-lib"})
    welcome = await wait_for(lambda: next((m for m in bot_messages() if m["text"] == "Welcome from the library"), None), "the welcome")
    assert welcome["reply_markup"]["inline_keyboard"][0][0]["callback_data"] == "signals"

    await asyncio.to_thread(app, "POST", f"/messages/{welcome['id']}/callback", {"data": "signals"})
    await wait_for(lambda: any(m["id"] == welcome["id"] and m["text"].startswith("Gold Buy") for m in bot_messages()), "the edit")
    await asyncio.to_thread(app, "POST", f"/messages/{welcome['id']}/callback", {"data": "item:7"})
    await wait_for(lambda: any(m["text"] == "You picked 7" for m in bot_messages()), "the prefix button")

    await asyncio.to_thread(app, "POST", f"/chats/{CHAT}/messages", {"text": "ping please"})
    await wait_for(lambda: any(m["text"] == "pong" for m in bot_messages()), "pong")

    await asyncio.to_thread(app, "POST", f"/chats/{CHAT}/messages", {"text": "something else"})
    await wait_for(lambda: seen.get("recovered") and seen["errors"] == 1, "the error handler")

    # files: a tiny PNG out, then its details and bytes back
    png = bytes.fromhex("89504e470d0a1a0a0000000d4948445200000001000000010806000000"
                        "1f15c4890000000d4944415478da63f8ffff3f0005fe02fea7d6a4c40000000049454e44ae426082")
    sent = await bot.send_photo(CHAT, ("dot.png", png), "A photo")
    assert sent["attachment"]["kind"] == "photo"
    assert len(await bot.download(sent["attachment"]["file_id"])) > 0

    album = await bot.send_album(CHAT, [{"type": "photo", "file": ("dot.png", png)},
                                        {"type": "photo", "media": sent["attachment"]["file_id"]}])
    assert album[0]["album"] and album[0]["album"] == album[1]["album"]

    # live location, dice
    live = await bot.send_place(CHAT, 24.86, 67.0, "Office", live_minutes=15)
    assert live["place"]["live_until"]
    moved = await bot.update_place(CHAT, live["id"], 24.9, 67.1)
    assert moved["place"]["lat"] == 24.9
    await bot.stop_place(CHAT, live["id"])
    dice = await bot.send_dice(CHAT, "🎯")
    assert dice["dice"]["emoji"] == "🎯" and 1 <= dice["dice"]["value"] <= 6

    # direct calls and errors
    size = await bot.call("conversation.size", to=CHAT)
    assert size["members"] == 2
    try:
        await bot.call("message.send", to=CHAT)
    except hushavia.APIError as e:
        assert e.status == 400
    else:
        raise AssertionError("an empty message was accepted")

    # webhook signatures
    body = b'{"event_id":1,"kind":"unknown"}'
    import hashlib
    import hmac
    sig = "sha256=" + hmac.new(b"s3cret", body, hashlib.sha256).hexdigest()
    assert hushavia.verify_hook(body, sig, "s3cret")
    assert not hushavia.verify_hook(body, sig, "other")
    assert await bot.handle_webhook(body, sig, "s3cret") is True
    assert await bot.handle_webhook(body, "sha256=00", "s3cret") is False

    bot.stop()
    await asyncio.wait_for(polling, 15)
    print("PASS hushavia (python library)", hushavia.__version__)


if __name__ == "__main__":
    asyncio.run(main())
