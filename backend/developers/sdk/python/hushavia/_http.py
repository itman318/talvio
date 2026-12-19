"""HTTP for the Hushavia Bot API v2 (standard library only)."""
import json
import os
from pathlib import Path
import random
import time
from http.client import IncompleteRead
import uuid
from urllib.parse import urlsplit
from urllib import request as _rq
from urllib.error import HTTPError, URLError

DEFAULT_BASE = "https://hushavia.com"


class APIError(Exception):
    """The API said no. ``status`` (HTTP), ``code`` (e.g. "invalid_token"), ``retry_after`` (seconds) when slowed down."""

    def __init__(self, status, error=None):
        error = error if isinstance(error, dict) else {}
        self.status = status
        self.code = error.get("code", "invalid_response")
        self.retry_after = error.get("retry_after")
        super().__init__(error.get("message", "Unexpected API response"))


class _Parts:
    def __init__(self, parts):
        self.parts = parts
        self.length = sum(p.stat().st_size if isinstance(p, Path) else len(p) for p in parts)

    def __iter__(self):
        for part in self.parts:
            if isinstance(part, Path):
                with part.open("rb") as f:
                    while chunk := f.read(65536):
                        yield chunk
            else:
                yield part


def _multipart(fields, files):
    boundary = "hushavia" + uuid.uuid4().hex
    out = bytearray()
    parts = []
    for k, v in fields.items():
        if v is None:
            continue
        if not isinstance(v, str):
            v = json.dumps(v) if isinstance(v, (dict, list, bool)) else str(v)
        out += f'--{boundary}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
    for k, (name, data, mime) in files.items():
        safe = name.replace('"', "").replace("\r", "").replace("\n", "")
        out += f'--{boundary}\r\nContent-Disposition: form-data; name="{k}"; filename="{safe}"\r\nContent-Type: {mime}\r\n\r\n'.encode()
        parts.extend([bytes(out), data, b"\r\n"])
        out.clear()
    out += f"--{boundary}--\r\n".encode()
    return _Parts(parts + [bytes(out)]), "multipart/form-data; boundary=" + boundary


class _NoRedirect(_rq.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class Http:
    """One bot key, one server. Retries what's safe to retry: slow-downs (429) and the server being unreachable."""

    def __init__(self, key, base=None, timeout=70, retries=3):
        self.key = key
        self.base = (base or os.environ.get("HUSHAVIA_API_BASE") or DEFAULT_BASE).rstrip("/")
        url = urlsplit(self.base)
        if not url.hostname or url.username is not None or not (url.scheme == 'https' or
                (url.scheme == 'http' and url.hostname in ('localhost', '127.0.0.1'))):
            raise ValueError("The API address must be https")
        self.timeout = timeout
        self.retries = retries

    def call(self, method, params=None, files=None):
        params = {k: v for k, v in (params or {}).items() if v is not None}
        if method in ("message.send", "message.file", "message.photo") and not params.get("client_id"):
            params["client_id"] = uuid.uuid4().hex
        safe = method in ("profile.get", "commands.get", "hook.status", "file.get", "invoice.get",
                          "message.send", "message.photo", "message.file", "invoice.create", "invoice.refund")
        if files:
            body, ctype = _multipart(params, files)
        else:
            body, ctype = json.dumps(params).encode(), "application/json"
        url = f"{self.base}/api/bots/v2/{method}"
        attempt = 0
        while True:
            attempt += 1
            req = _rq.Request(url, data=body, method="POST", headers={
                "X-Bot-Key": self.key, "Content-Type": ctype, "User-Agent": "hushavia-python/0.7.0",
            })
            if files:
                req.add_header("Content-Length", str(body.length))
            try:
                with _rq.build_opener(_NoRedirect).open(req, timeout=self.timeout) as r:
                    try:
                        data = json.loads(r.read() or b"{}")
                    except ValueError:
                        raise APIError(r.status) from None
                    if not isinstance(data, dict):
                        raise APIError(r.status)
                    if data.get("ok") is True:
                        return data.get("data")
                    raise APIError(r.status, data.get("error"))
            except HTTPError as e:
                try:
                    data = json.loads(e.read() or b"{}")
                except ValueError:
                    data = {}
                err = APIError(e.code, data.get("error") if isinstance(data, dict) else None)
                if err.retry_after is None and e.headers.get("Retry-After", "").isdigit():
                    err.retry_after = int(e.headers["Retry-After"])
                # wait out a short slow-down; a long one (over a minute) comes back as the error, with err.retry_after
                if e.code == 429 and attempt <= self.retries and float(err.retry_after or 1) <= 60:
                    time.sleep(max(float(err.retry_after or 1), 0))
                    continue
                if safe and e.code in (502, 503, 504) and attempt <= self.retries:
                    time.sleep(min(2 ** attempt, 10) + random.random())
                    continue
                raise err from None
            except (URLError, TimeoutError, ConnectionError, IncompleteRead) as e:
                if attempt <= self.retries and safe:
                    time.sleep(min(2 ** attempt, 10) + random.random())
                    continue
                raise APIError(0, {"code": "network_error", "message": str(e)}) from None

    def download(self, url):
        if not url.startswith(self.base + "/"):
            raise ValueError("Files are downloaded from the Hushavia server only")  # never send the key elsewhere
        req = _rq.Request(url, headers={"X-Bot-Key": self.key, "User-Agent": "hushavia-python/0.7.0"})
        with _rq.build_opener(_NoRedirect).open(req, timeout=self.timeout) as r:
            return r.read()
