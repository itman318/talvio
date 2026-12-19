"""Handlers, routers, middleware, filters (F) and conversation states.

    from hushavia import Router, F, State, States

    shop = Router()                      # handlers in their own file
    @shop.message(F.text.startswith("buy "))
    async def buy(msg): ...
    bot.include(shop)

A handler takes any number of filters: a regex string, ``F`` expressions joined with ``&``, ``|``, ``~``,
or any function ``f(event) -> bool`` (it may be async).
"""
import inspect
import json
import os
import re
import tempfile

_UNSET = object()


# --------------------------------------------------------------------------- filters
class Filter:
    """Something that says yes or no about an event. Join with & (and), | (or), ~ (not)."""

    def __init__(self, fn, name="filter"):
        self._fn = fn
        self._name = name

    async def check(self, event):
        r = self._fn(event)
        if inspect.isawaitable(r):
            r = await r
        return bool(r)

    def __and__(self, other):
        a, b = self, as_filter(other)

        async def both(e):
            return await a.check(e) and await b.check(e)
        return _AsyncFilter(both, f"({a._name} & {b._name})")

    def __or__(self, other):
        a, b = self, as_filter(other)

        async def either(e):
            return await a.check(e) or await b.check(e)
        return _AsyncFilter(either, f"({a._name} | {b._name})")

    def __invert__(self):
        a = self

        async def neg(e):
            return not await a.check(e)
        return _AsyncFilter(neg, f"~{a._name}")

    __rand__ = __and__
    __ror__ = __or__

    def __repr__(self):
        return f"<Filter {self._name}>"


class _AsyncFilter(Filter):
    async def check(self, event):
        return bool(await self._fn(event))


def _get(obj, name):
    if obj is None:
        return None
    if isinstance(obj, dict):
        return obj.get(name)
    return getattr(obj, name, None)


class _Path(Filter):
    """F.text, F.author.id, F.attachment.kind … — a value on the event. On its own it means "is there one"."""

    def __init__(self, path=(), transforms=()):
        self._path = tuple(path)
        self._transforms = tuple(transforms)
        super().__init__(lambda e: self._value(e), "F" + "".join("." + p for p in self._path))

    def _value(self, event):
        v = event
        for p in self._path:
            v = _get(v, p)
        for t in self._transforms:
            if v is None:
                return None
            v = t(v)
        return v

    def __getattr__(self, name):
        if name.startswith("__"):
            raise AttributeError(name)
        return _Path(self._path + (name,), self._transforms)

    def _test(self, test, name):
        def run(e):
            v = self._value(e)
            try:
                return v is not None and test(v)
            except (TypeError, ValueError):
                return False
        return Filter(run, f"{self._name}{name}")

    # comparisons
    def __eq__(self, other):
        return Filter(lambda e: self._value(e) == other, f"{self._name} == {other!r}")

    def __ne__(self, other):
        return Filter(lambda e: self._value(e) != other, f"{self._name} != {other!r}")

    def __lt__(self, other):
        return self._test(lambda v: v < other, f" < {other!r}")

    def __le__(self, other):
        return self._test(lambda v: v <= other, f" <= {other!r}")

    def __gt__(self, other):
        return self._test(lambda v: v > other, f" > {other!r}")

    def __ge__(self, other):
        return self._test(lambda v: v >= other, f" >= {other!r}")

    __hash__ = None

    # text and lists
    def startswith(self, *prefixes):
        return self._test(lambda v: str(v).startswith(prefixes), f".startswith{prefixes!r}")

    def endswith(self, *suffixes):
        return self._test(lambda v: str(v).endswith(suffixes), f".endswith{suffixes!r}")

    def contains(self, part):
        return self._test(lambda v: part in v, f".contains({part!r})")

    def in_(self, values):
        values = values if isinstance(values, (set, frozenset, dict)) else list(values)
        return self._test(lambda v: v in values, ".in_(…)")

    def regexp(self, pattern, flags=re.I):
        rx = re.compile(pattern, flags) if isinstance(pattern, str) else pattern
        return self._test(lambda v: rx.search(str(v)) is not None, f".regexp({rx.pattern!r})")

    def func(self, fn):
        """F.text.func(lambda t: t.isdigit())"""
        return self._test(lambda v: fn(v), ".func(…)")

    # changing the value before a test
    def lower(self):
        return _Path(self._path, self._transforms + (lambda v: str(v).lower(),))

    def strip(self):
        return _Path(self._path, self._transforms + (lambda v: str(v).strip(),))

    def len(self):
        return _Path(self._path, self._transforms + (len,))


F = _Path()


def as_filter(x):
    """A filter from: a Filter, a regex (text / button data), or a function f(event)."""
    if isinstance(x, Filter):
        return x
    if isinstance(x, str):
        x = re.compile(x, re.I)
    if hasattr(x, "search") and hasattr(x, "pattern"):
        rx = x
        return Filter(lambda e: rx.search(_text_of(e)) is not None, f"/{rx.pattern}/")
    if callable(x):
        return Filter(x, getattr(x, "__name__", "function"))
    raise TypeError("A filter is F…, a regex or a function f(event) -> bool")


