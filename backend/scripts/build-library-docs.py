"""Builds the library guide (developers/library/*.html) from the pages below.

    python3 scripts/build-library-docs.py          # writes the pages
    python3 scripts/build-library-docs.py --check  # fails when a page is out of date (CI)

Every example has a Python and a Node.js tab. Pages are static HTML: the site's CSP allows no inline scripts.
"""
import html
import re
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "developers" / "library"
VERSION = "0.7"
_ids = {}


def esc(s):
    return html.escape(s, quote=False)


def code(lang, text, title=None):
    title = title or {"python": "Python", "js": "Node.js", "bash": "Terminal", "json": "JSON"}.get(lang, lang)
    return (f'<div class="code"><div class="bar"><span>{esc(title)}</span><button class="copy" type="button">Copy</button></div>'
            f'<pre><code data-lang="{lang}">{esc(text.strip(chr(10)))}</code></pre></div>')


def tabs(py, js, name="ex", shell=False):
    lp, lj = ("bash", "bash") if shell else ("python", "js")
    n = _ids[name] = _ids.get(name, 0) + 1
    tid = f"{name}{n}"
    return (f'<div class="tabs"><div class="tabbar" role="tablist">'
            f'<button role="tab" type="button" aria-selected="true" aria-controls="{tid}-0" id="{tid}-t0">Python</button>'
            f'<button role="tab" type="button" aria-selected="false" aria-controls="{tid}-1" id="{tid}-t1">Node.js</button>'
            f'<button class="copy" type="button">Copy</button></div>'
            f'<div role="tabpanel" id="{tid}-0" aria-labelledby="{tid}-t0"><div class="code"><pre><code data-lang="{lp}">{esc(py.strip(chr(10)))}</code></pre></div></div>'
            f'<div role="tabpanel" id="{tid}-1" aria-labelledby="{tid}-t1" hidden><div class="code"><pre><code data-lang="{lj}">{esc(js.strip(chr(10)))}</code></pre></div></div></div>')


def note(text):
    return ('<div class="note"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">'
            f'<circle cx="12" cy="12" r="9"/><path d="M12 8h.01M11 12h1v5h1"/></svg><p>{text}</p></div>')


def warn(text):
    return ('<div class="warn"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round">'
            f'<path d="M12 3 2 21h20L12 3z"/><path d="M12 10v5M12 18h.01"/></svg><p>{text}</p></div>')


def table(head, rows):
    h = "".join(f"<th>{c}</th>" for c in head)
    b = "".join("<tr>" + "".join(f"<td>{c}</td>" for c in r) + "</tr>" for r in rows)
    return f'<div class="tbl"><div class="scroll"><table><tr>{h}</tr>{b}</table></div></div>'


def h2(title, anchor):
    return f'<h2 id="{anchor}">{title}<a class="anchor" href="#{anchor}" aria-label="Link to this section">#</a></h2>'


def c(x):
    return f"<code>{esc(x)}</code>"


# ====================================================================== pages
PAGES = []


def page(slug, title, group, keywords=""):
    def deco(fn):
        PAGES.append({"slug": slug, "title": title, "group": group, "body": fn, "k": keywords})
        return fn
    return deco


@page("index", "Introduction", "Start", "install quick start first bot")
def _():
    return f"""
<section class="hero">
  <span class="eyebrow"><i></i> Library {VERSION}</span>
  <h1>The Hushavia library</h1>
  <p>The official way to build Hushavia bots in Python and Node.js. Write handlers for commands, messages and button presses. The library handles polling or webhooks, retries, ordering and recovery.</p>
  <div class="cta"><a class="btn light" href="/developers/library/first-bot.html">Your first bot →</a><a class="btn ghost" href="/developers/console/">Developer Console</a><a class="btn ghost" href="/developers/">Bot API reference</a></div>
</section>
<section>
{h2("Install", "install")}
{tabs("pip install hushavia", "npm install hushavia", "install", shell=True)}
<p>Python 3.9 or newer, or Node.js 18 or newer. The library has no dependencies. Redis is used only when you choose to keep conversation state in Redis.</p>
<p>The source code, the changelog and the place to report a bug: <a href="https://github.com/itman318/hushavia-sdk">github.com/itman318/hushavia-sdk</a>.</p>
{h2("A whole bot", "whole-bot")}
{tabs('''
from hushavia import Bot

bot = Bot()  # reads the key from HUSHAVIA_KEY

@bot.command("start")
async def start(msg):
    await msg.reply("Hello! Pick one:", buttons=[[("Gold", "pick:gold"), ("Silver", "pick:silver")]])

@bot.button(prefix="pick:")
async def picked(press):
    await press.edit("You picked " + press.data.split(":")[1])

bot.run()
''', '''
const { Bot } = require('hushavia');
const bot = new Bot(); // reads the key from HUSHAVIA_KEY

bot.command('start', (msg) =>
  msg.reply('Hello! Pick one:', { buttons: [[['Gold', 'pick:gold'], ['Silver', 'pick:silver']]] }));

bot.button({ prefix: 'pick:' }, (press) => press.edit('You picked ' + press.data.split(':')[1]));

bot.run();
''')}
{h2("What it gives you", "features")}
{table(["", ""], [
    ["Handlers", "Commands, messages, button presses, inline search, mini app data and any other event"],
    ["Filters", f"{c('F.text.startswith(\"buy\")')}, attachments, people, regular expressions, your own checks"],
    ["Structure", "Routers to split a bot into files, middleware around handlers, plugins"],
    ["Conversations", "Step-by-step questions per person, kept in memory, a file or Redis"],
    ["Scheduling", "Every few minutes, every day at a time in any time zone, once later, named timers that survive restarts"],
    ["Sending", "Text, buttons, keyboards, photos, files, video, audio, voice, round videos, albums, polls, live locations, dice, contacts"],
    ["Groups", "Admins, members, mute, remove, promote, join requests, invite links, photo, title, what members may send"],
    ["Payments and login", "Coin invoices and refunds, Login with Hushavia, mini app launch checks"],
    ["Running", "Long polling or signed webhooks, ordered per chat, at-least-once delivery, clean shutdown"],
    ["Tools", "Menus with pages, translations, a test bot that needs no server, a starter project command"],
])}
</section>"""


@page("first-bot", "Your first bot", "Start", "key console create token environment")
def _():
    return f"""
<section>
<h1>Your first bot</h1>
<p>In ten minutes you will have a bot that answers commands and buttons.</p>
{h2("1. Create the bot and get its key", "key")}
<p>Open the <a href="/developers/console/">Developer Console</a> or, in the Hushavia app, <b>@BotForge → New bot</b>. Choose a name and a username ending in <code>bot</code>. You get a key that starts with <code>hsv_</code>.</p>
{warn("The key controls your bot. Keep it on your server and never put it in an app, a web page or a public repository. If it leaks, make a new key in the console. The old one stops working at once.")}
{h2("2. Put the key in the environment", "env")}
{code("bash", '''
export HUSHAVIA_KEY="hsv_..."     # Linux and macOS
setx HUSHAVIA_KEY "hsv_..."       # Windows (open a new terminal afterwards)
''')}
<p>You can also pass it directly: {c('Bot("hsv_...")')} or {c("new Bot('hsv_...')")}. Reading it from the environment keeps it out of your code.</p>
{h2("3. Start from a template", "init")}
{tabs('''
# in an empty folder
python -m hushavia init menu      # or: init echo
python bot.py
''', '''
# in an empty folder
npx hushavia init menu            # or: init echo
node bot.cjs
''', shell=True)}
<p>The command writes one file and never overwrites an existing one. Open the chat with your bot in Hushavia and send <code>/start</code>.</p>
{h2("4. Add your own handlers", "handlers")}
{tabs('''
from hushavia import Bot

bot = Bot()

@bot.command("start")
async def start(msg):
    await msg.reply(f"Hello {msg.author.name}!")

@bot.command("price")
async def price(msg):
    # /price gold → msg.args == "gold"
    await msg.answer(f"Looking up {msg.args or 'everything'}…")

@bot.message()
async def everything_else(msg):
    await msg.answer("Send /price to start")

bot.run()
''', '''
const { Bot } = require('hushavia');
const bot = new Bot();

bot.command('start', (msg) => msg.reply(`Hello ${msg.author.name}!`));

bot.command('price', (msg) =>
  // /price gold → msg.args === 'gold'
  msg.answer(`Looking up ${msg.args || 'everything'}…`));

bot.message((msg) => msg.answer('Send /price to start'));

bot.run();
''')}
<p>{c("reply")} answers as a reply to the message. {c("answer")} sends a new message to the same chat. Command handlers run before general message handlers, whatever order you write them in.</p>
{h2("5. Show the commands in the app", "commands")}
{tabs('''
await bot.set_commands({"start": "Start the bot", "price": "Today's prices"})
''', '''
await bot.setCommands({ start: 'Start the bot', price: "Today's prices" });
''')}
<p>People see these when they type <code>/</code> in the chat with your bot.</p>
</section>"""


