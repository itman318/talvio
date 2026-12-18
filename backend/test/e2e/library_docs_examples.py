"""Runs the main examples from the library guide (developers/library/*.html) against TestBot,
in Python and in Node.js, so the guide can't drift away from the library.
Run from backend/: python3 test/e2e/library_docs_examples.py"""
import asyncio
import html
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "..", "developers", "library")
SDK_PY = os.path.join(HERE, "..", "..", "developers", "sdk", "python")
SDK_JS = os.path.abspath(os.path.join(HERE, "..", "..", "developers", "sdk", "js"))
sys.path.insert(0, SDK_PY)


def blocks(page, lang):
    s = open(os.path.join(DOCS, page + ".html"), encoding="utf-8").read()
    return [html.unescape(b) for b in re.findall(rf'<code data-lang="{lang}">(.*?)</code>', s, re.S)]


def find(page, lang, needle):
    for b in blocks(page, lang):
        if needle in b:
            return b
    raise SystemExit(f"{page}: no {lang} example with {needle!r}")


# ------------------------------------------------------------------ Python
PY_CASES = [
    # (page, needle in the example, messages / presses to feed, texts that must be sent)
    ("index", "pick:gold", [("msg", "/start"), ("press", "pick:gold")], ["Hello! Pick one:", "You picked gold"]),
    ("first-bot", "everything_else", [("msg", "/start"), ("msg", "/price gold"), ("msg", "hi")],
     ["Hello Ali!", "Looking up gold…", "Send /price to start"]),
    ("conversations", "class Signup", [("msg", "/signup"), ("msg", "Ali"), ("msg", "abc"), ("msg", "+923001234567"),
                                       ("msg", "/signup"), ("msg", "/cancel")],
     ["Your name?", "Your phone number?", "That doesn't look like a phone number", "Thanks Ali!", "Your name?", "Cancelled"]),
]


def msg_event(text):
    return {"kind": "message", "event_id": 1, "message": {"id": 1, "text": text, "conversation": {"id": 5, "kind": "direct"},
                                                          "author": {"id": 7, "name": "Ali"}}}


def press_event(data):
    return {"kind": "button_press", "event_id": 2, "press": {"id": "p", "data": data, "message_id": 1,
                                                             "conversation": {"id": 5, "kind": "direct"}, "author": {"id": 7, "name": "Ali"}}}


def sent_texts(calls):
    return [p.get("text") for m, p in calls if m in ("message.send", "message.edit") and p.get("text")]


async def run_py(page, needle, steps, want):
    import hushavia
    src = find(page, "python", needle)
    src = src.replace("bot.run()", "").replace("Bot()", "TestBot()")
    src = src.replace("from hushavia import Bot, F, State, States", "from hushavia import TestBot, F, State, States")
    src = src.replace("from hushavia import Bot", "from hushavia import TestBot")
    if "bot = TestBot()" not in src:  # a fragment that uses an existing bot
        src = "from hushavia import TestBot\nbot = TestBot()\n" + src
    ns = {}
    exec(compile(src, f"{page}.html", "exec"), ns)  # noqa: S102 — our own docs
    bot = ns["bot"]
    for kind, value in steps:
        await bot.process(msg_event(value) if kind == "msg" else press_event(value))
    got = sent_texts(bot.calls)
    assert got == want, f"{page} (python): {got} != {want}"
    print(f"PASS docs {page} (python)")


# ------------------------------------------------------------------ Node.js
NODE = r"""
const assert = require('assert');
const lib = require(%(sdk)r);
const src = %(src)s;
const steps = %(steps)s;
const want = %(want)s;
(async () => {
  const bot = new lib.TestBot();
  const fn = new Function('require', 'bot', src);
  fn((name) => (name === 'hushavia' ? lib : require(name)), bot);
  for (const [kind, value] of steps) {
    await bot.process(kind === 'msg'
      ? { kind: 'message', event_id: 1, message: { id: 1, text: value, conversation: { id: 5, kind: 'direct' }, author: { id: 7, name: 'Ali' } } }
      : { kind: 'button_press', event_id: 2, press: { id: 'p', data: value, message_id: 1, conversation: { id: 5, kind: 'direct' }, author: { id: 7, name: 'Ali' } } });
  }
  const got = bot.calls.filter(([m, p]) => (m === 'message.send' || m === 'message.edit') && p.text).map(([, p]) => p.text);
  assert.deepStrictEqual(got, want);
})().catch((e) => { console.error(e.message); process.exit(1); });
"""

JS_CASES = [
    ("index", "pick:gold", PY_CASES[0][2], PY_CASES[0][3]),
    ("first-bot", "Send /price to start", PY_CASES[1][2], PY_CASES[1][3]),
    ("conversations", "states('Signup'", PY_CASES[2][2], PY_CASES[2][3]),
]


def run_js(page, needle, steps, want):
    import json
    src = find(page, "js", needle)
    # the example makes its own bot; use the test bot instead and don't start polling
    src = re.sub(r"const bot = new Bot\(\);[^\n]*\n", "", src).replace("bot.run();", "")
    src = re.sub(r"const \{ ([^}]*) \} = require\('hushavia'\);", r"const { \1 } = require('hushavia');", src)
    script = NODE % {"sdk": SDK_JS, "src": json.dumps(src), "steps": json.dumps(steps), "want": json.dumps(want)}
    with tempfile.NamedTemporaryFile("w", suffix=".cjs", delete=False) as f:
        f.write(script)
    r = subprocess.run(["node", f.name], capture_output=True, text=True)
    os.unlink(f.name)
    assert r.returncode == 0, f"{page} (node): {r.stderr.strip()}"
    print(f"PASS docs {page} (node)")


async def main():
    for case in PY_CASES:
        await run_py(*case)
    for case in JS_CASES:
        run_js(*case)


asyncio.run(main())
