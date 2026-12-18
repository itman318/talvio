"""Generate a new bot without overwriting an existing file."""
import argparse
from pathlib import Path
from . import __version__


def main():
    parser = argparse.ArgumentParser(prog="hushavia")
    parser.add_argument("--version", action="version", version=__version__)
    parser.add_argument("command", choices=["init"])
    parser.add_argument("template", choices=["echo", "menu"], default="menu", nargs="?")
    args = parser.parse_args()
    content = """from hushavia import Bot, Menu

bot = Bot()

"""
    if args.template == "menu":
        content += '''@bot.command("start")
async def start(msg):
    await msg.reply("Choose", buttons=Menu().add("Help", "help").build())

@bot.button("help")
async def help_user(press):
    await press.answer("Send /start to open the menu.")
'''
    else:
        content += '''@bot.message()
async def echo(msg):
    if msg.text:
        await msg.reply(msg.text)
'''
    with Path("bot.py").open("x", encoding="utf-8") as f:
        f.write(content + "\nbot.run()\n")
    print("Set HUSHAVIA_KEY and run python bot.py")


if __name__ == "__main__":
    main()