@page("handlers", "Handlers and events", "Guides", "command message button press inline app_data on member joined")
def _():
    return f"""
<section>
<h1>Handlers and events</h1>
<p>A handler is a function that runs for an event. For each event the library runs the first handler that matches it.</p>
{h2("Commands", "commands")}
{tabs('''
@bot.command("start", "help")          # /start or /help
async def start(msg):
    print(msg.command, msg.args)       # "start", the text after the command
''', '''
bot.command(['start', 'help'], (msg) => { // /start or /help
  console.log(msg.command, msg.args);     // 'start', the text after the command
});
''')}
{h2("Messages", "messages")}
{tabs('''
@bot.message(r"^gold$")                 # a regular expression on the text
async def gold(msg): ...

@bot.message(kinds={"photo", "video"})  # only messages with such an attachment
async def media(msg):
    data = await msg.download()         # the file's bytes

@bot.message()                          # anything else
async def other(msg): ...
''', '''
bot.message(/^gold$/i, (msg) => { /* … */ });              // a regular expression on the text

bot.message({ kinds: ['photo', 'video'] }, async (msg) => { // only messages with such an attachment
  const data = await msg.download();                        // a Buffer
});

bot.message((msg) => { /* … */ });                         // anything else
''')}
{h2("Button presses", "buttons")}
{tabs('''
@bot.button("vip")                      # exactly this data
async def vip(press):
    await press.answer("VIP is 10 coins a month")   # a short notice; alert=True for a dialog

@bot.button(prefix="item:")             # any data starting with item:
async def item(press):
    await press.edit("Item " + press.data[5:])      # changes the message with the button

@bot.button()                           # every other press
async def other(press): ...
''', '''
bot.button('vip', (press) => press.answer('VIP is 10 coins a month')); // { alert: true } for a dialog

bot.button({ prefix: 'item:' }, (press) => press.edit('Item ' + press.data.slice(5)));

bot.button((press) => { /* every other press */ });
''')}
{note("Every press is answered so the button stops spinning, even when your handler doesn't answer it or fails.")}
{h2("Inline search and mini app data", "inline")}
{tabs('''
@bot.inline                              # someone typed "@yourbot gold" in any chat
async def search(s):
    await s.reply([{"id": "1", "title": "Gold", "subtitle": "XAUUSD", "text": "Gold is at 3712"}])

@bot.app_data                            # your mini app called Hushavia.sendData(...)
async def from_app(d):
    await d.answer("Saved: " + d.data)
''', '''
bot.inline((s) => s.reply([{ id: '1', title: 'Gold', subtitle: 'XAUUSD', text: 'Gold is at 3712' }]));

bot.appData((d) => d.answer('Saved: ' + d.data));
''')}
{h2("Other events", "other")}
{tabs('''
@bot.on("member_joined")
async def welcome(event):
    group = event["member_joined"]["conversation"]["id"]
    for person in event["member_joined"]["people"]:
        await bot.send(group, f"Welcome {person['name']}!")
''', '''
bot.on('member_joined', async (event) => {
  const { conversation, people } = event.member_joined;
  for (const person of people) await bot.send(conversation.id, `Welcome ${person.name}!`);
});
''')}
<p>Kinds: {c("member_joined")}, {c("member_left")}, {c("join_request")}, {c("poll")}, {c("poll_answer")}, {c("boost")}, {c("paid_purchase")}, {c("business_connection")}, and also {c("message")}, {c("button_press")}, {c("inline_search")}, {c("app_data")}. An {c("on")} handler gets the raw event, and every matching {c("on")} handler runs.</p>
{h2("What a handler gets", "objects")}
{table(["Object", "Python", "Node.js"], [
    ["Message", "id, text, command, args, author, conversation, reply_to, topic, album, attachment, place, sent_at, raw", "id, text, command, args, author, conversation, replyTo, topic, album, attachment, place, sentAt, raw"],
    ["", "reply(), answer(), download(), state", "reply(), answer(), download(), state"],
    ["Press", "id, data, message_id, inline_message_id, author, conversation, answered", "id, data, messageId, inlineMessageId, author, conversation, answered"],
    ["", "answer(), edit(), send(), state", "answer(), edit(), send(), state"],
    ["Search", "id, query, author · reply(results)", "id, query, author · reply(results)"],
    ["AppData", "data, button, author, conversation · answer()", "data, button, author, conversation · answer()"],
    ["Person", "id, name, username, is_bot", "id, name, username, isBot"],
    ["Conversation", "id, kind (direct, group, channel), title", "id, kind (direct, group, channel), title"],
])}
<p>{c("attachment")} is {c("{kind, file_id, size, mime, name}")}, where kind is photo, video, voice, audio or file. {c("place")} is {c("{lat, lng}")}.</p>
{h2("Errors in handlers", "errors")}
{tabs('''
@bot.error
async def on_error(error, event):
    print("failed:", event.get("kind"), error)
''', '''
bot.catch((error, event) => console.error('failed:', event.kind, error));
''')}
<p>One failing handler never stops the bot. Without an error handler, the error is logged.</p>
</section>"""


