"""Exercise real Python clients against the disposable local Classic test server."""
import asyncio
import os
import json
from pathlib import Path
import requests
from importlib.metadata import version

from aiogram import Bot as AioBot
from aiogram.types import InputPollOption
from aiogram.client.session.aiohttp import AiohttpSession
from aiogram.client.telegram import TelegramAPIServer
from telegram import Bot
from telegram.ext import CommandHandler
import telebot
from telebot import apihelper

base = 'http://127.0.0.1:4000/api/classic'
token = os.environ['BOT_TOKEN']
chat = int(os.environ['TEST_USER_ID'])
bot_id = int(token.split(':')[0])


async def main():
    async with Bot(token, base_url=base + '/bot', base_file_url=base + '/file/bot') as bot:
        assert (await bot.get_me()).id == bot_id
        assert (await bot.get_my_name()).name
        user_token = json.loads(Path('drive-state.json').read_text())['tokens'][str(chat)]
        response = requests.post(f"http://127.0.0.1:4000/api/chats/{os.environ['TEST_CHAT_ID']}/messages",
                                 json={'text': '/start referral'}, headers={'Authorization': 'Bearer ' + user_token}, timeout=10)
        response.raise_for_status()
        updates = await bot.get_updates(timeout=3)
        command = next(u for u in updates if u.message and u.message.text == '/start referral')
        assert CommandHandler('start', main).check_update(command)
        sent = await bot.send_message(chat, 'Python client')
        assert sent.chat.id == chat
        assert (await bot.copy_message(chat, chat, sent.message_id)).message_id > sent.message_id
        print('PASS python-telegram-bot', version('python-telegram-bot'))
    session = AiohttpSession(api=TelegramAPIServer.from_base(base))
    async with AioBot(token=token, session=session) as bot:
        assert (await bot.get_me()).id == bot_id
        assert (await bot.get_chat(chat)).id == chat
        sent = await bot.send_message(chat, 'Async client')
        assert sent.chat.id == chat
        updates = await bot.get_updates(timeout=0)
        assert any(u.message and u.message.text == '/start referral' for u in updates)
        poll = await bot.send_poll(chat, 'Test?', options=[InputPollOption(text='Yes'), InputPollOption(text='No')])
        assert poll.poll.question == 'Test?'
        assert (await bot.stop_poll(chat, poll.message_id)).is_closed
        # Both Classic clients have now verified the referral event. Acknowledge
        # the observed batch before the native SDK reuses this same test bot.
        await bot.get_updates(offset=max(u.update_id for u in updates) + 1, timeout=0)
        print('PASS aiogram', version('aiogram'))
    apihelper.API_URL = base + '/bot{0}/{1}'
    client = telebot.TeleBot(token, threaded=False)
    assert client.get_me().id == bot_id
    assert client.send_message(chat, 'Sync client').chat.id == chat
    print('PASS pyTelegramBotAPI', version('pyTelegramBotAPI'))


if __name__ == '__main__':
    asyncio.run(main())
