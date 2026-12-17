"""Exercise real Python clients against the disposable local Classic test server."""
import asyncio
import os
from importlib.metadata import version

from aiogram import Bot as AioBot
from aiogram.client.session.aiohttp import AiohttpSession
from aiogram.client.telegram import TelegramAPIServer
from telegram import Bot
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
        assert isinstance(await bot.get_updates(timeout=0), list)
        print('PASS aiogram', version('aiogram'))
    apihelper.API_URL = base + '/bot{0}/{1}'
    client = telebot.TeleBot(token, threaded=False)
    assert client.get_me().id == bot_id
    assert client.send_message(chat, 'Sync client').chat.id == chat
    print('PASS pyTelegramBotAPI', version('pyTelegramBotAPI'))


if __name__ == '__main__':
    asyncio.run(main())
