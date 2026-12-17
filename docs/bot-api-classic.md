# Hushavia Bot API — Classic

Use the Classic endpoint for libraries that speak the Telegram Bot API. Existing handlers
can work unchanged when they use the methods and options below. Create a Hushavia bot,
replace the token and both server URLs, and update any hard-coded user or chat IDs.
The native v2 API uses a different request format. Both interfaces share the same bot
and event queue, so run only one polling consumer or webhook per bot.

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
from telegram.ext import Application

app = (Application.builder().token("<classic token>")
       .base_url("https://<server>/api/classic/bot")
       .base_file_url("https://<server>/api/classic/file/bot")
       .build())
```

**Node.js · grammY**

```js
const bot = new Bot('<classic token>', { client: { apiRoot: 'https://<server>/api/classic' } });
```

**Python · pyTelegramBotAPI**

```python
import telebot
from telebot import apihelper

apihelper.API_URL = "https://<server>/api/classic/bot{0}/{1}"
apihelper.FILE_URL = "https://<server>/api/classic/file/bot{0}/{1}"
bot = telebot.TeleBot("<classic token>")
```

Test with `getMe` and send `/start` from a Hushavia account. Leading slash commands
include a `bot_command` entity so command handlers can match them. Group privacy filters
commands addressed to another bot. The Python Classic checks workflow runs all three
clients against a temporary local server and database.

## IDs

- A private chat is addressed by the **user's ID** (what `message.chat.id` and `message.from.id` show).
- Groups and channels use a **negative ID** (use the exact value returned in the update).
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
setMessageReaction · editMessageCaption · sendContact · getFile · logOut · close ·
getMyName · getMyDescription · getMyShortDescription · getChatMenuButton ·
setChatTitle · setChatDescription · promoteChatMember · copyMessages · forwardMessages ·
stopPoll · unpinAllChatMessages · createForumTopic · editForumTopic · closeForumTopic ·
reopenForumTopic · deleteForumTopic · unpinAllForumTopicMessages ·
unpinAllGeneralForumTopicMessages · getForumTopicIconStickers

### Compatibility details

- Profile descriptions and short bios are independent. Menu buttons apply to the whole bot.
- For promotion, explicitly set the desired rights. Omitted rights are off. To demote,
  send the supported rights as false. An admin can only grant rights it holds.
- Enable topics in the group first. Creating and changing topics requires change-info rights.
  Deletion requires delete-message rights. Unpinning requires pin rights. Use the returned
  `message_thread_id` for messages inside the topic. Custom emoji icons are unavailable.
- Inline articles accept `input_message_content.message_text`. A callback from a shared result
  contains an opaque `inline_message_id`. The originating bot can edit that text or keyboard
  for up to one hour after the tap, within the server edit window. A manual text edit ends access.
- Use batches of up to 100 increasing message IDs. Copies omit forward attribution.
  Group privacy, protected content and local forwarding rules still apply.
- Polls support 2–10 options and an optional duration of 5 minutes to 30 days. A bot can stop only a poll it sent in the specified chat.
  Bot polls work in private chats and groups. Poll owners receive aggregate `poll` updates.
  Only non-anonymous polls include individual `poll_answer` events.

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

This is a subset of the Telegram Bot API. Payments, games, stories, business connections,
non-text inline results, private-chat topics and localized profiles remain unsupported.
Check optional parameters and event types before moving a production bot.

Users and chats are Hushavia's own: people have to open your bot on Hushavia (or add it to a Hushavia
group) before it can message them.