@page("sending", "Sending messages", "Guides", "send photo file video audio voice album poll place contact typing edit delete pin forward react buttons keyboard menu live location dice round video sticker pack")
def _():
    return f"""
<section>
<h1>Sending messages</h1>
<p>{c("to")} is a conversation id: {c("msg.conversation.id")}, a group or channel the bot is in, or a person who started the bot.</p>
{h2("Text, buttons and keyboards", "text")}
{tabs('''
await bot.send(chat, "Pick one:", buttons=[
    [("Buy", "buy"), ("Sell", "sell")],                       # (label, data)
    [{"label": "Website", "link": "https://hushavia.com"}],   # a link
    [{"label": "Open app", "app": "https://example.com/app"}], # a mini app
    [{"label": "Copy code", "copy": "XAU-42"}],               # copies text
])

await bot.send(chat, "Your answer?", keyboard=[["Yes", "No"]], keyboard_once=True,
               keyboard_hint="Tap an answer")                  # replaces the phone keyboard
await bot.send(chat, "Thanks", hide_keyboard=True)
await bot.send(chat, "Quiet update", silent=True, reply_to=message_id)
''', '''
await bot.send(chat, 'Pick one:', { buttons: [
  [['Buy', 'buy'], ['Sell', 'sell']],                       // [label, data]
  [{ label: 'Website', link: 'https://hushavia.com' }],     // a link
  [{ label: 'Open app', app: 'https://example.com/app' }],  // a mini app
  [{ label: 'Copy code', copy: 'XAU-42' }],                 // copies text
] });

await bot.send(chat, 'Your answer?', { keyboard: [['Yes', 'No']], keyboardOnce: true,
  keyboardHint: 'Tap an answer' });                         // replaces the phone keyboard
await bot.send(chat, 'Thanks', { hideKeyboard: true });
await bot.send(chat, 'Quiet update', { silent: true, replyTo: messageId });
''')}
{h2("Menus with pages", "menu")}
{tabs('''
from hushavia import Menu

menu = Menu(columns=2)
for name in products:
    menu.add(name, "product:" + name)
menu.add("Website", link="https://hushavia.com")
await bot.send(chat, "Products", buttons=menu.build(page=0, size=10))  # adds ‹ › buttons: page:1 …

@bot.button(prefix="page:")
async def turn(press):
    page = int(press.data[5:])
    await press.edit("Products", buttons=menu.build(page=page, size=10))
''', '''
const { Menu } = require('hushavia');

const menu = new Menu(2);
for (const name of products) menu.add(name, 'product:' + name);
menu.add('Website', { link: 'https://hushavia.com' });
await bot.send(chat, 'Products', { buttons: menu.build(0, 10) }); // adds ‹ › buttons: page:1 …

bot.button({ prefix: 'page:' }, (press) =>
  press.edit('Products', { buttons: menu.build(Number(press.data.slice(5)), 10) }));
''')}
{h2("Photos, files and media", "media")}
{tabs('''
await bot.send_photo(chat, "chart.png", "Today's chart")        # a path, or bytes with filename=
await bot.send_file(chat, "report.pdf", "Weekly report")
await bot.send_video(chat, "clip.mp4", "Replay")
await bot.send_audio(chat, "track.mp3")
await bot.send_voice(chat, "note.ogg")
await bot.send_album(chat, [{"type": "photo", "file": "a.jpg"},
                            {"type": "video", "file": "b.mp4"}])  # 2–10 photos/videos, or 2–10 audio
await bot.replace_media(chat, message_id, {"type": "photo", "file": "new.jpg"})
''', '''
await bot.sendPhoto(chat, 'chart.png', "Today's chart");          // a path, or a Buffer with { filename }
await bot.sendFile(chat, 'report.pdf', 'Weekly report');
await bot.sendVideo(chat, 'clip.mp4', 'Replay');
await bot.sendAudio(chat, 'track.mp3');
await bot.sendVoice(chat, 'note.ogg');
await bot.sendAlbum(chat, [{ type: 'photo', file: 'a.jpg' },
                           { type: 'video', file: 'b.mp4' }]);     // 2–10 photos/videos, or 2–10 audio
await bot.replaceMedia(chat, messageId, { type: 'photo', file: 'new.jpg' });
''')}
<p>Files from a path are streamed from disk. To send a file that is already on Hushavia, use {c('{"media": file_id}')} instead of {c("file")}.</p>
{h2("Polls, places and contacts", "polls")}
{tabs('''
await bot.send_poll(chat, "Next pair?", ["Gold", "Silver", "Oil"], anonymous=False, closes_in=3600)
await bot.send_poll(chat, "2 + 2?", ["3", "4"], quiz={"correct": 1, "explanation": "Simple"})
await bot.send_place(chat, 24.8607, 67.0011, "Karachi office")
await bot.send_contact(chat, "Support", phone="+92 300 0000000")
await bot.typing(chat)                        # "typing…" while you work; also "photo", "file", "voice"
''', '''
await bot.sendPoll(chat, 'Next pair?', ['Gold', 'Silver', 'Oil'], { anonymous: false, closesIn: 3600 });
await bot.sendPoll(chat, '2 + 2?', ['3', '4'], { quiz: { correct: 1, explanation: 'Simple' } });
await bot.sendPlace(chat, 24.8607, 67.0011, 'Karachi office');
await bot.sendContact(chat, 'Support', { phone: '+92 300 0000000' });
await bot.typing(chat);                       // "typing…" while you work; also 'photo', 'file', 'voice'
''')}
{h2("Message effects", "effects")}
{tabs('''
await bot.send(chat, "You won the prize! 🎉", effect="confetti")   # also hearts, balloons, fireworks
''', '''
await bot.send(chat, 'You won the prize! 🎉', { effect: 'confetti' }); // also hearts, balloons, fireworks
''')}
<p>The animation plays once, full screen, when the message arrives. Effects work on text messages; {c("msg.effect")} tells you which one a message had.</p>
{h2("Live location, dice and round videos", "live")}
{tabs('''
live = await bot.send_place(chat, 24.86, 67.00, "Rider", live_minutes=60)   # 15, 60 or 480
await bot.update_place(chat, live["id"], 24.87, 67.01, heading=90)          # move it as often as you need
await bot.stop_place(chat, live["id"])

roll = await bot.send_dice(chat)            # 🎲; also 🎯 🎳 🏀 ⚽ 🎰
print(roll["dice"]["value"])                # Hushavia picks it: nobody can choose the result

await bot.send_round_video(chat, "hello.mp4")   # up to 60 seconds, square looks best
''', '''
const live = await bot.sendPlace(chat, 24.86, 67.00, 'Rider', { liveMinutes: 60 }); // 15, 60 or 480
await bot.updatePlace(chat, live.id, 24.87, 67.01, { heading: 90 });               // move it as often as you need
await bot.stopPlace(chat, live.id);

const roll = await bot.sendDice(chat);      // 🎲; also 🎯 🎳 🏀 ⚽ 🎰
console.log(roll.dice.value);               // Hushavia picks it: nobody can choose the result

await bot.sendRoundVideo(chat, 'hello.mp4'); // up to 60 seconds, square looks best
''')}
{h2("Sticker packs", "stickers")}
{tabs('''
pack = await bot.create_sticker_pack("Gold moods", name="gold_moods")
s = await bot.add_sticker(pack["pack"], "bull.png", "🐂")      # PNG, WebP or GIF up to 1 MB
await bot.send_sticker(chat, s["sticker"])

@bot.message(F.sticker)
async def got_sticker(msg):
    await msg.reply("Nice one: " + (msg.sticker["emoji"] or ""))
''', '''
const pack = await bot.createStickerPack('Gold moods', 'gold_moods');
const s = await bot.addSticker(pack.pack, 'bull.png', '🐂');    // PNG, WebP or GIF up to 1 MB
await bot.sendSticker(chat, s.sticker);

bot.message(F.sticker, (msg) => msg.reply('Nice one: ' + (msg.sticker.emoji || '')));
''')}
<p>Anyone who gets a sticker can open its pack and add it. {c("sticker_pack(pack)")} lists the stickers; {c("remove_sticker")} and {c("delete_sticker_pack")} clean up.</p>
{h2("Changing messages", "change")}
{tabs('''
sent = await bot.send(chat, "Waiting…")
await bot.edit(chat, sent["id"], "Done", buttons=[[("Again", "again")]])
await bot.edit_buttons(chat, sent["id"], None)    # removes the buttons
await bot.pin(chat, sent["id"])
await bot.react(chat, sent["id"], "👍")
await bot.forward(other_chat, chat, sent["id"])  # to, from, message
await bot.delete(chat, sent["id"])
''', '''
const sent = await bot.send(chat, 'Waiting…');
await bot.edit(chat, sent.id, 'Done', { buttons: [[['Again', 'again']]] });
await bot.editButtons(chat, sent.id, null);       // removes the buttons
await bot.pin(chat, sent.id);
await bot.react(chat, sent.id, '👍');
await bot.forward(otherChat, chat, sent.id);      // to, from, message
await bot.delete(chat, sent.id);
''')}
{h2("Sending once, even after retries", "client-id")}
<p>If the network fails, the library sends again with the same id, and Hushavia ignores the second copy. Inside a handler the id is made from the event, so a repeated event doesn't send twice. For sends you must never repeat, such as an order confirmation, give your own id:</p>
{tabs('''
await bot.send(chat, "Order 42 is ready", client_id="order-42-ready")
''', '''
await bot.send(chat, 'Order 42 is ready', { clientId: 'order-42-ready' });
''')}
</section>"""


@page("filters", "Filters", "Guides", "F and or not regexp startswith attachment")
def _():
    return f"""
<section>
<h1>Filters</h1>
<p>Filters decide which events a handler gets. Put several on one handler and they all must match.</p>
{tabs('''
from hushavia import F

@bot.message(F.text.lower().startswith("buy ") & (F.conversation.kind == "direct"))
async def buy(msg): ...

@bot.message(F.attachment.kind == "photo")
async def photo(msg): ...

@bot.command("ban", F.author.id.in_({ADMIN_ID}))
async def ban(msg): ...

@bot.message(F.text.len() > 200, ~F.text.contains("http"))
async def long_text(msg): ...
''', '''
const { F, and, or, not } = require('hushavia');

bot.message(F.text.lower().startsWith('buy ').and(F.conversation.kind.eq('direct')), (msg) => { /* … */ });

bot.message(F.attachment.kind.eq('photo'), (msg) => { /* … */ });

bot.command('ban', F.author.id.in([ADMIN_ID]), (msg) => { /* … */ });

bot.message(F.text.length().gt(200), not(F.text.includes('http')), (msg) => { /* … */ });
''')}
{h2("What you can test", "tests")}
{table(["", "Python", "Node.js"], [
    ["Any value on the event", "F.text, F.author.id, F.attachment.kind …", "F.text, F.author.id, F.attachment.kind …"],
    ["Is there one", "F.attachment", "F.attachment"],
    ["Compare", "==  !=  &lt;  &lt;=  &gt;  &gt;=", ".eq() .ne() .lt() .lte() .gt() .gte()"],
    ["Text", ".startswith() .endswith() .contains() .regexp()", ".startsWith() .endsWith() .includes() .match()"],
    ["In a list", ".in_(…)", ".in([…])"],
    ["Your own test", ".func(lambda v: …)", ".func((v) =&gt; …)"],
    ["Change first", ".lower() .strip() .len()", ".lower() .trim() .length()"],
    ["Join", "&amp;  |  ~", ".and() .or() .not(), and(), or(), not()"],
])}
{h2("Regular expressions and your own functions", "functions")}
{tabs('''
@bot.message(r"\\b(xau|gold)\\b")              # a string is a regular expression, case ignored
async def gold(msg): ...

async def is_vip(event):                       # may be async: look it up in your database
    return await db.is_vip(event.author.id)

@bot.message(is_vip)
async def vip(msg): ...
''', '''
bot.message(/\\b(xau|gold)\\b/i, (msg) => { /* … */ });

const isVip = async (event) => db.isVip(event.author.id); // may be async

bot.message(isVip, (msg) => { /* … */ });
''')}
</section>"""


