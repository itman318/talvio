"""Hushavia Bot API v2 client for Python 3.10+. Server-side use only."""
import hashlib
import hmac
import json
import os
import re
import time
from http.client import HTTPSConnection
from urllib.parse import parse_qsl, urlsplit


class APIError(Exception):
    def __init__(self, status, error):
        self.status = status
        self.code = error.get("code", "invalid_response")
        self.retry_after = error.get("retry_after")
        super().__init__(error.get("message", "Unexpected API response"))


class Bot:
    def __init__(self, key=None):
        self._key = key if key is not None else os.environ.get("HUSHAVIA_KEY")
        if not self._key or not re.fullmatch(r"(?:hsv|tlv|hcap)_[0-9]+_[A-Za-z0-9_]+", self._key):
            raise ValueError("Set HUSHAVIA_KEY to a native Hushavia key")

    def call(self, method, **params):
        if not re.fullmatch(r"[a-zA-Z]+(?:\.[a-zA-Z_-]+)+", method):
            raise ValueError("Invalid API method")
        conn = HTTPSConnection("hushavia.com", timeout=65)
        try:
            conn.request("POST", "/api/bots/v2/" + method, json.dumps(params),
                         {"X-Bot-Key": self._key, "Content-Type": "application/json"})
            response = conn.getresponse()
            try:
                data = json.loads(response.read())
            except ValueError:
                raise APIError(response.status, {}) from None
            if not isinstance(data, dict):
                raise APIError(response.status, {})
            if not 200 <= response.status < 300 or data.get("ok") is not True:
                err = data.get("error")
                raise APIError(response.status, err if isinstance(err, dict) else {})
            return data["data"]
        finally:
            conn.close()

    def send(self, to, text, **options):
        return self.call("message.send", to=to, text=text, **options)

    def events(self, after=0):
        while True:
            for event in self.call("events.poll", after=after, wait=30)["events"]:
                yield event
                after = event["event_id"]

    def link(self, to, text, label, url, *, mini_app=False):
        parts = urlsplit(url)
        if parts.scheme != "https" or not parts.hostname or parts.username is not None:
            raise ValueError("Use a hosted HTTPS URL without credentials")
        return self.send(to, text, buttons=[[{"label": label, "app" if mini_app else "link": url}]])


def verify_hook(raw_body, header, secret):
    if not secret or not isinstance(header, str) or not header.isascii():
        return False
    return hmac.compare_digest("sha256=" + hmac.digest(secret.encode(), raw_body, "sha256").hex(), header)


def mini_login(init_data, key, consume):
    """consume(id, expires_unix) must atomically claim a new ID and return True once."""
    pairs = parse_qsl(init_data, keep_blank_values=True)
    fields = dict(pairs)
    if len(pairs) != len(fields) or not key or not fields.get("query_id"):
        return None
    given = fields.pop("hash", "")
    if not re.fullmatch("[0-9a-f]{64}", given) or not re.fullmatch("[0-9]{10}", fields.get("auth_date", "")):
        return None
    issued = int(fields["auth_date"])
    if not -30 <= int(time.time()) - issued <= 300:
        return None
    check = "\n".join(f"{k}={v}" for k, v in sorted(fields.items()))
    digest = hashlib.sha256(key.encode()).hexdigest()
    signing = hmac.digest(b"HushaviaMiniApp", digest.encode(), "sha256")
    if not hmac.compare_digest(hmac.digest(signing, check.encode(), "sha256").hex(), given):
        return None
    user = json.loads(fields["user"])
    if consume(digest + ":" + fields["query_id"], issued + 331) is True:
        return user
    return None


def classic_bot(token=None):
    """aiogram 3 adapter. Supply only a Hushavia Classic token."""
    from aiogram import Bot as Classic
    from aiogram.client.session.aiohttp import AiohttpSession
    from aiogram.client.telegram import TelegramAPIServer
    server = TelegramAPIServer.from_base("https://hushavia.com/api/classic")
    return Classic(token or os.environ["HUSHAVIA_CLASSIC_TOKEN"], session=AiohttpSession(api=server))
