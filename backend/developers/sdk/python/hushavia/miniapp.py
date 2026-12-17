"""Checking a mini app's launch data on your server."""
import hashlib
import hmac
import json
import re
import time
from urllib.parse import parse_qsl


def mini_login(init_data, key, consume):
    """The person who opened your mini app, or None when the data isn't genuine, is too old or was used.

    ``init_data`` — what the page got (``Hushavia.initData``), sent to your server.
    ``key`` — the bot's full Hushavia key.
    ``consume(id, expires_unix)`` — must atomically remember ``id`` and return True only the first time
    (e.g. an INSERT with a unique key), so the same launch can't log in twice.
    """
    pairs = parse_qsl(init_data or "", keep_blank_values=True)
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
    try:
        user = json.loads(fields["user"])
    except (KeyError, ValueError):
        return None
    if consume(digest + ":" + fields["query_id"], issued + 331) is True:
        return user
    return None