@page("routers", "Routers, middleware and plugins", "Guides", "router include middleware use plugin structure files")
def _():
    return f"""
<section>
<h1>Routers, middleware and plugins</h1>
{h2("Routers: a bot in several files", "routers")}
{tabs('''
# shop.py
from hushavia import Router
shop = Router()

@shop.command("shop")
async def open_shop(msg): ...

@shop.button(prefix="item:")
async def item(press): ...

# bot.py
from shop import shop
bot.include(shop)
''', '''
// shop.js
const { Router } = require('hushavia');
const shop = new Router();
shop.command('shop', (msg) => { /* … */ });
shop.button({ prefix: 'item:' }, (press) => { /* … */ });
module.exports = shop;

// bot.js
bot.include(require('./shop'));
''')}
<p>A router has the same handlers as the bot. Routers can include other routers. Handlers are tried in the order they were added.</p>
{h2("Middleware", "middleware")}
{tabs('''
@bot.middleware                      # on the bot: runs for every event
async def language(event, next):
    event.lang = "en"                # handlers can read event.lang
    return await next()

@shop.middleware                     # on a router: runs around that router's handlers
async def vip_only(event, next):
    if event.author.id not in VIP:
        return await event.answer("VIP only")   # not calling next() stops the event here
    return await next()
''', '''
bot.use(async (event, next) => {     // on the bot: runs for every event
  event.lang = 'en';                 // handlers can read event.lang
  return next();
});

shop.use(async (event, next) => {    // on a router: runs around that router's handlers
  if (!VIP.has(event.author.id)) return event.answer('VIP only'); // not calling next() stops it here
  return next();
});
''')}
{h2("Plugins", "plugins")}
<p>A plugin is a function that returns a new router. Share it between bots, or publish it as a package.</p>
{tabs('''
def welcome(text="Welcome!"):
    r = Router()
    @r.command("start")
    async def start(msg):
        await msg.reply(text)
    return r

bot.plugin(welcome, text="Hello from the shop")
''', '''
const welcome = ({ text = 'Welcome!' } = {}) =>
  new Router().command('start', (msg) => msg.reply(text));

bot.plugin(welcome, { text: 'Hello from the shop' });
''')}
</section>"""


@page("conversations", "Conversations", "Guides", "state steps fsm storage file redis cancel")
def _():
    return f"""
<section>
<h1>Conversations</h1>
<p>Ask questions one after another and remember the answers. The current step belongs to one person in one chat.</p>
{tabs('''
from hushavia import Bot, F, State, States

bot = Bot()

class Signup(States):
    name = State()
    phone = State()

@bot.command("signup")
async def signup(msg):
    await msg.state.set(Signup.name)
    await msg.answer("Your name?")

@bot.message(state=Signup.name)
async def name(msg):
    await msg.state.update(name=msg.text)
    await msg.state.set(Signup.phone)
    await msg.answer("Your phone number?")

@bot.message(F.text.regexp(r"^\\+?\\d{10,13}$"), state=Signup.phone)
async def phone(msg):
    data = await msg.state.update(phone=msg.text)
    await msg.state.clear()
    await msg.answer(f"Thanks {data['name']}!")

@bot.message(state=Signup.phone)
async def bad_phone(msg):
    await msg.answer("That doesn't look like a phone number")

@bot.command("cancel", state="*")
async def cancel(msg):
    await msg.state.clear()
    await msg.answer("Cancelled")
''', '''
const { Bot, F, states } = require('hushavia');
const bot = new Bot();
const Signup = states('Signup', ['name', 'phone']);

bot.command('signup', async (msg) => {
  await msg.state.set(Signup.name);
  await msg.answer('Your name?');
});

bot.message({ state: Signup.name }, async (msg) => {
  await msg.state.update({ name: msg.text });
  await msg.state.set(Signup.phone);
  await msg.answer('Your phone number?');
});

bot.message(F.text.match(/^\\+?\\d{10,13}$/), { state: Signup.phone }, async (msg) => {
  const data = await msg.state.update({ phone: msg.text });
  await msg.state.clear();
  await msg.answer(`Thanks ${data.name}!`);
});

bot.message({ state: Signup.phone }, (msg) => msg.answer("That doesn't look like a phone number"));

bot.command('cancel', { state: '*' }, async (msg) => {
  await msg.state.clear();
  await msg.answer('Cancelled');
});
''')}
{h2("Which handler runs", "order")}
<p>First the handlers for the person's current step and the ones marked {c('state="*"')} (Node.js: {c("{ state: '*' }")}). Then the handlers without a state. Use {c("*")} for commands like /cancel that must work in the middle of a conversation. {c("state=Signup")} means any step of the group.</p>
{table(["", "Python", "Node.js"], [
    ["Go to a step", "await msg.state.set(Signup.name)", "await msg.state.set(Signup.name)"],
    ["Current step", "await msg.state.get()", "await msg.state.get()"],
    ["Save answers", "await msg.state.update(name=…)", "await msg.state.update({ name })"],
    ["Read answers", "await msg.state.data()", "await msg.state.data()"],
    ["End", "await msg.state.clear()", "await msg.state.clear()"],
    ["Outside a handler", "bot.state(chat_id, person_id)", "bot.state(chatId, personId)"],
])}
{h2("Where steps are kept", "storage")}
{tabs('''
from hushavia import Bot, FileStorage, RedisStorage

bot = Bot()                                                # memory: lost on restart
bot = Bot(storage=FileStorage("mybot-states.json"))        # a file: survives restarts
bot = Bot(storage=RedisStorage(redis_client, "mybot:prod"))  # Redis (redis.asyncio client)
''', '''
const { Bot, FileStorage, RedisStorage } = require('hushavia');

new Bot();                                                     // memory: lost on restart
new Bot(undefined, { storage: new FileStorage('mybot-states.json') }); // a file: survives restarts
new Bot(undefined, { storage: new RedisStorage(redisClient, 'mybot:prod') }); // Redis
''')}
{warn("Give every bot its own file or Redis prefix. Two bots sharing one would mix up their conversations.")}
</section>"""


@page("jobs", "Scheduled jobs", "Guides", "every daily later schedule timer cron time zone")
def _():
    return f"""
<section>
<h1>Scheduled jobs</h1>
{tabs('''
@bot.every(minutes=5)
async def check_prices(): ...

@bot.daily("08:30", tz="Asia/Karachi", days="mon-fri")
async def morning():
    await bot.send(CHANNEL_ID, "Good morning! Today's levels: …")

job = bot.later(60, remind, chat_id)    # once, in 60 seconds
job.cancel()                            # changed your mind
''', '''
bot.every({ minutes: 5 }, async () => { /* … */ });

bot.daily('08:30', { tz: 'Asia/Karachi', days: 'mon-fri' }, () =>
  bot.send(CHANNEL_ID, "Good morning! Today's levels: …"));

const job = bot.later(60, remind, chatId); // once, in 60 seconds
job.cancel();                              // changed your mind
''')}
{table(["", ""], [
    ["every", f"Again and again. The first run is after one interval; {c('now=True')} also runs it at start."],
    ["daily", f"At HH:MM in a time zone (UTC when none is given), summer time included. {c('days')}: {c('mon-fri')}, {c('sat,sun')} or a list."],
    ["later", "Once, after some seconds. Returns the job, so you can cancel it."],
])}
<p>Jobs run while the bot runs ({c("run()")}, {c("run_webhook()")}). With your own web server, call {c("bot.start_jobs()")} ({c("bot.startJobs()")}). A failing job goes to your error handler and runs again next time.</p>
{h2("Named timers that survive restarts", "named")}
<p>{c("later")} lives only in memory. For a reminder that must not be lost, use a named timer with a file or Redis storage. Overdue timers run once when the bot starts again.</p>
{tabs('''
bot = Bot(storage=FileStorage("mybot.json"))

async def remind(chat):
    await bot.send(chat, "Your trial ends tomorrow")

async def main():
    await bot.schedule(f"trial-{chat}", 86400, remind, chat)          # once, in a day
    await bot.schedule("daily-scan", 86400, scan, repeat=True)        # every day
    await bot.start_polling()
''', '''
const bot = new Bot(undefined, { storage: new FileStorage('mybot.json') });
const remind = (chat) => bot.send(chat, 'Your trial ends tomorrow');

await bot.schedule(`trial-${chat}`, 86400, () => remind(chat));        // once, in a day
await bot.schedule('daily-scan', 86400, scan, { repeat: true });       // every day
await bot.startPolling();
''')}
<p>Register the same names, with their functions, every time the bot starts. A failed timer tries again after 30 seconds. Make the function safe to run twice, because the bot could stop just after it ran and before that was saved.</p>
</section>"""