def _text_of(e):
    if isinstance(e, dict):
        return str(e.get("text") or e.get("data") or "")
    for name in ("text", "data", "query"):
        v = getattr(e, name, None)
        if isinstance(v, str):
            return v
    return ""


# --------------------------------------------------------------------------- conversation states
class State:
    """One step of a conversation. Group steps in a class:

        class Signup(States):
            name = State()
            phone = State()

        await msg.state.set(Signup.name)
    """

    def __init__(self, name=None):
        self.name = name

    def __set_name__(self, owner, attr):
        if self.name is None:
            self.name = f"{owner.__name__}.{attr}"

    def __str__(self):
        return str(self.name)

    def __repr__(self):
        return f"State({self.name!r})"

    def __eq__(self, other):
        return str(self) == str(other) if isinstance(other, (State, str)) else NotImplemented

    def __hash__(self):
        return hash(str(self))


class States:
    """Base class for a group of conversation steps (see State)."""

    @classmethod
    def all(cls):
        return [v for v in vars(cls).values() if isinstance(v, State)]


class MemoryStorage:
    """Conversation states in memory (lost on restart). For one bot process."""

    def __init__(self):
        self._d = {}

    async def get(self, key):
        return self._d.get(key) or (None, {})

    async def put(self, key, state, data):
        if state is None and not data:
            self._d.pop(key, None)
        else:
            self._d[key] = (state, dict(data))


class FileStorage(MemoryStorage):
    """Conversation states in a JSON file, so they survive a restart. For one bot process."""

    def __init__(self, path="hushavia-states.json"):
        super().__init__()
        self._path = path
        try:
            with open(path, encoding="utf-8") as f:
                self._d = {k: (v[0], v[1]) for k, v in json.load(f).items()}
        except FileNotFoundError:
            pass

    async def put(self, key, state, data):
        await super().put(key, state, data)
        folder = os.path.dirname(os.path.abspath(self._path))
        fd, tmp = tempfile.mkstemp(dir=folder, prefix=".hushavia-")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump({k: [s, d] for k, (s, d) in self._d.items()}, f)
        os.replace(tmp, self._path)


class StateContext:
    """The conversation state of one person in one chat: ``msg.state`` / ``press.state``."""

    def __init__(self, storage, key):
        self._storage = storage
        self.key = key

    async def get(self):
        """The current step's name, or None."""
        return (await self._storage.get(self.key))[0]

    async def set(self, state):
        """Moves to a step (a State or a name); keeps the saved data. None ends the steps, keeps the data."""
        _, data = await self._storage.get(self.key)
        await self._storage.put(self.key, None if state is None else str(state), data)

    async def data(self):
        """Everything saved with update()."""
        return dict((await self._storage.get(self.key))[1])

    async def update(self, **values):
        """Saves values for later steps; returns all saved data."""
        state, data = await self._storage.get(self.key)
        data = dict(data, **values)
        await self._storage.put(self.key, state, data)
        return data

    async def clear(self):
        """Ends the conversation and forgets its data."""
        await self._storage.put(self.key, None, {})


def _state_spec(state):
    """None = any state (after the current step's handlers); "*" = any state, tried together with the
    current step's handlers (for /cancel and the like); otherwise the step(s) this handler is for."""
    if state is None:
        return None
    if state == "*":
        return "*"
    if isinstance(state, (list, tuple, set, frozenset)):
        return frozenset(str(s) for s in state)
    if isinstance(state, type) and issubclass(state, States):
        return frozenset(str(s) for s in state.all())
    return frozenset([str(state)])


# --------------------------------------------------------------------------- routers
class _Handler:
    __slots__ = ("kind", "filters", "fn", "states", "command")

    def __init__(self, kind, filters, fn, states, command=False):
        self.kind = kind
        self.filters = filters
        self.fn = fn
        self.states = states
        self.command = command

    async def matches(self, event):
        for f in self.filters:
            if not await f.check(event):
                return False
        return True


