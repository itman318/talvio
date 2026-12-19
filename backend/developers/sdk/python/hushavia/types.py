"""What the bot gets in its handlers. Each object can answer right away (reply, answer, edit…)."""


def buttons(rows):
    """Rows of buttons. Each button: ("Label", "data"), or a dict {label, data | link | app | copy | inline}.

    >>> buttons([[("Yes", "yes"), ("No", "no")], [{"label": "Site", "link": "https://example.com"}]])
    """
    if rows is None:
        return None
    out = []
    for row in rows:
        row = row if isinstance(row, (list, tuple)) and row and not isinstance(row[0], str) else [row]
        line = []
        for b in row:
            if isinstance(b, (list, tuple)):
                label, data = b
                line.append({"label": str(label), "data": str(data)})
            elif isinstance(b, dict):
                line.append(b)
            else:
                raise TypeError("A button is (label, data) or a dict")
        out.append(line)
    return out


class Person:
    def __init__(self, d):
        d = d or {}
        self.id = d.get("id")
        self.name = d.get("name", "")
        self.username = d.get("username")
        self.is_bot = bool(d.get("bot"))

    def __repr__(self):
        return f"Person({self.id}, {self.name!r})"


class Conversation:
    def __init__(self, d):
        d = d or {}
        self.id = d.get("id")
        self.kind = d.get("kind")  # direct | group | channel
        self.title = d.get("title", "")


class Message:
    def __init__(self, bot, d, business=None):
        self.bot = bot
        # a business message: the connection id; replies go out as the person who connected the bot
        self.business = business
        self.raw = d or {}
        self.id = self.raw.get("id")
        self.conversation = Conversation(self.raw.get("conversation"))
        self.author = Person(self.raw.get("author"))
        self.text = self.raw.get("text") or ""
        self.reply_to = self.raw.get("reply_to")
        self.topic = self.raw.get("topic")
        self.album = self.raw.get("album")
        self.attachment = self.raw.get("attachment")
        self.place = self.raw.get("place")
        self.dice = self.raw.get("dice")          # {"emoji", "value"}
        self.sticker = self.raw.get("sticker")    # {"sticker", "emoji", "pack"}
        self.effect = self.raw.get("effect")      # confetti, hearts, balloons, fireworks
        self.paid = self.raw.get("paid")          # a paid photo or video: {"price", "payload"}
        self.sent_at = self.raw.get("sent_at")
        self.command = None
        self.args = ""
        if self.text.startswith("/"):
            head, _, rest = self.text.partition(" ")
            self.command = head[1:].split("@", 1)[0].lower() or None
            self.args = rest.strip()

    @property
    def chat_id(self):
        return self.conversation.id

    @property
    def state(self):
        """This person's conversation state in this chat: await msg.state.set(...), .get(), .update(...), .data(), .clear()."""
        return self.bot.state(self.conversation.id, self.author.id)

    async def reply(self, text, **options):
        """Sends text to the same conversation, as a reply to this message."""
        options.setdefault("reply_to", self.id)
        if self.topic and "topic" not in options:
            options["topic"] = self.topic
        if self.business:
            options.setdefault("business", self.business)
        return await self.bot.send(self.conversation.id, text, **options)

    async def answer(self, text, **options):
        """Sends text to the same conversation (not as a reply)."""
        if self.business:
            options.setdefault("business", self.business)
        return await self.bot.send(self.conversation.id, text, **options)

    async def download(self):
        """The attached file's bytes (photo, video, voice, file)."""
        if not self.attachment:
            raise ValueError("This message has no file")
        return await self.bot.download(self.attachment["file_id"])


class Press:
    """Someone tapped one of the bot's buttons. Always answer it (``await press.answer()``)."""

    def __init__(self, bot, d):
        self.bot = bot
        self.raw = d or {}
        self.id = self.raw.get("id")
        self.data = self.raw.get("data") or ""
        self.message_id = self.raw.get("message_id")
        self.inline_message_id = self.raw.get("inline_message_id")
        self.conversation = Conversation(self.raw.get("conversation"))
        self.author = Person(self.raw.get("author"))
        self.answered = False

    @property
    def state(self):
        """This person's conversation state in this chat: await msg.state.set(...), .get(), .update(...), .data(), .clear()."""
        return self.bot.state(self.conversation.id, self.author.id)

    async def answer(self, notice=None, *, alert=False, link=None):
        self.answered = True
        return await self.bot.call("button.reply", press=self.id, notice=notice, alert=alert or None, link=link)

    async def edit(self, text=None, buttons=None):
        """Changes the message whose button was tapped."""
        if text is None:
            return await self.bot.call("message.buttons", to=self.conversation.id, message=self.message_id, buttons=_b(buttons))
        return await self.bot.edit(self.conversation.id, self.message_id, text, buttons=buttons)

    async def send(self, text, **options):
        return await self.bot.send(self.conversation.id, text, **options)


class Search:
    """Someone typed "@yourbot …" in a chat (inline mode)."""

    def __init__(self, bot, d):
        self.bot = bot
        self.raw = d or {}
        self.id = self.raw.get("id")
        self.query = self.raw.get("query") or ""
        self.author = Person(self.raw.get("author"))

    async def reply(self, results):
        """results: [{id, title, subtitle?, text, image?, buttons?}]"""
        clean = [dict(r, buttons=_b(r.get("buttons"))) if r.get("buttons") else r for r in results]
        return await self.bot.call("inline.reply", search=self.id, results=clean)


class AppData:
    """A mini app sent data back (Hushavia.sendData)."""

    def __init__(self, bot, d):
        self.bot = bot
        self.raw = d or {}
        self.data = self.raw.get("data") or ""
        self.button = self.raw.get("button") or ""
        self.conversation = Conversation(self.raw.get("conversation"))
        self.author = Person(self.raw.get("author"))

    async def answer(self, text, **options):
        return await self.bot.send(self.conversation.id, text, **options)


def _b(rows):
    return buttons(rows)