@page("running", "Polling and webhooks", "Guides", "run polling webhook server deploy shutdown drain fastapi express")
def _():
    return f"""
<section>
<h1>Polling and webhooks</h1>
<p>There are two ways to receive events. Both give your handlers the same events.</p>
{table(["", "Polling", "Webhook"], [
    ["How", "Your bot asks Hushavia for new events", "Hushavia sends each event to your https address"],
    ["Needs", "Nothing: works on a laptop or behind a router", "A public https address"],
    ["Best for", "Starting out, small and medium bots", "Large bots, servers that sleep between requests"],
])}
{h2("Polling", "polling")}
{tabs('''
bot.run()        # blocks; Ctrl+C stops it cleanly
''', '''
bot.run();       // Ctrl+C stops it cleanly
''')}
<p>Run one polling process per bot. Events from one chat are handled in order, and different chats are handled in parallel. The library moves on only after the handlers finish, so a crash means the events come again. If three batches in a row fail, polling stops with the error so you can fix it.</p>
{h2("Webhook with the built-in server", "builtin")}
{tabs('''
import asyncio, os

async def setup():
    hook = await bot.set_webhook("https://bot.example.com/hushavia")
    print("keep this secret:", hook["secret"])        # store it, e.g. in HOOK_SECRET
# asyncio.run(setup())  — once

bot.run_webhook(os.environ["HOOK_SECRET"], port=8080, path="/hushavia")
''', '''
// once:
// const hook = await bot.setWebhook('https://bot.example.com/hushavia');
// console.log('keep this secret:', hook.secret);   // store it, e.g. in HOOK_SECRET

bot.runWebhook(process.env.HOOK_SECRET, { port: 8080, path: '/hushavia' });
''')}
<p>Put it behind https, for example with nginx or Caddy. It answers 401 to unsigned requests, 2xx after your handlers finish and 503 when they fail or the bot is busy. Hushavia then tries the event again.</p>
{h2("Webhook in your own web framework", "framework")}
{tabs('''
# FastAPI
from fastapi import FastAPI, Request, Response

app = FastAPI()

@app.post("/hushavia")
async def hook(request: Request):
    body = await request.body()                          # the exact bytes that were signed
    ok = await bot.handle_webhook(body, request.headers.get("x-hushavia-signature", ""), SECRET)
    return Response(status_code=200 if ok else 401)

@app.on_event("startup")
async def jobs():
    bot.start_jobs()
''', '''
// Express
const express = require('express');
const app = express();

app.post('/hushavia', express.raw({ type: '*/*' }), async (req, res) => {
  try {
    const ok = await bot.handleWebhook(req.body, req.get('x-hushavia-signature'), SECRET);
    res.sendStatus(ok ? 200 : 401);
  } catch (e) {
    res.sendStatus(503);                                   // Hushavia will try again
  }
});
bot.startJobs();
app.listen(8080);
''')}
{warn("Pass the raw body exactly as received. Parsing it as JSON first changes the bytes, and the signature check fails.")}
{h2("Stopping cleanly", "shutdown")}
<p>Polling: Ctrl+C or {c("bot.stop()")}. Running handlers finish first. Your own web server: stop taking requests, then {c("await bot.drain()")} waits for the events already received.</p>
{h2("Delivery", "delivery")}
<p>An event can arrive more than once, for example after a crash. The library remembers recent event ids and skips repeats. For payments and orders, also use your own unique ids and database constraints.</p>
</section>"""


@page("groups", "Groups and channels", "Guides", "admin ban mute promote demote join request members leave invite link photo title permissions limit restrict profile photos")
def _():
    return f"""
<section>
<h1>Groups and channels</h1>
<p>Add the bot to a group or channel and make it an admin with the rights it needs.</p>
{tabs('''
info = await bot.conversation(group)                   # id, kind, title, description
size = await bot.conversation_size(group)              # {"members": 120}
admins = await bot.admins(group)
member = await bot.member(group, person)              # role: owner, admin, member, not_member

await bot.mute(group, person, minutes=30)             # 0 lifts the mute
await bot.ban(group, person)                          # removes them
await bot.unban(group, person)                        # lets them join again
await bot.promote(group, person, {"delete_messages": True, "pin_messages": True})
await bot.demote(group, person)
await bot.leave(group)
''', '''
const info = await bot.conversation(group);            // id, kind, title, description
const size = await bot.conversationSize(group);        // { members: 120 }
const admins = await bot.admins(group);
const member = await bot.member(group, person);        // role: owner, admin, member, not_member

await bot.mute(group, person, 30);                     // 0 lifts the mute
await bot.ban(group, person);                          // removes them
await bot.unban(group, person);                        // lets them join again
await bot.promote(group, person, { delete_messages: true, pin_messages: true });
await bot.demote(group, person);
await bot.leave(group);
''')}
<p>Rights for {c("promote")}: {c("change_info")}, {c("delete_messages")}, {c("ban_users")}, {c("invite_users")}, {c("pin_messages")}, {c("post_messages")}, {c("manage_voice_chats")}, {c("add_admins")}. Only the rights you set to true are given, and the bot can only give rights it has.</p>
{warn("Check who asked before you moderate. A /ban command should first make sure the person sending it is an admin.")}
{h2("Name, photo and what members may send", "settings")}
<p>These need the <code>change_info</code> right.</p>
{tabs('''
await bot.set_title(group, "Gold Signals VIP")
await bot.set_description(group, "Daily XAUUSD levels")
await bot.set_photo(group, "logo.png")                 # a path or bytes; remove_photo(group) removes it

perms = await bot.set_permissions(group, links=False, media=False)
# {"media": False, "voice": True, "polls": True, "stickers": True, "links": False}
''', '''
await bot.setTitle(group, 'Gold Signals VIP');
await bot.setDescription(group, 'Daily XAUUSD levels');
await bot.setPhoto(group, 'logo.png');                 // a path or a Buffer; removePhoto(group) removes it

const perms = await bot.setPermissions(group, { links: false, media: false });
// { media: false, voice: true, polls: true, stickers: true, links: false }
''')}
{table(["Switch", "When it is off, members can't send"], [
    ["media", "Photos, videos and files"],
    ["voice", "Voice messages and round videos"],
    ["polls", "Polls"],
    ["stickers", "Stickers and GIFs"],
    ["links", "Messages with links"],
])}
<p>Only the switches you pass change. Admins can always send everything.</p>
{h2("Limits for one member", "limits")}
<p>Stop one person from sending some things, for a while or until you lift it. Needs the <code>ban_users</code> right.</p>
{tabs('''
await bot.limit(group, person, links=False, media=False, minutes=60)   # minutes=0: until lifted
info = await bot.member(group, person)     # info["limits"]: their switches and "until"
await bot.limit(group, person, links=True, media=True)                 # all allowed again lifts it
''', '''
await bot.limit(group, person, { links: false, media: false }, { minutes: 60 }); // 0: until lifted
const info = await bot.member(group, person);    // info.limits: their switches and until
await bot.limit(group, person, { links: true, media: true });                 // all allowed again lifts it
''')}
<p>Mute ({c("bot.mute")}) stops everything; a limit stops only what you choose.</p>
{h2("Profile photos", "photos")}
{tabs('''
r = await bot.profile_photos(person)
if r["total"]:
    url = r["photos"][0]["url"]
''', '''
const r = await bot.profilePhotos(person);
if (r.total) console.log(r.photos[0].url);
''')}
<p>Only for people who started the bot or share a group with it, and only when their privacy settings let others see the photo.</p>
{h2("Invite links", "invites")}
<p>These need the <code>invite_users</code> right. Give each place you share the group its own link, so you can see where people came from.</p>
{tabs('''
link = await bot.create_invite(group, name="Facebook ad", expire_hours=48, limit=100)
print(link["link"])                       # https://hushavia.com/i/…

for l in (await bot.invites(group))["links"]:
    print(l["name"], l["joined"], "joined", "(ended)" if l["expired"] else "")

await bot.revoke_invite(group, link["link"])   # stops it working
await bot.new_primary_invite(group)            # a new main link; the old one stops working
''', '''
const link = await bot.createInvite(group, { name: 'Facebook ad', expireHours: 48, limit: 100 });
console.log(link.link);                         // https://hushavia.com/i/…

for (const l of (await bot.invites(group)).links) console.log(l.name, l.joined, 'joined', l.expired ? '(ended)' : '');

await bot.revokeInvite(group, link.link);       // stops it working
await bot.newPrimaryInvite(group);              // a new main link; the old one stops working
''')}
{h2("Join requests", "join")}
{tabs('''
@bot.on("boost")
async def promoted(event):
    b = event["boost"]                   # {conversation, by, days, coins, added_at, ends_at}
    await bot.send(b["conversation"]["id"], f"Thanks {b['by']['name']} for promoting us for {b['days']} days!")

history = await bot.boosts(channel)      # {promoted_until, boosts: [...]}

@bot.on("join_request")
async def ask(event):
    r = event["join_request"]
    await bot.answer_join(r["conversation"]["id"], r["person"]["id"], approve=True)
''', '''
bot.on('boost', async ({ boost: b }) => {   // {conversation, by, days, coins, added_at, ends_at}
  await bot.send(b.conversation.id, `Thanks ${b.by.name} for promoting us for ${b.days} days!`);
});

const history = await bot.boosts(channel); // {promoted_until, boosts: [...]}

bot.on('join_request', ({ join_request: r }) => bot.answerJoin(r.conversation.id, r.person.id, true));
''')}
</section>"""


