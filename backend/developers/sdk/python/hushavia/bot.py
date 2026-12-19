"""The bot: Hushavia Bot API v2 methods + handlers + polling/webhook."""
import asyncio
import hashlib
import time
import math
import inspect
from contextvars import ContextVar
import hmac
import json
import logging
import mimetypes
import os
import re
import signal
from pathlib import Path

from ._http import APIError, Http
from .jobs import Job, Scheduler, _zone, daily_plan, every_plan, once_plan, parse_days
from .router import MemoryStorage, Router, StateContext, run_middlewares
from .types import AppData, Message, Press, Search, buttons as _buttons

log = logging.getLogger("hushavia")
_KEY = re.compile(r"(?:hsv|tlv)_[0-9]+_[A-Za-z0-9_]+")


from .methods import Methods

class Bot(Methods, Router):
    """A Hushavia bot. It is also a Router: handlers go on it directly or in included routers.

    >>> bot = Bot()                      # the key from HUSHAVIA_KEY (or Bot("hsv_…"))
    >>> @bot.command("start")
    ... async def start(msg): await msg.reply("Welcome!")
    >>> bot.run()
    """

    def __init__(self, key=None, *, base=None, concurrency=16, storage=None):
        key = key if key is not None else os.environ.get("HUSHAVIA_KEY", "")
        if not _KEY.fullmatch(key or "") and not (key or "").startswith("hcap_"):
            raise ValueError("Give the bot's Hushavia key (hsv_…) or set HUSHAVIA_KEY")
        super().__init__("bot")
        self._http = Http(key, base)
        self._key = key
        self._errors = None
        self._storage = storage or MemoryStorage()  # conversation states; FileStorage("states.json") keeps them
        self._jobs = Scheduler(self._failed)
        self._concurrency = concurrency
        self._sem = None  # made inside the running loop
        if not isinstance(concurrency, int) or concurrency < 0:
            raise ValueError("concurrency must be a non-negative integer")
        self._registered = set()
        self._delivery = ContextVar("delivery", default=None)
        self._completed = {}
        self._locks = {}
        self._pending = 0
        self._stop = None
        self.me = None

    # ------------------------------------------------------------------ calling the API
    async def call(self, method, **params):
        """Any Bot API v2 method: ``await bot.call("conversation.size", to=chat_id)``."""
        context = self._delivery.get()
        if context and method in ("message.send", "message.photo", "message.file"):
            context[1] += 1
            if not params.get("client_id"):
                params["client_id"] = f"sdk:{context[0]}:{context[1]}"
        files = params.pop("_files", None)
        return await asyncio.to_thread(self._http.call, method, params, files)

    async def get_me(self):
        self.me = await self.call("profile.get")
        return self.me

    async def send(self, to, text, *, buttons=None, keyboard=None, keyboard_once=None, keyboard_hint=None,
                   hide_keyboard=None, reply_to=None, topic=None, silent=None, client_id=None, effect=None, business=None):
        """A text message. ``buttons`` under it, or a ``keyboard`` instead of the phone's.
        effect: "confetti", "hearts", "balloons" or "fireworks" (plays when it arrives).
        business: a business connection id — sent as the person who connected the bot (text only)."""
        return await self.call("message.send", to=to, text=text, buttons=_buttons(buttons), keyboard=keyboard,
                               keyboard_once=keyboard_once, keyboard_hint=keyboard_hint, hide_keyboard=hide_keyboard,
                               reply_to=reply_to, topic=topic, silent=silent, client_id=client_id, effect=effect,
                               business=business)

    def plugin(self, factory, **options):
        self.include(factory(**options))
        return self

    async def update_profile(self, *, name=None, description=None, app_url=None):
        return await self.call("profile.update", name=name, description=description, app_url=app_url)

    async def poll_events(self, **options):
        return await self.call("events.poll", **options)

    async def edit_buttons(self, to, message, buttons):
        return await self.call("message.buttons", to=to, message=message, buttons=_buttons(buttons))

    async def answer_button(self, press, notice=None, **options):
        return await self.call("button.reply", press=press, notice=notice, **options)

    async def answer_inline(self, search, results):
        return await self.call("inline.reply", search=search, results=results)

    async def send_video(self, to, file, text=None, **options):
        return await self._upload("message.video", to, file, text, **options)

    async def send_audio(self, to, file, text=None, **options):
        return await self._upload("message.audio", to, file, text, **options)

    async def send_voice(self, to, file, text=None, **options):
        return await self._upload("message.voice", to, file, text, **options)

    def _media(self, items, album):
        files, media = {}, []
        if album and not 2 <= len(items) <= 10:
            raise ValueError("Expected 2–10 items")
        allowed = ("audio",) if items[0]["type"] == "audio" else ("photo", "video")
        for i, item in enumerate(items):
            part = dict(item)
            if album and part["type"] not in allowed:
                raise ValueError("Use photos/videos or audio only")
            if "file" in part:
                if "media" in part:
                    raise ValueError("Supply file or media")
                key = f"part{i}" if album else "file"
                files[key] = self._part(part.pop("file"), part.pop("filename", "file"))
                part["media"] = "attach://" + key
            elif not part.get("media"):
                raise ValueError("Missing media")
            media.append(part)
        return media, files or None

    async def send_album(self, to, items, **options):
        media, files = self._media(items, True)
        return await self.call("message.album", to=to, media=media, _files=files, **options)

    async def replace_media(self, to, message, item, **options):
        media, files = self._media([item], False)
        return await self.call("message.replace", to=to, message=message, media=media[0], _files=files, **options)

    @staticmethod
    def _part(file, filename):
        if isinstance(file, (str, Path)):
            p = Path(file)
            data, name = p, p.name
        elif isinstance(file, (bytes, bytearray)):
            data, name = bytes(file), filename
        else:  # (name, bytes)
            name, data = file
        mime = mimetypes.guess_type(name)[0] or "application/octet-stream"
        return name, data, mime

    async def _upload(self, method, to, file, text=None, buttons=None, **extra):
        part = self._part(file, extra.pop("filename", "file"))
        return await self.call(method, to=to, text=text, buttons=_buttons(buttons), _files={"file": part}, **extra)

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

    async def send_place(self, to, lat, lng, title=None, *, live_minutes=None, buttons=None, client_id=None):
        """A place on the map. live_minutes=15, 60 or 480 shares a live location you can move with update_place."""
        return await self.call("place.send", to=to, lat=lat, lng=lng, title=title, live_minutes=live_minutes,
                               buttons=_buttons(buttons), client_id=client_id)

    async def update_place(self, to, message, lat, lng, *, heading=None, accuracy=None):
        """Moves a live location the bot is sharing."""
        return await self.call("place.update", to=to, message=message, lat=lat, lng=lng, heading=heading, accuracy=accuracy)

    async def stop_place(self, to, message):
        """Stops sharing a live location."""
        return await self.call("place.stop", to=to, message=message)

    async def send_dice(self, to, emoji="🎲", *, buttons=None, client_id=None):
        """🎲 🎯 🎳 (1–6), 🏀 ⚽ (1–5) or 🎰 (1–64). Hushavia picks the value: message["dice"]["value"]."""
        return await self.call("dice.send", to=to, emoji=emoji, buttons=_buttons(buttons), client_id=client_id)

    async def send_round_video(self, to, file, **options):
        """A round video message, up to 60 seconds; a square video looks best."""
        return await self._upload("message.round_video", to, file, None, **options)

    # ------------------------------------------------------------------ group settings and invite links
    async def set_title(self, to, title):
        return await self.call("conversation.title", to=to, title=title)

    async def set_description(self, to, description):
        return await self.call("conversation.description", to=to, description=description)

    async def set_photo(self, to, photo, filename="photo.jpg"):
        """A JPEG, PNG or WebP from a path or bytes."""
        return await self.call("conversation.photo", to=to, _files={"file": self._part(photo, filename)})

    async def remove_photo(self, to):
        return await self.call("conversation.photo", to=to, remove=True)

    async def set_permissions(self, to, **switches):
        """What members may send: media, voice, polls, stickers, links (True / False). Returns all five."""
        return await self.call("conversation.permissions", to=to, permissions=switches)

    async def create_invite(self, to, *, name=None, expire_hours=None, limit=None):
        """A new invite link: {link, name, joined, limit, expires_at, revoked, expired}."""
        return await self.call("invite.create", to=to, name=name, expire_hours=expire_hours, limit=limit)

    async def invites(self, to):
        """{primary, links}"""
        return await self.call("invite.list", to=to)

    async def revoke_invite(self, to, link):
        return await self.call("invite.revoke", to=to, link=link)

    async def new_primary_invite(self, to):
        """A new main link; the old one stops working. Returns {link}."""
        return await self.call("invite.primary", to=to)

    async def limit(self, to, person, *, minutes=0, **switches):
        """What one member may send: media, voice, polls, stickers, links (False = not allowed), for minutes
        (0 = until lifted). All True lifts it. Returns their switches and "until"."""
        return await self.call("member.limit", to=to, person=person, minutes=minutes, **switches)

    async def profile_photos(self, person):
        """A person's profile photo, if they let others see it: {total, photos: [{file_id, url, width, height}]}.
        Only for people who started the bot or share a group with it."""
        return await self.call("person.photos", person=person)

    # ------------------------------------------------------------------ sticker packs
    async def create_sticker_pack(self, title, name=None):
        """A sticker pack owned by the bot. name: optional, letters, digits and _ (to find it later)."""
        return await self.call("sticker.pack.create", title=title, name=name)

    async def sticker_pack(self, pack):
        """{pack, name, title, mine, stickers: [{sticker, emoji, url}]} — by id or name."""
        return await self.call("sticker.pack.get", pack=pack)

    async def delete_sticker_pack(self, pack):
        return await self.call("sticker.pack.delete", pack=pack)

    async def add_sticker(self, pack, image, emoji="🙂", filename="sticker.png"):
        """A PNG, WebP or GIF up to 1 MB (512×512 looks best). Returns {sticker, emoji, url}."""
        return await self.call("sticker.add", pack=pack, emoji=emoji, _files={"file": self._part(image, filename)})

    async def remove_sticker(self, sticker):
        return await self.call("sticker.remove", sticker=sticker)

    async def send_sticker(self, to, sticker, *, buttons=None, client_id=None):
        """sticker: the id from a pack ("sticker:123"), or msg.sticker["sticker"] from a message."""
        return await self.call("sticker.send", to=to, sticker=sticker, buttons=_buttons(buttons), client_id=client_id)

    async def send_contact(self, to, name, phone=None, email=None):
        return await self.call("contact.send", to=to, name=name, phone=phone, email=email)

    async def typing(self, to, activity="typing", *, business=None):
        """Shows "typing…" (or photo / video / file / voice / sticker) for a few seconds."""
        return await self.call("activity.show", to=to, activity=activity, business=business)

    # ------------------------------------------------------------------ business accounts
    async def business_connection(self, connection):
        """A business connection: {id, person, private_chat, can_reply, can_post_stories, enabled, since}."""
        return await self.call("business.get", connection=connection)

    async def post_story(self, business, file, caption=None, *, everyone=False):
        """A story (photo or video) on the person's profile; needs their "can post stories" permission."""
        return await self.call("story.post", business=business, caption=caption, everyone=everyone,
                               _files={"file": self._part(file, "story")})

    # ------------------------------------------------------------------ coins
    async def send_gift(self, person, amount, note=None):
        """Gives coins to someone who has a chat with the bot. You (the owner) pay, within the monthly
        gift budget you set in the Bot Console. Returns {id, person, amount, sent_at, budget_left}."""
        return await self.call("gift.send", person=person, amount=amount, note=note)

    async def gift_budget(self):
        """This month's gift budget: {budget, spent, left}."""
        return await self.call("gift.budget")

    async def send_paid(self, to, file=None, price=None, text=None, *, file_id=None, payload=None, buttons=None, **extra):
        """A photo or video people pay coins to see (a verified bot that accepts coins). file: a path, bytes or
        (name, bytes); or file_id of a photo/video the bot sent before. payload comes back with each purchase."""
        if price is None:
            raise ValueError("price is required")
        if file is not None:
            return await self._upload("paid.send", to, file, text, buttons, price=price, payload=payload, **extra)
        return await self.call("paid.send", to=to, file_id=file_id, price=price, text=text, payload=payload,
                               buttons=_buttons(buttons), **extra)

    async def paid_buyers(self, message):
        """Who paid for a paid post: {buyers: [{person, amount, paid_at}]}."""
        return await self.call("paid.buyers", message=message)

    async def boosts(self, to):
        """A channel's promotions (the bot must be an admin): {promoted_until, boosts: [{id, by, days, coins, ...}]}."""
        return await self.call("conversation.boosts", to=to)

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

    # ------------------------------------------------------------------ handlers (see Router)
    def error(self, fn):
        """@bot.error — async fn(error, event) for exceptions in handlers and jobs (otherwise they are logged)."""
        self._errors = fn
        return fn

    def state(self, conversation, person):
        """The conversation state of a person in a chat (the same as ``msg.state`` in a handler)."""
        cid = getattr(conversation, "id", conversation)
        pid = getattr(person, "id", person)
        return StateContext(self._storage, f"{cid}:{pid}")

    # ------------------------------------------------------------------ scheduled jobs
    def every(self, seconds=0, *, minutes=0, hours=0, now=False):
        """@bot.every(minutes=5) — runs the function again and again (first after one interval;
        ``now=True`` also runs it at start)."""
        total = seconds + minutes * 60 + hours * 3600
        if total < 1:
            raise ValueError("every() needs at least one second")

        def deco(fn):
            self._jobs.add(Job(fn.__name__, fn), every_plan(total, now))
            return fn
        return deco

    def daily(self, time, *, tz=None, days=None):
        """@bot.daily("08:30", tz="Asia/Karachi", days="mon-fri") — every day at that time
        (tz: a time zone name, UTC when not given; days: "mon-fri", "sat,sun", ["mon", "thu"])."""
        hh, mm = (int(x) for x in str(time).split(":", 1))
        if not (0 <= hh < 24 and 0 <= mm < 60):
            raise ValueError("Time is HH:MM, 00:00–23:59")
        zone, weekdays = _zone(tz), parse_days(days)
        if not weekdays:
            raise ValueError("No days given")

        def deco(fn):
            self._jobs.add(Job(fn.__name__, fn), daily_plan(hh, mm, zone, weekdays))
            return fn
        return deco

    async def schedule(self, name, seconds, fn, *args, repeat=False):
        """Register a named timer. Re-register the same name and callback on restart."""
        if not isinstance(name, str) or not name.strip() or name in self._registered:
            raise ValueError("Give each scheduled job a unique name")
        if not math.isfinite(seconds) or seconds < 0 or (repeat and seconds < 1):
            raise ValueError("Invalid job interval")
        key = "job:" + name
        self._registered.add(name)
        try:
            status, data = await self._storage.get(key)
            if status == "done":
                return
            if status is None:
                data = {"at": time.time() + seconds, "interval": seconds if repeat else 0}
                await self._storage.put(key, "scheduled", data)
        except BaseException:
            self._registered.discard(name)
            raise

        async def run():
            try:
                result = fn(*args)
                if inspect.isawaitable(result):
                    await result
                if not data["interval"]:
                    await self._storage.put(key, "done", {})
                    return
                data["at"] = time.time() + data["interval"]
                await self._storage.put(key, "scheduled", data)
            except Exception:
                self.later(30, run)
                raise
            self.later(max(0, data["at"] - time.time()), run)
        self.later(max(0, data["at"] - time.time()), run)

    async def drain(self):
        """Wait for accepted delivery handlers, including queued work."""
        while self._pending:
            await asyncio.sleep(0.01)

    def later(self, seconds, fn, *args):
        """Runs fn(*args) once, ``seconds`` from now (while the bot runs). Returns the job (``job.cancel()``)."""
        return self._jobs.add(Job(getattr(fn, "__name__", "later"), fn, args), once_plan(float(seconds)))

    def start_jobs(self):
        """Starts the scheduled jobs (run() and run_webhook() do this; call it yourself with your own server)."""
        self._jobs.start()

    # ------------------------------------------------------------------ dispatch
    def _wrap(self, kind, event):
        if kind == "message":
            return Message(self, event.get("message"))
        if kind == "business_message":
            b = event.get("business_message") or {}
            return Message(self, b.get("message"), business=b.get("connection"))
        if kind == "button_press":
            return Press(self, event.get("press"))
        if kind == "inline_search":
            return Search(self, event.get("search"))
        if kind == "app_data":
            return AppData(self, event.get("app_data"))
        return event

    async def process(self, event):
        """Runs the right handler for one event (from polling or your own webhook endpoint)."""
        kind = event.get("kind")
        obj = self._wrap(kind, event)

        async def handle():
            try:
                done = await self._dispatch(kind, obj)
            finally:
                if kind == "button_press" and not obj.answered:  # the spinner on the button stops either way
                    try:
                        await obj.answer()
                    except APIError:
                        pass
            for h, chain in self._walk():
                if h.kind == "on:" + kind and await h.matches(event):
                    await self._call(h, chain, event)
                    done = True
            return done

        try:
            return await run_middlewares(self._middlewares, obj, handle)
        except Exception as e:  # noqa: BLE001 — one bad event must not stop the bot
            await self._failed(e, event)
            if self._delivery.get() is not None:
                raise
            return False

    async def _dispatch(self, kind, obj):
        found = [(h, c) for h, c in self._walk() if h.kind == kind]
        if not found:
            return False
        current = None
        if kind in ("message", "business_message", "button_press") and any(h.states for h, _ in found):
            current = await obj.state.get()
        # the current step's handlers first, then the ones for any step; commands before other messages
        if current is not None:
            passes = [[(h, c) for h, c in found if h.states == "*" or (h.states and current in h.states)],
                      [(h, c) for h, c in found if h.states is None]]
        else:
            passes = [[(h, c) for h, c in found if h.states is None or h.states == "*"]]
        for group in passes:
            for h, chain in sorted(group, key=lambda hc: not hc[0].command):
                if await h.matches(obj):
                    await self._call(h, chain, obj)
                    return True
        return False

    async def _call(self, h, chain, obj):
        inner = [m for r in chain[1:] for m in r._middlewares]  # the bot's own ran already

        async def last():
            return await h.fn(obj)
        return await run_middlewares(inner, obj, last)

    async def _failed(self, e, event):
        if self._errors:
            try:
                await self._errors(e, event)
                return
            except Exception:  # noqa: BLE001
                log.exception("the error handler failed too")
        log.exception("handler failed for %s %s", event.get("kind"), event.get("event_id") or event.get("job") or "", exc_info=e)

    async def _guarded(self, event):
        eid = int(event["event_id"])
        payload = event.get("message") or event.get("press") or event.get("app_data") or {}
        key = (payload.get("conversation") or {}).get("id", "other")
        if self._pending >= 256:
            raise APIError(503, {"code": "busy"})
        self._pending += 1
        entry = self._locks.setdefault(key, [asyncio.Lock(), 0])
        entry[1] += 1
        try:
            async with entry[0]:
                if eid in self._completed:
                    return
                slot = f"event:{eid % 4096}"
                if (await self._storage.get(slot))[0] == str(eid):
                    return
                if self._sem is None:
                    self._sem = asyncio.Semaphore(self._concurrency or 256)
                async with self._sem:
                    token = self._delivery.set([eid, 0])
                    try:
                        await self.process(event)
                    finally:
                        self._delivery.reset(token)
                    await self._storage.put(slot, str(eid), {})
                self._completed[eid] = True
                if len(self._completed) > 4096:
                    del self._completed[next(iter(self._completed))]
        finally:
            self._pending -= 1
            entry[1] -= 1
            if not entry[1]:
                del self._locks[key]

    async def start_polling(self, *, after=0, wait=30):
        """Acknowledge a batch only when every handler completed."""
        if self.me is None:
            await self.get_me()
        self._stop = asyncio.Event()
        failures = 0
        self.start_jobs()
        try:
            while not self._stop.is_set():
                try:
                    got = await self.call("events.poll", after=after, wait=wait, max=100)
                except APIError as e:
                    if 400 <= e.status < 500 and e.status not in (408, 429):
                        raise
                    try:
                        await asyncio.wait_for(self._stop.wait(), float(e.retry_after or 3))
                    except asyncio.TimeoutError:
                        pass
                    continue
                batch = got.get("events", [])
                groups = {}
                for ev in batch:
                    data = ev.get("message") or ev.get("press") or ev.get("app_data") or {}
                    groups.setdefault((data.get("conversation") or {}).get("id"), []).append(ev)

                async def deliver(events):
                    for event in events:
                        await self._guarded(event)

                results = await asyncio.gather(*(deliver(g) for g in groups.values()), return_exceptions=True)
                failure = next((r for r in results if isinstance(r, BaseException)), None)
                if failure is not None:
                    failures += 1
                    if failures >= 3:
                        raise failure
                    if not self._stop.is_set():
                        await asyncio.sleep(1)
                    continue
                failures = 0
                if batch:
                    after = max(after, max(int(ev["event_id"]) for ev in batch))
        finally:
            self._jobs.stop()

    def stop(self):
        if self._stop:
            self._stop.set()
        self._jobs.stop()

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
                    try:
                        ok = await self.handle_webhook(body, headers.get("x-hushavia-signature", ""), secret)
                        status = 200 if ok else 401
                    except Exception:
                        status = 503
            except Exception:  # noqa: BLE001
                status = 400
            writer.write(f"HTTP/1.1 {status} Response\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode())
            try:
                await writer.drain()
            finally:
                writer.close()

        async def main():
            server = await asyncio.start_server(handle, host, port)
            self.start_jobs()
            log.info("webhook listening on %s:%s%s", host, port, path)
            closing = asyncio.Event()
            loop = asyncio.get_running_loop()
            for sig in (signal.SIGINT, signal.SIGTERM):
                try:
                    loop.add_signal_handler(sig, closing.set)
                except (NotImplementedError, RuntimeError):
                    pass
            async with server:
                await closing.wait()
            self.stop()
            await self.drain()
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