class Router:
    """A group of handlers. ``bot.include(router)`` adds them to the bot; routers can include routers.

    ``state=`` on any handler: it runs only in that conversation step (a State, a name, a list,
    or a States class for any of its steps). Handlers for the current step go first, together with
    ``state="*"`` ones (so ``@bot.command("cancel", state="*")`` works in the middle of steps);
    handlers without ``state`` come after them.
    """

    def __init__(self, name=None):
        self.name = name
        self._handlers = []
        self._routers = []
        self._middlewares = []
        self._parent = None

    # ------------------------------------------------------------------ structure
    def include(self, *routers):
        """Adds routers (their handlers come after this one's, in order)."""
        for r in routers:
            if not isinstance(r, Router) or r is self:
                raise TypeError("include() takes routers")
            if r._parent is not None:
                raise ValueError("That router is already included somewhere")
            node = self
            while node is not None:
                if node is r:
                    raise ValueError("A router can't include itself")
                node = node._parent
            r._parent = self
            self._routers.append(r)
        return self

    def middleware(self, fn):
        """@router.middleware — async fn(event, next): runs around this router's handlers.
        ``return await next()`` to go on; return without calling it to stop the event here.
        On the bot itself it runs for every event, before any handler is chosen."""
        self._middlewares.append(fn)
        return fn

    def _add(self, kind, filters, state, command=False):
        def deco(fn):
            self._handlers.append(_Handler(kind, filters, fn, _state_spec(state), command))
            return fn
        return deco

    # ------------------------------------------------------------------ handlers
    def command(self, *names, state=None):
        """@bot.command("start", "help") — messages like /start (the rest is ``msg.args``).
        Filters may follow the names: @bot.command("admin", F.author.id == 42)."""
        cmds = {n.lower().lstrip("/") for n in names if isinstance(n, str)}
        filters = [as_filter(x) for x in names if not isinstance(x, str)]
        if not cmds:
            raise ValueError("Give at least one command name")
        is_cmd = Filter(lambda m: getattr(m, "command", None) in cmds, f"/{'|'.join(sorted(cmds))}")
        return self._add("message", [is_cmd] + filters, state, command=True)

    def message(self, *filters, kinds=None, state=None):
        """@bot.message() — any message; @bot.message(r"^gold") — text matching a regex;
        @bot.message(F.text.startswith("buy") & (F.conversation.kind == "direct"));
        kinds={"photo","file",…} — only messages with such an attachment."""
        fs = [as_filter(x) for x in filters if x is not None]
        if kinds:
            kinds = set(kinds)
            fs.insert(0, Filter(lambda m: bool(m.attachment) and m.attachment.get("kind") in kinds, "kinds"))
        return self._add("message", fs, state)

    def business_message(self, *filters, state=None):
        """@bot.business_message() — a message in the private chats of someone who connected the bot to their
        account. ``await msg.reply(...)`` answers as them (text only, within 24 hours)."""
        return self._add("business_message", [as_filter(x) for x in filters if x is not None], state)

    def button(self, data=None, *filters, prefix=None, state=None):
        """@bot.button("buy") — exactly that data; prefix="item:" — any data starting with it;
        a regex (re.compile) or filters — anything else; no arguments — every press."""
        fs = []
        if isinstance(data, str):
            fs.append(Filter(lambda p: p.data == data, f"data == {data!r}"))
        elif data is not None:
            fs.append(as_filter(data))
        if prefix is not None:
            fs.append(Filter(lambda p: p.data.startswith(prefix), f"prefix {prefix!r}"))
        fs += [as_filter(x) for x in filters]
        return self._add("button_press", fs, state)

    def inline(self, *filters):
        """@bot.inline — someone typed "@yourbot …"; answer with ``await search.reply([...])``."""
        if len(filters) == 1 and callable(filters[0]) and not isinstance(filters[0], Filter) and _is_handler(filters[0]):
            return self._add("inline_search", [], None)(filters[0])
        return self._add("inline_search", [as_filter(x) for x in filters], None)

    def app_data(self, *filters):
        """@bot.app_data — a mini app called Hushavia.sendData(...)."""
        if len(filters) == 1 and callable(filters[0]) and not isinstance(filters[0], Filter) and _is_handler(filters[0]):
            return self._add("app_data", [], None)(filters[0])
        return self._add("app_data", [as_filter(x) for x in filters], None)

    def on(self, kind, *filters):
        """@bot.on("member_joined") — any event kind (member_joined, member_left, join_request, poll, poll_answer…);
        the handler gets the raw event dict. Every matching ``on`` handler runs."""
        return self._add("on:" + kind, [as_filter(x) for x in filters], None)

    # ------------------------------------------------------------------ for the dispatcher
    def _walk(self, chain=()):
        """(handler, routers from the top-level included one down to its own) in order."""
        here = chain + (self,)
        for h in self._handlers:
            yield h, here
        for r in self._routers:
            yield from r._walk(here)


def _is_handler(fn):
    """@bot.inline used without parentheses: the argument is the async handler itself."""
    return inspect.iscoroutinefunction(fn)


async def run_middlewares(middlewares, event, last):
    """Calls middlewares in order; each gets (event, next)."""
    async def step(i):
        if i == len(middlewares):
            return await last()

        async def nxt():
            return await step(i + 1)
        return await middlewares[i](event, nxt)
    return await step(0)


class RedisStorage:
    """Pass a connected redis.asyncio client and one unique prefix per bot."""
    def __init__(self, client, prefix):
        if not isinstance(prefix, str) or not prefix.strip():
            raise ValueError("Give each bot its own Redis prefix")
        self.client = client
        self.prefix = prefix + ":"

    async def get(self, key):
        value = await self.client.get(self.prefix + key)
        if value is None:
            return None, {}
        state, data = json.loads(value)
        return state, data

    async def put(self, key, state, data):
        if state is None and not data:
            await self.client.delete(self.prefix + key)
        else:
            await self.client.set(self.prefix + key, json.dumps([state, data]))
