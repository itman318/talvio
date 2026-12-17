"""The bot: Hushavia Bot API v2 methods + handlers + polling/webhook."""
import asyncio
import hashlib
import hmac
import json
import logging
import mimetypes
import os
import re
import signal
from pathlib import Path

from ._http import APIError, Http
from .types import AppData, Message, Press, Search, buttons as _buttons

log = logging.getLogger("hushavia")
_KEY = re.compile(r"(?:hsv|tlv)_[0-9]+_[A-Za-z0-9_]+")


class Bot:
    """A Hushavia bot.

    >>> bot = Bot()                      # the key from HUSHAVIA_KEY (or Bot("hsv_…"))
    >>> @bot.command("start")
    ... async def start(msg): await msg.reply("Welcome!")
    >>> bot.run()
    """

    def __init__(self, key=None, *, base=None, concurrency=16):
        key = key if key is not None else os.environ.get("HUSHAVIA_KEY", "")
        if not _KEY.fullmatch(key or "") and not (key or "").startswith("hcap_"):
            raise ValueError("Give the bot's Hushavia key (hsv_…) or set HUSHAVIA_KEY")
        self._http = Http(key, base)
        self._key = key
        self._commands = {}
        self._messages = []  # (filter, fn)
        self._buttons = []  # (matcher, fn)
        self._events = {}  # kind -> [fn]
        self._inline = None
        self._app_data = None
        self._errors = None
        self._concurrency = concurrency
        self._sem = None  # made inside the running loop
        self._stop = None
        self.me = None

    # ------------------------------------------------------------------ calling the API
    async def call(self, method, **params):
        """Any Bot API v2 method: ``await bot.call("conversation.size", to=chat_id)``."""
        files = params.pop("_files", None)
        return await asyncio.to_thread(self._http.call, method, params, files)

    async def get_me(self):
        self.me = await self.call("profile.get")
        return self.me

    async def send(self, to, text, *, buttons=None, keyboard=None, keyboard_once=None, keyboard_hint=None,
                   hide_keyboard=None, reply_to=None, topic=None, silent=None):
        """A text message. ``buttons`` under it, or a ``keyboard`` instead of the phone's."""
        return await self.call("message.send", to=to, text=text, buttons=_buttons(buttons), keyboard=keyboard,
                               keyboard_once=keyboard_once, keyboard_hint=keyboard_hint, hide_keyboard=hide_keyboard,
                               reply_to=reply_to, topic=topic, silent=silent)

    async def _upload(self, method, to, file, text=None, buttons=None, **extra):
        if isinstance(file, (str, Path)):
            p = Path(file)
            data, name = p.read_bytes(), p.name
        elif isinstance(file, (bytes, bytearray)):
            data, name = bytes(file), extra.pop("filename", "file")
        else:  # (name, bytes)
            name, data = file
        mime = mimetypes.guess_type(name)[0] or "application/octet-stream"
        return await self.call(method, to=to, text=text, buttons=_buttons(buttons), _files={"file": (name, data, mime)}, **extra)

    async def send_photo(self, to, photo, text=None, *, buttons=None, **extra):
        """A photo from a path, bytes or (name, bytes)."""
        return await self._upload("message.photo", to, photo, text, buttons, **extra)

    async def send_file(self, to, file, text=None, *, buttons=None, **extra):
        return await self._upload("message.file", to, file, text, buttons, **extra)

    async def edit(self, to, message, text, *, buttons=None):
        return await self.call("message.edit", to=to, message=message, text=text, buttons=_buttons(buttons))

    async def delete(self, to, message):
        return await self.call("message.delete", to=to, message=message)

    async def pin(self, to, message):
        return await self.call("message.pin", to=to, message=message)

    async def unpin(self, to, message):
        return await self.call("message.unpin", to=to, message=message)

    async def forward(self, to, from_, message):
        return await self.call("message.forward", to=to, **{"from": from_}, message=message)

    async def react(self, to, message, emoji):
        return await self.call("message.react", to=to, message=message, emoji=emoji)

    async def send_poll(self, to, question, options, *, anonymous=None, multiple=None, quiz=None, closes_in=None):
        return await self.call("poll.send", to=to, question=question, options=options, anonymous=anonymous,
                               multiple=multiple, quiz=quiz, closes_in=closes_in)

    async def send_place(self, to, lat, lng, title=None):
        return await self.call("place.send", to=to, lat=lat, lng=lng, title=title)

    async def send_contact(self, to, name, phone=None, email=None):
        return await self.call("contact.send", to=to, name=name, phone=phone, email=email)

    async def typing(self, to, activity="typing"):
        """Shows "typing…" (or photo / video / file / voice / sticker) for a few seconds."""
        return await self.call("activity.show", to=to, activity=activity)

    async def set_commands(self, commands):
        """{"start": "Begin", "help": "How it works"} or [{name, about}]"""
        if isinstance(commands, dict):
            commands = [{"name": k, "about": v} for k, v in commands.items()]
        return await self.call("commands.set", commands=commands)

    async def conversation(self, to):
        return await self.call("conversation.get", to=to)

    async def member(self, to, person):
        return await self.call("conversation.member", to=to, person=person)

    async def file_info(self, file_id):
        return await self.call("file.get", file=file_id)

    async def download(self, file_id):
        """The bytes of a file someone sent the bot."""
        info = await self.file_info(file_id)
        return await asyncio.to_thread(self._http.download, info["url"])

    # coins
    async def create_invoice(self, to, title, amount, reference):
        """A Hushavia Coins invoice for someone in a private chat with the bot (verified bots, payments on).
        Send them ``invoice["url"]`` (e.g. as a button); they pay in the app."""
        return await self.call("invoice.create", to=to, title=title, amount=amount, reference=reference)

    async def get_invoice(self, reference):
        """Check ``status == "paid"`` here (on your server) before you deliver anything."""
        return await self.call("invoice.get", reference=reference)

    async def refund_invoice(self, reference):
        return await self.call("invoice.refund", reference=reference)

    # Login with Hushavia
    async def login_exchange(self, code, redirect_uri):
        """Turns the code a website received into the person: {id, first_name, last_name, username, avatar_url}."""
        return (await self.call("login.exchange", code=code, redirect_uri=redirect_uri))["user"]

    def login_url(self, redirect_uri, state):
        """Where to send someone to log in to your website with Hushavia."""
        from urllib.parse import urlencode
        username = (self.me or {}).get("username")
        if not username:
            raise RuntimeError("await bot.get_me() first")
        return f"https://hushavia.com/developers/login/?{urlencode({'bot': username, 'redirect_uri': redirect_uri, 'state': state})}"

    # ------------------------------------------------------------------ handlers
    def command(self, *names):
        """@bot.command("start", "help") — messages like /start (the rest is ``msg.args``)."""
        def deco(fn):
            for n in names:
                self._commands[n.lower().lstrip("/")] = fn
            return fn
        return deco

    def message(self, pattern=None, *, kinds=None):
        """@bot.message() — any message; @bot.message(r"^gold") — text matching a regex;
        kinds={"photo","file",…} — only messages with such an attachment."""
        rx = re.compile(pattern, re.I) if isinstance(pattern, str) else pattern

        def check(m):
            if kinds and (not m.attachment or m.attachment.get("kind") not in kinds):
                return False
            if rx is None:
                return True
            if callable(rx) and not hasattr(rx, "search"):
                return bool(rx(m))
            return bool(rx.search(m.text))

        def deco(fn):
            self._messages.append((check, fn))
            return fn
        return deco

    def button(self, data=None, *, prefix=None):
        """@bot.button("buy") — a press with exactly that data; prefix="item:" — any data starting with it;
        no arguments — every press."""
        def check(p):
            if data is not None:
                return p.data == data
            if prefix is not None:
                return p.data.startswith(prefix)
            return True

        def deco(fn):
            self._buttons.append((check, fn))
            return fn
        return deco

    def inline(self, fn):
        """@bot.inline — someone typed "@yourbot …"; answer with ``await search.reply([...])``."""
        self._inline = fn
        return fn

    def app_data(self, fn):
        """@bot.app_data — a mini app called Hushavia.sendData(...)."""
        self._app_data = fn
        return fn

    def on(self, kind):
        """@bot.on("member_joined") — any event kind (member_joined, member_left, join_request, poll, poll_answer…);
        the handler gets the raw event dict."""
        def deco(fn):
            self._events.setdefault(kind, []).append(fn)
            return fn
        return deco

    def error(self, fn):
        """@bot.error — async fn(error, event) for exceptions in handlers (otherwise they are logged)."""
        self._errors = fn
        return fn

    # ------------------------------------------------------------------ dispatch
    async def process(self, event):
        """Runs the right handler for one event (from polling or your own webhook endpoint)."""
        kind = event.get("kind")
        try:
            if kind == "message":
                m = Message(self, event.get("message"))
                if m.command and m.command in self._commands:
                    return await self._commands[m.command](m)
                for check, fn in self._messages:
                    if check(m):
                        return await fn(m)
            elif kind == "button_press":
                p = Press(self, event.get("press"))
                for check, fn in self._buttons:
                    if check(p):
                        await fn(p)
                        break
                if not p.answered:  # the spinner on the button stops either way
                    try:
                        await p.answer()
                    except APIError:
                        pass
            elif kind == "inline_search" and self._inline:
                await self._inline(Search(self, event.get("search")))
            elif kind == "app_data" and self._app_data:
                await self._app_data(AppData(self, event.get("app_data")))
            for fn in self._events.get(kind, []):
                await fn(event)
        except Exception as e:  # noqa: BLE001 — one bad event must not stop the bot
            if self._errors:
                await self._errors(e, event)
            else:
                log.exception("handler failed for event %s", event.get("event_id"))

    async def _guarded(self, event):
        if self._sem is None and self._concurrency:
            self._sem = asyncio.Semaphore(self._concurrency)
        if self._sem:
            async with self._sem:
                await self.process(event)
        else:
            await self.process(event)

    # ------------------------------------------------------------------ polling
    async def start_polling(self, *, after=0, wait=30):
        """Gets events and handles them until ``stop()`` (or Ctrl+C with ``run()``)."""
        if self.me is None:
            await self.get_me()
        log.info("@%s is running (polling)", self.me.get("username"))
        self._stop = asyncio.Event()
        tasks = set()
        while not self._stop.is_set():
            try:
                got = await self.call("events.poll", after=after, wait=wait)
            except APIError as e:
                if e.status in (401, 403):
                    raise
                await asyncio.sleep(min(float(e.retry_after or 3), 30))
                continue
            for ev in got.get("events", []):
                after = max(after, int(ev["event_id"]))
                t = asyncio.create_task(self._guarded(ev))
                tasks.add(t)
                t.add_done_callback(tasks.discard)
        if tasks:
            await asyncio.wait(tasks, timeout=10)

    def stop(self):
        if self._stop:
            self._stop.set()

    def run(self, **kw):
        """Starts the bot (polling) and blocks; Ctrl+C stops it."""
        logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

        async def main():
            loop = asyncio.get_running_loop()
            for s in (signal.SIGINT, signal.SIGTERM):
                try:
                    loop.add_signal_handler(s, self.stop)
                except (NotImplementedError, RuntimeError):
                    pass
            await self.start_polling(**kw)
        try:
            asyncio.run(main())
        except KeyboardInterrupt:
            pass

    # ------------------------------------------------------------------ webhook
    async def set_webhook(self, url, secret=None, drop_pending=False):
        """Hushavia then POSTs each event to ``url``. Returns {url, secret} — keep the secret."""
        return await self.call("hook.set", url=url, secret=secret, drop_pending=drop_pending or None)

    async def remove_webhook(self, drop_pending=False):
        return await self.call("hook.remove", drop_pending=drop_pending or None)

    async def handle_webhook(self, raw_body: bytes, signature_header: str, secret: str) -> bool:
        """For your own web framework: checks the signature, then handles the event. False = reject (401)."""
        if not verify_hook(raw_body, signature_header, secret):
            return False
        await self._guarded(json.loads(raw_body))
        return True

    def run_webhook(self, secret, *, host="0.0.0.0", port=8080, path="/hushavia"):
        """A small built-in webhook server (put it behind https). Blocks; Ctrl+C stops it."""
        logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

        async def handle(reader, writer):
            status = 404
            try:
                head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 15)
                lines = head.decode("latin-1").split("\r\n")
                method, target, _ = (lines[0].split(" ") + ["", "", ""])[:3]
                headers = {k.strip().lower(): v.strip() for k, _, v in (ln.partition(":") for ln in lines[1:] if ln)}
                size = int(headers.get("content-length", "0") or 0)
                if method == "POST" and target.split("?")[0] == path and 0 < size <= 2_000_000:
                    body = await asyncio.wait_for(reader.readexactly(size), 15)
                    ok = verify_hook(body, headers.get("x-hushavia-signature", ""), secret)
                    status = 200 if ok else 401
                    if ok:
                        t = asyncio.create_task(self._guarded(json.loads(body)))
                        t.add_done_callback(lambda _: None)
            except Exception:  # noqa: BLE001
                status = 400
            writer.write(f"HTTP/1.1 {status} OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode())
            try:
                await writer.drain()
            finally:
                writer.close()

        async def main():
            server = await asyncio.start_server(handle, host, port)
            log.info("webhook listening on %s:%s%s", host, port, path)
            async with server:
                await server.serve_forever()
        try:
            asyncio.run(main())
        except KeyboardInterrupt:
            pass


def verify_hook(raw_body: bytes, header: str, secret: str) -> bool:
    """True when a webhook request really came from Hushavia (X-Hushavia-Signature)."""
    if not secret or not isinstance(header, str) or not header.isascii():
        return False
    good = "sha256=" + hmac.new(secret.encode(), raw_body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(good, header)