@page("payments", "Payments with coins", "Guides", "invoice coins pay refund fee gift budget paid photo video purchase")
def _():
    return f"""
<section>
<h1>Payments with coins</h1>
<p>Verified bots can sell with Hushavia Coins. The buyer pays inside the app, and the coins, minus the platform fee, go to the bot owner.</p>
{tabs('''
@bot.command("buy")
async def buy(msg):
    ref = f"vip-{msg.author.id}-{int(time.time())}"      # your own unique order id
    inv = await bot.create_invoice(msg.conversation.id, "VIP for 30 days", 100, ref)
    await msg.reply("VIP: 100 coins", buttons=[[{"label": "Pay", "link": inv["url"]}]])

async def check(ref):
    inv = await bot.get_invoice(ref)
    if inv["status"] == "paid":
        ...                                              # deliver, once
''', '''
bot.command('buy', async (msg) => {
  const ref = `vip-${msg.author.id}-${Date.now()}`;       // your own unique order id
  const inv = await bot.createInvoice(msg.conversation.id, 'VIP for 30 days', 100, ref);
  await msg.reply('VIP: 100 coins', { buttons: [[{ label: 'Pay', link: inv.url }]] });
});

async function check(ref) {
  const inv = await bot.getInvoice(ref);
  if (inv.status === 'paid') { /* deliver, once */ }
}
''')}
{table(["Status", "Meaning"], [
    ["pending", "Waiting for the buyer"],
    ["paid", "Paid. Deliver what was bought."],
    ["expired", "Not paid in time. Nothing to deliver."],
    ["refunded", "You returned the coins."],
])}
{h2("Refunds", "refunds")}
{tabs('''
await bot.refund_invoice(ref)    # within 7 days of payment
''', '''
await bot.refundInvoice(ref);    // within 7 days of payment
''')}
{note("Always check the invoice on your server before you deliver. Never trust a message that says someone has paid.")}
{h2("Paid photos and videos", "paid")}
{tabs('''
post = await bot.send_paid(chat, "chart.png", price=15, text="Today's full chart", payload="chart-1219")

@bot.on("paid_purchase")
async def bought(event):
    p = event["paid_purchase"]           # {person, payload, message, amount}
    await bot.send(p["person"]["id"], "Thanks! Enjoy the chart.")

buyers = await bot.paid_buyers(post["id"])
again = await bot.send_paid(chat, file_id=post["attachment"]["file_id"], price=10)
''', '''
const post = await bot.sendPaid(chat, 'chart.png', 15, "Today's full chart", { payload: 'chart-1219' });

bot.on('paid_purchase', async (event) => {
  const p = event.paid_purchase;         // {person, payload, message, amount}
  await bot.send(p.person.id, 'Thanks! Enjoy the chart.');
});

const buyers = await bot.paidBuyers(post.id);
const again = await bot.sendPaid(chat, { fileId: post.attachment.file_id }, 10);
''')}
<p>People see a blurred preview and the price; once they pay, it opens for them like any photo or video and stays open. It can't be forwarded. The coins go to you minus the same fee as invoices. A verified bot that accepts coins can send paid posts in private chats, groups and channels.</p>
{h2("Coin gifts", "gifts")}
{tabs('''
@bot.command("daily")
async def daily(msg):
    try:
        await bot.send_gift(msg.author.id, 5, "Daily reward")
        await msg.reply("5 coins are on their way 🪙")
    except APIError as e:
        if e.code in ("budget_used", "gifts_off", "owner_balance"):
            await msg.reply("No rewards left this month — try again later.")
        else:
            raise

left = (await bot.gift_budget())["left"]
''', '''
bot.command('daily', async (msg) => {
  try {
    await bot.sendGift(msg.author.id, 5, 'Daily reward');
    await msg.reply('5 coins are on their way 🪙');
  } catch (e) {
    if (['budget_used', 'gifts_off', 'owner_balance'].includes(e.code)) await msg.reply('No rewards left this month — try again later.');
    else throw e;
  }
});

const { left } = await bot.giftBudget();
''')}
<p>Gifts are paid from your own coins. In the <a href="/developers/console/">Bot Console</a>, set how many coins the bot may give each month (0, the default, turns gifts off). The bot can give coins only to people who have a chat with it.</p>
</section>"""


@page("business", "Business accounts", "Guides", "business connection chatbot customer reply as owner story plus")
def _():
    return f"""
<section>
<h1>Business accounts</h1>
<p>People with Hushavia Plus can connect a bot to their own account in <b>Settings → Hushavia Business → Chatbot</b>. The bot then gets the messages of their private chats and can answer customers for them.</p>
{tabs('''
@bot.on("business_connection")
async def connected(event):
    c = event["business_connection"]     # {id, person, can_reply, can_post_stories, enabled, ...}
    print("connected" if c["enabled"] else "disconnected", c["person"]["name"])

@bot.business_message(F.text.contains("price"))
async def price(msg):
    await bot.typing(msg.conversation.id, business=msg.business)
    await msg.reply("The gold ring is Rs 25,000. Delivery takes 2 days.")   # sent as the person
''', '''
bot.on('business_connection', (event) => {
  const c = event.business_connection;   // {id, person, can_reply, can_post_stories, enabled, ...}
  console.log(c.enabled ? 'connected' : 'disconnected', c.person.name);
});

bot.businessMessage(F.text.includes('price'), async (msg) => {
  await bot.typing(msg.conversation.id, 'typing', { business: msg.business });
  await msg.reply('The gold ring is Rs 25,000. Delivery takes 2 days.');   // sent as the person
});
''')}
{table(["Rule", "Why"], [
    ["Text only, no buttons", "The answer comes from a real person's account"],
    ["Within 24 hours of the customer's last message", "Bots answer; they don't start conversations"],
    ["Marked “via @yourbot”", "Everyone can see a bot wrote it"],
    ["Only the chats the person chose", "All chats, contacts, non-contacts or only new chats"],
    ["Paused chats are skipped", "The person can take over any chat with one tap"],
])}
{h2("Stories", "stories")}
{tabs('''
await bot.post_story(connection_id, "sale.jpg", "Eid sale — 20% off", everyone=True)
''', '''
await bot.postStory(connectionId, 'sale.jpg', 'Eid sale — 20% off', { everyone: true });
''')}
<p>Only when the person allowed “Can post stories”. {c("business_connection(id)")} tells you what they allowed.</p>
{note("A business connection ends when the person disconnects the bot or their Hushavia Plus ends; calls with it then fail with an error you can catch.")}
</section>"""


@page("login", "Login and mini apps", "Guides", "login with hushavia website oauth mini app init data")
def _():
    return f"""
<section>
<h1>Login and mini apps</h1>
{h2("Login with Hushavia on your website", "login")}
<p>People log in to your website with their Hushavia account. First add your website's address under <b>Login origins</b> in the bot's settings in the Developer Console.</p>
{tabs('''
await bot.get_me()                                   # once, so the library knows the bot's username
url = bot.login_url("https://example.com/auth/hushavia", state=random_state)
# send the visitor to url; they come back to /auth/hushavia?code=…&state=…

person = await bot.login_exchange(code, "https://example.com/auth/hushavia")
# {"id", "first_name", "last_name", "username", "avatar_url"}
''', '''
await bot.getMe();                                   // once, so the library knows the bot's username
const url = bot.loginUrl('https://example.com/auth/hushavia', randomState);
// send the visitor to url; they come back to /auth/hushavia?code=…&state=…

const person = await bot.loginExchange(code, 'https://example.com/auth/hushavia');
// { id, first_name, last_name, username, avatar_url }
''')}
<p>Check that {c("state")} is the one you gave. A code works once, for two minutes, and only with the same address.</p>
{h2("Mini apps: who opened it", "miniapp")}
<p>Your mini app page sends {c("Hushavia.initData")} to your server. Check it there before you trust it:</p>
{tabs('''
from hushavia import mini_login

def consume(launch_id, expires):           # must save launch_id once; True only the first time
    return db.insert_unique(launch_id, expires)

user = mini_login(init_data, os.environ["HUSHAVIA_KEY"], consume)
if user is None:
    ...  # not genuine, too old or already used
''', '''
const { miniLogin } = require('hushavia');

const consume = async (launchId, expires) => db.insertUnique(launchId, expires); // true only the first time

const user = await miniLogin(initData, process.env.HUSHAVIA_KEY, consume);
if (!user) { /* not genuine, too old or already used */ }
''')}
</section>"""


