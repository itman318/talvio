#!/usr/bin/env node
'use strict';
const fs = require('node:fs');
const [command, template = 'menu'] = process.argv.slice(2);
if (command === '--version') {
  console.log(require('./package.json').version);
} else if (command === 'init' && ['menu', 'echo'].includes(template)) {
  const body = template === 'menu' ?
    `bot.command('start', msg => msg.reply('Choose', { buttons: new Menu().add('Help', 'help').build() }));
bot.button('help', press => press.answer('Send /start to open the menu.'));` :
    "bot.message(msg => msg.text && msg.reply(msg.text));";
  fs.writeFileSync('bot.cjs', `const { Bot, Menu } = require('hushavia');
const bot = new Bot();
${body}
bot.run();
`, { flag: 'wx' });
  console.log('Set HUSHAVIA_KEY and run node bot.cjs');
} else {
  console.error('Usage: hushavia init [menu|echo] or hushavia --version');
  process.exitCode = 1;
}
