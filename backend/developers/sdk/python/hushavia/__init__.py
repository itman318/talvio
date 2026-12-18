"""Hushavia — the official Python library for Hushavia bots.

    from hushavia import Bot

    bot = Bot()  # key from HUSHAVIA_KEY

    @bot.command("start")
    async def start(msg):
        await msg.reply("Welcome!", buttons=[[("📈 Signals", "signals")]])

    @bot.button("signals")
    async def signals(press):
        await press.answer()
        await press.edit("Gold Buy 3708 · SL 3700 · TP 3725")

    bot.run()

Docs: https://developers.hushavia.com
"""
from ._http import APIError
from .bot import Bot, verify_hook
from .miniapp import mini_login
from .router import F, RedisStorage, FileStorage, Filter, MemoryStorage, Router, State, StateContext, States
from .types import AppData, Conversation, Message, Person, Press, Search, buttons

__version__ = "0.6.0"
__all__ = ["Bot", "APIError", "Message", "Press", "Search", "AppData", "Person", "Conversation",
           "buttons", "verify_hook", "mini_login", "Router", "F", "Filter", "State", "States", "StateContext",
           "MemoryStorage", "FileStorage", "RedisStorage"]

from .tools import I18n, Menu, TestBot
__all__ += ["I18n", "Menu", "TestBot"]