@page("tools", "Testing, translations and errors", "Guides", "test testbot i18n translate errors apierror retry limits cli")
def _():
    return f"""
<section>
<h1>Testing, translations and errors</h1>
{h2("Test without a server", "testing")}
{tabs('''
from hushavia import TestBot

async def test_start():
    bot = TestBot()
    bot.include(my_router)                       # or bot.plugin(my_plugin)
    assert await bot.feed("/start")              # True when a handler ran
    method, params = bot.calls[0]
    assert method == "message.send" and "Hello" in params["text"]
''', '''
const { TestBot } = require('hushavia');
const assert = require('assert');

const bot = new TestBot();
bot.include(myRouter);                           // or bot.plugin(myPlugin)
assert.ok(await bot.feed('/start'));             // true when a handler ran
const [method, params] = bot.calls[0];
assert.equal(method, 'message.send');
''')}
<p>{c("TestBot")} records every call instead of sending it. Give it answers for methods your code reads, for example {c('TestBot({"invoice.get": {"status": "paid"}})')}.</p>
{h2("Translations", "i18n")}
{tabs('''
from hushavia import I18n

tr = I18n({"en": {"hi": "Hello {name}"}, "ur": {"hi": "…"}}, fallback="en")
await msg.reply(tr.t(user_language, "hi", name=msg.author.name))
''', '''
const { I18n } = require('hushavia');

const tr = new I18n({ en: { hi: 'Hello {name}' }, ur: { hi: '…' } }, 'en');
await msg.reply(tr.t(userLanguage, 'hi', { name: msg.author.name }));
''')}
<p>It tries the exact language, then the base language (for example {c("en")} for {c("en-GB")}), then the fallback.</p>
{h2("Errors from the API", "errors")}
{tabs('''
from hushavia import APIError

try:
    await bot.send(chat, "Hi")
except APIError as e:
    print(e.status, e.code, str(e), e.retry_after)
''', '''
const { APIError } = require('hushavia');

try {
  await bot.send(chat, 'Hi');
} catch (e) {
  if (e instanceof APIError) console.log(e.status, e.code, e.message, e.retryAfter);
}
''')}
{table(["code", "What to do"], [
    ["invalid_input", "A parameter is missing or wrong. The message says which."],
    ["invalid_token", "The key is wrong or was replaced. Use the new key."],
    ["no_rights", "The bot isn't allowed to do that here, for example it isn't an admin."],
    ["chat_not_found", "The bot isn't in that conversation, or the person hasn't started it."],
    ["rate_limited", "Too fast. Waits of up to a minute are handled for you; longer ones come back with retry_after."],
])}
{h2("Limits", "limits")}
<p>About 30 messages a minute in one private chat and 20 a minute in one group or channel. Forward and copy at most 50 messages in one call. The library waits out short slow-downs for you.</p>
{h2("Any API method", "call")}
{tabs('''
await bot.call("message.send", to=chat, text="Hi")
''', '''
await bot.call('message.send', { to: chat, text: 'Hi' });
''')}
<p>Every method of the <a href="/developers/#methods">Bot API</a> can be called this way, including ones newer than your library version.</p>
</section>"""


REFERENCE = [
    # (python, node, api method, what)
    ("Bot", None, None, None),
    ("get_me()", "getMe()", "profile.get", "The bot's own profile"),
    ("update_profile(name=, description=, app_url=)", "updateProfile({ name, description, appUrl })", "profile.update", "Change the bot's name, description or mini app"),
    ("set_commands({...})", "setCommands({...})", "commands.set", "The commands shown when people type /"),
    ("get_commands()", "getCommands()", "commands.get", "The current commands"),
    ("clear_commands()", "clearCommands()", "commands.clear", "Remove all commands"),
    ("call(method, **params)", "call(method, params)", "any", "Any API method"),
    ("Messages", None, None, None),
    ("send(to, text, buttons=, keyboard=, …)", "send(to, text, { buttons, keyboard, … })", "message.send", "A text message"),
    ("send_photo(to, photo, text)", "sendPhoto(to, photo, text)", "message.photo", "A photo from a path or bytes"),
    ("send_file(to, file, text)", "sendFile(to, file, text)", "message.file", "Any file"),
    ("send_video(to, file, text)", "sendVideo(to, file, text)", "message.video", "A video"),
    ("send_audio(to, file, text)", "sendAudio(to, file, text)", "message.audio", "A music track"),
    ("send_voice(to, file, text)", "sendVoice(to, file, text)", "message.voice", "A voice note"),
    ("send_album(to, items)", "sendAlbum(to, items)", "message.album", "2–10 photos/videos, or 2–10 audio tracks"),
    ("replace_media(to, message, item)", "replaceMedia(to, message, item)", "message.replace", "Swap the photo, video or file of a sent message"),
    ("send_poll(to, question, options, …)", "sendPoll(to, question, options, {...})", "poll.send", "A poll or quiz"),
    ("stop_poll(to, message)", "stopPoll(to, message)", "poll.stop", "Close a poll"),
    ("send_place(to, lat, lng, title, live_minutes=)", "sendPlace(to, lat, lng, title, { liveMinutes })", "place.send", "A place on the map, or a live location"),
    ("update_place(to, message, lat, lng) · stop_place(to, message)", "updatePlace(to, message, lat, lng) · stopPlace(to, message)", "place.update · place.stop", "Move or stop a live location"),
    ("send_dice(to, emoji)", "sendDice(to, emoji)", "dice.send", "A dice or game emoji with a random value"),
    ("send_round_video(to, file)", "sendRoundVideo(to, file)", "message.round_video", "A round video message"),
    ("send_sticker(to, sticker)", "sendSticker(to, sticker)", "sticker.send", "A sticker from a pack"),
    ("create_sticker_pack(title, name) · sticker_pack(pack) · delete_sticker_pack(pack)", "createStickerPack(title, name) · stickerPack(pack) · deleteStickerPack(pack)", "sticker.pack.create · .get · .delete", "The bot's sticker packs"),
    ("add_sticker(pack, image, emoji) · remove_sticker(sticker)", "addSticker(pack, image, emoji) · removeSticker(sticker)", "sticker.add · sticker.remove", "Stickers in a pack"),
    ("send_contact(to, name, phone=, email=)", "sendContact(to, name, { phone, email })", "contact.send", "A contact card"),
    ("typing(to, activity)", "typing(to, activity)", "activity.show", "\"typing…\" and similar"),
    ("edit(to, message, text, buttons=)", "edit(to, message, text, { buttons })", "message.edit", "Change a message's text"),
    ("edit_buttons(to, message, buttons)", "editButtons(to, message, buttons)", "message.buttons", "Change only the buttons"),
    ("delete(to, message)", "delete(to, message)", "message.delete", "Delete a message"),
    ("pin(to, message) · unpin(to, message)", "pin(to, message) · unpin(to, message)", "message.pin · message.unpin", "Pin or unpin"),
    ("forward(to, from_, message)", "forward(to, from, message)", "message.forward", "Forward a message"),
    ("react(to, message, emoji)", "react(to, message, emoji)", "message.react", "React with an emoji"),
    ("file_info(file_id) · download(file_id)", "fileInfo(fileId) · download(fileId)", "file.get", "File details, and its bytes"),
    ("Presses and inline", None, None, None),
    ("answer_button(press, notice, alert=, link=)", "answerButton(press, notice, { alert, link })", "button.reply", "Answer a press (press.answer() does this)"),
    ("answer_inline(search, results)", "answerInline(search, results)", "inline.reply", "Results for inline search (search.reply())"),
    ("Groups and channels", None, None, None),
    ("conversation(to)", "conversation(to)", "conversation.get", "A conversation's details"),
    ("conversation_size(to)", "conversationSize(to)", "conversation.size", "How many members"),
    ("member(to, person)", "member(to, person)", "conversation.member", "Someone's role and rights"),
    ("admins(to)", "admins(to)", "conversation.admins", "The admins"),
    ("mute(to, person, minutes=60)", "mute(to, person, minutes)", "member.mute", "Mute; 0 lifts it"),
    ("ban(to, person) · unban(to, person)", "ban(to, person) · unban(to, person)", "member.remove · member.allow-back", "Remove, or let back in"),
    ("promote(to, person, rights) · demote(to, person)", "promote(to, person, rights) · demote(to, person)", "member.promote · member.demote", "Make or unmake an admin"),
    ("answer_join(to, person, approve)", "answerJoin(to, person, approve)", "join.answer", "Accept or decline a join request"),
    ("leave(to)", "leave(to)", "conversation.leave", "The bot leaves"),
    ("limit(to, person, minutes=, **switches)", "limit(to, person, switches, { minutes })", "member.limit", "What one member may send"),
    ("profile_photos(person)", "profilePhotos(person)", "person.photos", "A person's profile photo"),
    ("set_title(to, title) · set_description(to, text)", "setTitle(to, title) · setDescription(to, text)", "conversation.title · conversation.description", "Rename, describe"),
    ("set_photo(to, photo) · remove_photo(to)", "setPhoto(to, photo) · removePhoto(to)", "conversation.photo", "The group photo"),
    ("set_permissions(to, **switches)", "setPermissions(to, switches)", "conversation.permissions", "What members may send"),
    ("create_invite(to, name=, expire_hours=, limit=)", "createInvite(to, { name, expireHours, limit })", "invite.create", "A new invite link"),
    ("invites(to) · revoke_invite(to, link) · new_primary_invite(to)", "invites(to) · revokeInvite(to, link) · newPrimaryInvite(to)", "invite.list · invite.revoke · invite.primary", "Manage invite links"),
    ("Coins and login", None, None, None),
    ("create_invoice(to, title, amount, reference)", "createInvoice(to, title, amount, reference)", "invoice.create", "A coin invoice"),
    ("get_invoice(reference)", "getInvoice(reference)", "invoice.get", "Its status"),
    ("refund_invoice(reference)", "refundInvoice(reference)", "invoice.refund", "Return the coins (7 days)"),
    ("send_paid(to, file, price, text, payload=) · paid_buyers(message)", "sendPaid(to, file, price, text, { payload }) · paidBuyers(message)", "paid.send · paid.buyers", "Paid photos and videos"),
    ("send_gift(person, amount, note) · gift_budget()", "sendGift(person, amount, note) · giftBudget()", "gift.send · gift.budget", "Coins from your monthly gift budget"),
    ("boosts(to)", "boosts(to)", "conversation.boosts", "A channel's promotions"),
    ("Business accounts", None, None, None),
    ("business_connection(connection)", "businessConnection(connection)", "business.get", "A business connection"),
    ("send(to, text, business=) · typing(to, business=)", "send(to, text, { business }) · typing(to, activity, { business })", "message.send · activity.show", "Answer as the person"),
    ("post_story(business, file, caption)", "postStory(business, file, caption)", "story.post", "A story on their profile"),
    ("login_url(redirect_uri, state)", "loginUrl(redirectUri, state)", "", "Where to send a visitor to log in"),
    ("login_exchange(code, redirect_uri)", "loginExchange(code, redirectUri)", "login.exchange", "The person who logged in"),
    ("Events and running", None, None, None),
    ("run() · start_polling() · stop()", "run() · startPolling() · stop()", "events.poll", "Long polling"),
    ("set_webhook(url) · remove_webhook()", "setWebhook(url) · removeWebhook()", "hook.set · hook.remove", "Turn webhooks on or off"),
    ("webhook_status() · failed_hooks() · retry_hook(id)", "webhookStatus() · failedHooks() · retryHook(id)", "hook.status · hook.failed · hook.retry", "Check and retry deliveries"),
    ("run_webhook(secret) · handle_webhook(body, sig, secret)", "runWebhook(secret) · handleWebhook(body, sig, secret)", "", "Receive webhooks"),
    ("drain()", "drain()", "", "Wait for events already received"),
    ("every() · daily() · later() · schedule()", "every() · daily() · later() · schedule()", "", "Scheduled jobs"),
    ("process(event)", "process(event)", "", "Run handlers for one event"),
]


