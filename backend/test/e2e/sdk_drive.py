"""Run against the same isolated backend as web.e2e.js."""
import http.client
import json
from pathlib import Path
import sys
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "developers/sdk"))
import hushavia

data = json.load(sys.stdin)
target = urlsplit(data["base"])
assert target.hostname in ("localhost", "127.0.0.1")
hushavia.HTTPSConnection = lambda host, timeout: http.client.HTTPConnection(target.hostname, target.port, timeout=timeout)
bot = hushavia.Bot(data["limited"])
assert bot.call("profile.get")["username"] == "web_console_check_bot"
try:
    bot.call("events.poll")
except hushavia.APIError as error:
    assert error.status == 403 and error.code == "insufficient_scope"
else:
    raise AssertionError("Limited key could poll")
seen = set()


def consume(key, expires):
    if key in seen:
        return False
    seen.add(key)
    return True


def login(raw):
    return hushavia.mini_login(raw, data["key"], consume)


raw = data["raw"]
assert login(raw + "&chat_id=10") is None
assert login(raw + "&user=other") is None
assert str(login(raw)["id"]) == str(data["user"])
assert login(raw) is None
