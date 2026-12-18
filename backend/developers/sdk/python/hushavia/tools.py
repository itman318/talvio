"""Menu layout, localization and offline bot tests."""
from .bot import Bot


class Menu:
    def __init__(self, columns=2):
        if not isinstance(columns, int) or not 1 <= columns <= 8:
            raise ValueError("Choose 1–8 columns")
        self.columns = columns
        self.items = []

    def add(self, label, data=None, **action):
        if data is not None:
            action["data"] = data
        if not label or len(action) != 1 or next(iter(action)) not in ("link", "app", "data", "inline", "copy"):
            raise ValueError("Give a label and one action")
        if "data" in action and not 1 <= len(str(action["data"]).encode()) <= 64:
            raise ValueError("Callback must be 1–64 bytes")
        self.items.append(dict(label=label, **action))
        return self

    def build(self, page=0, size=98, prefix="page"):
        if not isinstance(size, int) or not 1 <= size <= 98 or not isinstance(page, int) or not 0 <= page * size < len(self.items):
            raise ValueError("Invalid page or size")
        start = page * size
        selected = self.items[start:start+size]
        rows = [selected[i:i+self.columns] for i in range(0, len(selected), self.columns)]
        nav = Menu()
        if page:
            nav.add("‹", f"{prefix}:{page-1}")
        if start + size < len(self.items):
            nav.add("›", f"{prefix}:{page+1}")
        return rows + ([nav.items] if nav.items else [])


class I18n:
    def __init__(self, catalogs, fallback="en"):
        self.catalogs, self.fallback = catalogs, fallback

    def t(self, locale, key, **values):
        for lang in (locale, (locale or "").split("-")[0], self.fallback):
            if key in self.catalogs.get(lang, {}):
                text = self.catalogs[lang][key]
                for name, value in values.items():
                    text = text.replace("{" + name + "}", str(value))
                return text
        return key


class TestBot(Bot):
    """Dispatch real handlers locally. Replace API responses using fixtures."""
    __test__ = False

    def __init__(self, fixtures=None, **options):
        super().__init__("hsv_1_test", base="http://localhost:9", **options)
        self.calls = []
        self.fixtures = fixtures or {}

    async def call(self, method, **params):
        self.calls.append((method, params))
        return self.fixtures.get(method, {"id": len(self.calls)})

    async def download(self, file_id):
        return self.fixtures["download"][file_id]

    async def feed(self, text, chat=1, user=2):
        return await self.process({"kind": "message", "message": {
            "id": 1, "conversation": {"id": chat, "kind": "direct"}, "author": {"id": user}, "text": text}})
