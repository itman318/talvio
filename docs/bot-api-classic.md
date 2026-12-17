# Hushavia Bot API — Classic

Many bots are written with ready-made bot libraries (for example aiogram or python-telegram-bot in
Python, grammY or Telegraf in Node.js). The Classic API lets those bots run on Hushavia **without
rewriting them**: you only point the library at Hushavia's address and use your Hushavia token.

## What you need

| | Value |
|---|---|
| Server address | `https://<your-hushavia-server>/api/classic` |
| Token | the **Classic token** shown when you create a bot (Settings → My bots), written `<id>:<secret>` |

Create the bot in the app first (Settings → My bots → New bot) and copy both values.

## Examples

**Python · aiogram 3**

```python
from aiogram import Bot
from aiogram.client.session.aiohttp import AiohttpSession
from aiogram.client.telegram import TelegramAPIServer

session = AiohttpSession(api=TelegramAPIServer.from_base("https://<server>/api/classic"))
bot = Bot(token="<classic token>", session=session)
```

**Python · python-telegram-bot 20+**

```python
app = (Application.builder().token("<classic token>")
       .base_url("https://<server>/api/classic/bot")
       .base_file_url("https://<server>/api/classic/file/bot")
       .build())
```

**Node.js · grammY**

```js
const bot = new Bot('<classic token>', { client: { apiRoot: 'https://<server>/api/classic' } });
```

Everything else in your bot stays the same.

## IDs

- A private chat is addressed by the **user's ID** (what `message.chat.id` and `message.from.id` show).
- Groups and channels use a **negative ID** (for example `-42`).
- Need an ID for your bot's settings (admin ID, VIP group ID…)? Message **@HushaviaIDBot**: it shows your ID,
  the ID of anyone whose message you forward to it, and — added to a group and sent `/id` — the group's ID.

## Request and response

- `POST {address}/bot<token>/<method>` — JSON, form or multipart (files in any field).
- Success: `{ "ok": true, "result": … }`
- Error: `{ "ok": false, "error_code": 400, "description": "Bad Request: …" }` (429 adds `parameters.retry_after`).
- Files: `getFile` returns `file_path`; download it from `{address}/file/bot<token>/<file_path>`.

## Supported methods

getMe · getUpdates · setWebhook · deleteWebhook · getWebhookInfo · sendMessage · sendPhoto ·
sendDocument · sendVideo · sendAudio · sendVoice · sendAnimation · sendSticker · sendPoll ·
sendMediaGroup · editMessageMedia · sendLocation · sendChatAction · editMessageText · editMessageReplyMarkup · deleteMessage ·
deleteMessages · forwardMessage · copyMessage · pinChatMessage · unpinChatMessage ·
answerCallbackQuery · answerInlineQuery · setMyCommands · getMyCommands · deleteMyCommands ·
setMyName · setMyDescription · setMyShortDescription · setChatMenuButton · getChat ·
getChatMember · getChatMemberCount · getChatAdministrators · banChatMember · unbanChatMember ·
restrictChatMember (mute) · leaveChat · approveChatJoinRequest · declineChatJoinRequest ·
setMessageReaction · editMessageCaption · sendContact · getFile · logOut · close

Group moderation requires the corresponding administrator permission. For `restrictChatMember`,
set `permissions.can_send_messages` to false to mute or true to lift a mute. The server rounds
the duration up to an hour, a day, a week or a year. The maximum and default mute is one year.

Updates: `message` (text, photos, files, locations, mini-app data and membership changes), `callback_query`, `inline_query` and `chat_join_request`.

Use `parse_mode` to convert HTML, MarkdownV2 or Markdown to Hushavia formatting.
For example, `<u>now</u>` becomes `++now++`. Links include the URL in parentheses.

Files: send them as uploads, by `file_id` from an earlier message, or by a public http(s) URL
(up to 20 MB).

Webhooks: `setWebhook` needs an https URL. If you pass `secret_token`, it is sent back in the
header your library already checks.

## Not available (yet)

The Classic API does not yet support payments, games, stories, business connections,
forum-topic management, `promoteChatMember` or editing by `inline_message_id`.

Users and chats are Hushavia's own: people have to open your bot on Hushavia (or add it to a Hushavia
group) before it can message them.