@page("reference", "Library reference", "Reference", "methods list all functions api")
def _():
    rows = []
    for py, js, api, what in REFERENCE:
        if js is None:
            rows.append(f'<tr><th colspan="4">{esc(py)}</th></tr>')
        else:
            rows.append(f"<tr><td><code>{esc(py)}</code></td><td><code>{esc(js)}</code></td><td>{esc(api) if api else '—'}</td><td>{esc(what)}</td></tr>")
    return f"""
<section>
<h1>Library reference</h1>
<p>Every function of the bot, with the Bot API method it calls. The <a href="/developers/#methods">API reference</a> lists every parameter.</p>
<div class="tbl"><div class="scroll"><table class="ref"><tr><th>Python</th><th>Node.js</th><th>API method</th><th>What it does</th></tr>{''.join(rows)}</table></div></div>
{h2("Handlers", "handlers")}
{table(["Python", "Node.js"], [
    ["@bot.command(*names, *filters, state=)", "bot.command(names, ...filters, [{ state }], fn)"],
    ["@bot.message(*filters, kinds=, state=)", "bot.message(...filters, [{ kinds, state }], fn)"],
    ["@bot.button(data, *filters, prefix=, state=)", "bot.button(data, ...filters, [{ prefix, state }], fn)"],
    ["@bot.inline · @bot.app_data · @bot.on(kind)", "bot.inline(fn) · bot.appData(fn) · bot.on(kind, fn)"],
    ["@bot.middleware · @bot.error", "bot.use(fn) · bot.catch(fn)"],
    ["bot.include(router) · bot.plugin(factory, **options)", "bot.include(router) · bot.plugin(factory, options)"],
])}
{h2("Classes", "classes")}
{table(["", ""], [
    ["Bot(key=None, *, base=None, storage=None, …)", "The bot. Without a key it reads HUSHAVIA_KEY."],
    ["Router", "A group of handlers"],
    ["F · Filter", "Filters"],
    ["State · States (Node.js: states())", "Conversation steps"],
    ["MemoryStorage · FileStorage · RedisStorage", "Where steps and timers are kept"],
    ["Menu · I18n · TestBot", "Menus with pages, translations, tests"],
    ["APIError", "An error answer from the API"],
    ["verify_hook · mini_login (Node.js: verifyHook · miniLogin)", "Check webhook signatures and mini app launches"],
])}
</section>"""


# ====================================================================== layout
NAV_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 7h16M4 12h16M4 17h16"/></svg>'


def nav(current):
    out, group = [], None
    for p in PAGES:
        if p["group"] != group:
            group = p["group"]
            out.append(f"<h4>{group}</h4>")
        on = ' class="on" aria-current="page"' if p["slug"] == current else ""
        out.append(f'<a href="/developers/library/{p["slug"]}.html"{on} data-k="{esc(p["k"])}">{esc(p["title"])}</a>')
    out.append('<h4>More</h4><a href="/developers/" data-k="api methods events hooks">Bot API reference</a>'
               '<a href="/developers/console/" data-k="keys logs">Developer Console</a>'
               '<a href="https://pypi.org/project/hushavia/" data-k="python">Python package</a>'
               '<a href="https://www.npmjs.com/package/hushavia" data-k="node npm">Node.js package</a>'
               '<a href="https://github.com/itman318/hushavia-sdk" data-k="github source code issues bugs changelog">Source code and issues</a>')
    return "".join(out)


def render(i, p):
    prev_p = PAGES[i - 1] if i else None
    next_p = PAGES[i + 1] if i + 1 < len(PAGES) else None
    pn = ""
    if prev_p or next_p:
        left = f'<a class="btn ghost" href="/developers/library/{prev_p["slug"]}.html">← {esc(prev_p["title"])}</a>' if prev_p else "<span></span>"
        right = f'<a class="btn ghost" href="/developers/library/{next_p["slug"]}.html">{esc(next_p["title"])} →</a>' if next_p else ""
        pn = f'<nav class="pager" aria-label="Pages">{left}{right}</nav>'
    title = "Hushavia library" if p["slug"] == "index" else f'{p["title"]} · Hushavia library'
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{esc(title)}</title>
<meta name="description" content="The official Hushavia library for Python and Node.js: {esc(p['title'].lower())}.">
<meta name="theme-color" content="#6d4aff">
<link rel="icon" href="/web/icon.svg">
<link rel="preload" href="/web/fonts/PlusJakartaSans-Regular.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="/developers/docs.css?v=2">
<link rel="stylesheet" href="/developers/library/library.css?v=1">
</head>
<body>
<header class="top">
  <div class="in">
    <button class="iconbtn menu" type="button" aria-label="Open the menu" aria-expanded="false" aria-controls="side">{NAV_ICON}</button>
    <a class="brand" href="/developers/library/"><img src="/web/icon.svg" alt=""> Hushavia <span class="tag">Library</span></a>
    <label class="search"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
      <input id="q" type="search" placeholder="Find a page" autocomplete="off" aria-label="Find a page"><kbd>/</kbd></label>
    <button class="iconbtn" id="theme" type="button" aria-label="Switch light or dark"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg></button>
  </div>
</header>
<div class="layout">
<nav class="side" id="side" aria-label="Pages">{nav(p["slug"])}</nav>
<main>
{p["body"]().strip()}
{pn}
<footer class="foot"><span>Hushavia library {VERSION}</span><span>Questions? Settings → Help &amp; support in the app · <a href="/">hushavia.com</a></span></footer>
</main>
</div>
<button class="iconbtn totop" id="totop" type="button" aria-label="Back to top"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M12 19V5M5 12l7-7 7 7"/></svg></button>
<script src="/developers/library/library.js?v=1"></script>
</body>
</html>
"""


def build():
    out = {}
    for i, p in enumerate(PAGES):
        _ids.clear()
        out[OUT / f'{p["slug"]}.html'] = render(i, p)
    return out


FORBIDDEN = re.compile(r"\b(claude|anthropic|chatgpt|openai|copilot|gemini|codex)\b", re.I)

if __name__ == "__main__":
    pages = build()
    for path, text in pages.items():
        if FORBIDDEN.search(text):
            raise SystemExit(f"{path.name}: names a tool that must not appear in the docs")
    if "--check" in sys.argv:
        stale = [p.name for p, t in pages.items() if not p.exists() or p.read_text() != t]
        if stale:
            raise SystemExit("Out of date (run backend/scripts/build-library-docs.py): " + ", ".join(stale))
        print(f"{len(pages)} library pages are current")
    else:
        for path, text in pages.items():
            path.write_text(text)
        print(f"wrote {len(pages)} pages")
