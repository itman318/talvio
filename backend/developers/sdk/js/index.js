'use strict';
/**
 * hushavia — the official Node.js library for Hushavia bots (Node 18+, no dependencies).
 *
 *   const { Bot } = require('hushavia');
 *   const bot = new Bot(); // key from HUSHAVIA_KEY
 *   bot.command('start', (msg) => msg.reply('Welcome!', { buttons: [[['📈 Signals', 'signals']]] }));
 *   bot.button('signals', async (press) => { await press.answer(); await press.edit('Gold Buy 3708'); });
 *   bot.run();
 */
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const R = require('./router');

const DEFAULT_BASE = 'https://hushavia.com';
const KEY = /^(?:hsv|tlv)_[0-9]+_[A-Za-z0-9_]+$|^hcap_/;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class APIError extends Error {
  constructor(status, error) {
    super((error && error.message) || 'Unexpected API response');
    this.status = status;
    this.code = (error && error.code) || 'invalid_response';
    this.retryAfter = error && error.retry_after != null ? Number(error.retry_after) : null;
  }
}

/** Rows of buttons: [['Label', 'data'], ...] pairs or {label, data | link | app | copy | inline}. */
function buttons(rows) {
  if (rows == null) return undefined;
  return rows.map((row) => {
    const list = Array.isArray(row) && row.length && typeof row[0] === 'string' ? [row] : row;
    return (Array.isArray(list) ? list : [list]).map((b) => {
      if (Array.isArray(b)) return { label: String(b[0]), data: String(b[1]) };
      if (b && typeof b === 'object') return b;
      throw new TypeError('A button is [label, data] or an object');
    });
  });
}

const MIME = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.webp': 'image/webp', '.pdf': 'application/pdf', '.mp4': 'video/mp4', '.mp3': 'audio/mpeg', '.txt': 'text/plain' };

class Person { constructor(d = {}) { this.id = d.id; this.name = d.name || ''; this.username = d.username || null; this.isBot = !!d.bot; } }
class Conversation { constructor(d = {}) { this.id = d.id; this.kind = d.kind; this.title = d.title || ''; } }

class Message {
  constructor(bot, d = {}) {
    this.bot = bot; this.raw = d; this.id = d.id;
    this.conversation = new Conversation(d.conversation || {}); this.author = new Person(d.author || {});
    this.text = d.text || ''; this.replyTo = d.reply_to || null; this.topic = d.topic || null;
    this.attachment = d.attachment || null; this.place = d.place || null; this.sentAt = d.sent_at || null;
    this.command = null; this.args = '';
    if (this.text.startsWith('/')) {
      const [head, ...rest] = this.text.split(' ');
      this.command = head.slice(1).split('@')[0].toLowerCase() || null;
      this.args = rest.join(' ').trim();
    }
  }
  get chatId() { return this.conversation.id; }
  /** This person's conversation steps in this chat: await msg.state.set(...), .get(), .update({...}), .data(), .clear() */
  get state() { return this.bot.state(this.conversation.id, this.author.id); }
  /** Text to the same conversation, as a reply to this message. */
  reply(text, options = {}) { return this.bot.send(this.conversation.id, text, { replyTo: this.id, ...(this.topic ? { topic: this.topic } : {}), ...options }); }
  answer(text, options = {}) { return this.bot.send(this.conversation.id, text, options); }
  download() { if (!this.attachment) throw new Error('This message has no file'); return this.bot.download(this.attachment.file_id); }
}

class Press {
  constructor(bot, d = {}) {
    this.bot = bot; this.raw = d; this.id = d.id; this.data = d.data || ''; this.messageId = d.message_id;
    this.inlineMessageId = d.inline_message_id || null;
    this.conversation = new Conversation(d.conversation || {}); this.author = new Person(d.author || {}); this.answered = false;
  }
  get state() { return this.bot.state(this.conversation.id, this.author.id); }
  answer(notice, { alert = false, link } = {}) { this.answered = true; return this.bot.call('button.reply', { press: this.id, notice, alert: alert || undefined, link }); }
  /** Changes the message whose button was tapped. */
  edit(text, { buttons: rows } = {}) {
    if (text == null) return this.bot.call('message.buttons', { to: this.conversation.id, message: this.messageId, buttons: buttons(rows) });
    return this.bot.edit(this.conversation.id, this.messageId, text, { buttons: rows });
  }
  send(text, options) { return this.bot.send(this.conversation.id, text, options); }
}

class Search {
  constructor(bot, d = {}) { this.bot = bot; this.raw = d; this.id = d.id; this.query = d.query || ''; this.author = new Person(d.author || {}); }
  reply(results) { return this.bot.call('inline.reply', { search: this.id, results: results.map((r) => (r.buttons ? { ...r, buttons: buttons(r.buttons) } : r)) }); }
}

class AppData {
  constructor(bot, d = {}) { this.bot = bot; this.raw = d; this.data = d.data || ''; this.button = d.button || ''; this.conversation = new Conversation(d.conversation || {}); this.author = new Person(d.author || {}); }
  answer(text, options) { return this.bot.send(this.conversation.id, text, options); }
}

function verifyHook(rawBody, header, secret) {
  if (!secret || typeof header !== 'string') return false;
  const good = Buffer.from('sha256=' + crypto.createHmac('sha256', secret).update(rawBody).digest('hex'));
  const got = Buffer.from(header);
  return good.length === got.length && crypto.timingSafeEqual(good, got);
}

/** The person who opened your mini app, or null (not genuine, too old, or used). consume(id, expiresUnix) → true once. */
async function miniLogin(initData, key, consume) {
  const pairs = [...new URLSearchParams(initData || '')];
  const fields = Object.fromEntries(pairs);
  if (pairs.length !== Object.keys(fields).length || !key || !fields.query_id) return null;
  const given = fields.hash || ''; delete fields.hash;
  if (!/^[0-9a-f]{64}$/.test(given) || !/^[0-9]{10}$/.test(fields.auth_date || '')) return null;
  const issued = Number(fields.auth_date); const age = Math.floor(Date.now() / 1000) - issued;
  if (age < -30 || age > 300) return null;
  const check = Object.keys(fields).sort().map((k) => `${k}=${fields[k]}`).join('\n');
  const digest = crypto.createHash('sha256').update(key).digest('hex');
  const signing = crypto.createHmac('sha256', 'HushaviaMiniApp').update(digest).digest();
  const want = Buffer.from(crypto.createHmac('sha256', signing).update(check).digest('hex'));
  if (want.length !== given.length || !crypto.timingSafeEqual(want, Buffer.from(given))) return null;
  let user; try { user = JSON.parse(fields.user); } catch (_) { return null; }
  return (await consume(`${digest}:${fields.query_id}`, issued + 331)) === true ? user : null;
}

class Bot extends R.Router {
  constructor(key = process.env.HUSHAVIA_KEY, { base, concurrency = 16, retries = 3, storage } = {}) {
    super('bot');
    if (!KEY.test(key || '')) throw new Error("Give the bot's Hushavia key (hsv_…) or set HUSHAVIA_KEY");
    this.key = key;
    this.base = String(base || process.env.HUSHAVIA_API_BASE || DEFAULT_BASE).replace(/\/+$/, '');
    if (!/^https:\/\/|^http:\/\/(localhost|127\.0\.0\.1)(:|\/|$)/.test(this.base)) throw new Error('The API address must be https');
    this.retries = retries; this.concurrency = concurrency; this.running = 0; this.queue = []; this.chains = new Map(); this.completed = new Set();
    this.errorH = null; this.me = null; this.stopped = false;
    this.storage = storage || new R.MemoryStorage(); // conversation steps; new FileStorage('states.json') keeps them
    this.jobs = new R.Scheduler((e, ev) => this._failed(e, ev));
  }

  // ---------------------------------------------------------------- the API
  /** Any Bot API v2 method: await bot.call('conversation.size', { to }). */
  async call(method, params = {}, file) {
    const clean = Object.fromEntries(Object.entries(params).filter(([, v]) => v !== undefined && v !== null));
    if (['message.send', 'message.photo', 'message.file'].includes(method) && !clean.client_id) clean.client_id = crypto.randomUUID();
    const safe = ['profile.get', 'commands.get', 'hook.status', 'file.get', 'invoice.get', 'message.send',
      'message.photo', 'message.file', 'invoice.create', 'invoice.refund'].includes(method);
    for (let attempt = 1; ; attempt += 1) {
      let body; const headers = { 'X-Bot-Key': this.key, 'User-Agent': 'hushavia-node/0.2.1' };
      if (file) {
        body = new FormData();
        for (const [k, v] of Object.entries(clean)) body.append(k, typeof v === 'object' ? JSON.stringify(v) : String(v));
        body.append('file', new Blob([file.data], { type: file.mime }), file.name);
      } else { body = JSON.stringify(clean); headers['Content-Type'] = 'application/json'; }
      let r;
      try {
        r = await fetch(`${this.base}/api/bots/v2/${method}`, { method: 'POST', headers, body, redirect: 'error', signal: AbortSignal.timeout(70000) });
      } catch (e) {
        if (attempt <= this.retries && safe) { await sleep(Math.min(2 ** attempt, 10) * 1000); continue; }
        throw new APIError(0, { code: 'network_error', message: e.message });
      }
      const data = await r.json().catch(() => ({}));
      if (r.ok && data.ok === true) return data.data;
      const err = new APIError(r.status, data.error);
      if (err.retryAfter == null && /^\d+$/.test(r.headers.get('retry-after') || '')) err.retryAfter = Number(r.headers.get('retry-after'));
      if (r.status === 429 && attempt <= this.retries) { await sleep(Math.max(err.retryAfter || 1, 0) * 1000); continue; }
      if (safe && [502, 503, 504].includes(r.status) && attempt <= this.retries) { await sleep(Math.min(2 ** attempt, 10) * 1000); continue; }
      throw err;
    }
  }

  async getMe() { this.me = await this.call('profile.get'); return this.me; }

  /** A text message; buttons under it, or a keyboard instead of the phone's. */
  send(to, text, o = {}) {
    return this.call('message.send', { to, text, buttons: buttons(o.buttons), keyboard: o.keyboard, keyboard_once: o.keyboardOnce,
      keyboard_hint: o.keyboardHint, hide_keyboard: o.hideKeyboard, reply_to: o.replyTo, topic: o.topic, silent: o.silent, client_id: o.clientId });
  }
  _file(file, name) {
    if (typeof file === 'string') return { data: fs.readFileSync(file), name: path.basename(file), mime: MIME[path.extname(file).toLowerCase()] || 'application/octet-stream' };
    const n = name || 'file';
    return { data: file, name: n, mime: MIME[path.extname(n).toLowerCase()] || 'application/octet-stream' };
  }
  /** A photo from a path or a Buffer (give { filename } with a Buffer). */
  sendPhoto(to, photo, text, o = {}) { return this.call('message.photo', { to, text, client_id: o.clientId, buttons: buttons(o.buttons) }, this._file(photo, o.filename || 'photo.jpg')); }
  sendFile(to, file, text, o = {}) { return this.call('message.file', { to, text, client_id: o.clientId, buttons: buttons(o.buttons) }, this._file(file, o.filename)); }
  edit(to, message, text, o = {}) { return this.call('message.edit', { to, message, text, buttons: buttons(o.buttons) }); }
  delete(to, message) { return this.call('message.delete', { to, message }); }
  pin(to, message) { return this.call('message.pin', { to, message }); }
  unpin(to, message) { return this.call('message.unpin', { to, message }); }
  forward(to, from, message) { return this.call('message.forward', { to, from, message }); }
  react(to, message, emoji) { return this.call('message.react', { to, message, emoji }); }
  sendPoll(to, question, options, o = {}) { return this.call('poll.send', { to, question, options, anonymous: o.anonymous, multiple: o.multiple, quiz: o.quiz, closes_in: o.closesIn }); }
  sendPlace(to, lat, lng, title) { return this.call('place.send', { to, lat, lng, title }); }
  sendContact(to, name, { phone, email } = {}) { return this.call('contact.send', { to, name, phone, email }); }
  typing(to, activity = 'typing') { return this.call('activity.show', { to, activity }); }
  /** { start: 'Begin', help: 'How it works' } or [{ name, about }] */
  setCommands(cmds) { return this.call('commands.set', { commands: Array.isArray(cmds) ? cmds : Object.entries(cmds).map(([name, about]) => ({ name, about })) }); }
  conversation(to) { return this.call('conversation.get', { to }); }
  member(to, person) { return this.call('conversation.member', { to, person }); }
  fileInfo(file) { return this.call('file.get', { file }); }
  /** The bytes (Buffer) of a file someone sent the bot. */
  async download(fileId) {
    const info = await this.fileInfo(fileId);
    if (!String(info.url).startsWith(this.base + '/')) throw new Error('Files are downloaded from the Hushavia server only');
    const r = await fetch(info.url, { headers: { 'X-Bot-Key': this.key }, redirect: 'error', signal: AbortSignal.timeout(70000) });
    if (!r.ok) throw new APIError(r.status, { code: 'download_failed', message: 'Could not download the file' });
    return Buffer.from(await r.arrayBuffer());
  }
  // coins
  createInvoice(to, title, amount, reference) { return this.call('invoice.create', { to, title, amount, reference }); }
  /** Check status === 'paid' (on your server) before you deliver anything. */
  getInvoice(reference) { return this.call('invoice.get', { reference }); }
  refundInvoice(reference) { return this.call('invoice.refund', { reference }); }
  // Login with Hushavia
  async loginExchange(code, redirectUri) { return (await this.call('login.exchange', { code, redirect_uri: redirectUri })).user; }
  loginUrl(redirectUri, state) {
    if (!this.me || !this.me.username) throw new Error('await bot.getMe() first');
    return 'https://hushavia.com/developers/login/?' + new URLSearchParams({ bot: this.me.username, redirect_uri: redirectUri, state });
  }

  // ---------------------------------------------------------------- handlers (see Router)
  /** (error, event) => … for exceptions in handlers and jobs (otherwise they are logged). */
  catch(fn) { this.errorH = fn; return this; }
  /** A person's conversation steps in a chat (the same as msg.state in a handler). */
  state(conversation, person) {
    const c = conversation && typeof conversation === 'object' ? conversation.id : conversation;
    const p = person && typeof person === 'object' ? person.id : person;
    return new R.StateContext(this.storage, `${c}:${p}`);
  }

  // ---------------------------------------------------------------- scheduled jobs
  /** every({ minutes: 5 }, fn) — again and again (first after one interval; now: true also runs it at start). */
  every({ seconds = 0, minutes = 0, hours = 0, now = false } = {}, fn) {
    const ms = (seconds + minutes * 60 + hours * 3600) * 1000;
    if (!(ms >= 1000)) throw new Error('every() needs at least one second');
    return this.jobs.add(new R.Job(fn.name || 'every', fn, [], R.everyPlan(ms, now)));
  }
  /** daily('08:30', { tz: 'Asia/Karachi', days: 'mon-fri' }, fn) — every day at that time (UTC when no tz). */
  daily(time, opts, fn) {
    if (typeof opts === 'function') { fn = opts; opts = {}; }
    const m = /^(\d{1,2}):(\d{2})$/.exec(String(time));
    if (!m || +m[1] > 23 || +m[2] > 59) throw new Error('Time is HH:MM, 00:00–23:59');
    const tz = (opts && opts.tz) || 'UTC';
    new Intl.DateTimeFormat('en-US', { timeZone: tz }); // throws on an unknown time zone
    const days = R.parseDays(opts && opts.days);
    if (!days.size) throw new Error('No days given');
    return this.jobs.add(new R.Job(fn.name || 'daily', fn, [], R.dailyPlan(+m[1], +m[2], tz, days)));
  }
  /** Runs fn(...args) once, `seconds` from now (while the bot runs). Returns the job (job.cancel()). */
  later(seconds, fn, ...args) { return this.jobs.add(new R.Job(fn.name || 'later', fn, args, R.oncePlan(Number(seconds) * 1000))); }
  /** Starts the scheduled jobs (run() and runWebhook() do this; call it yourself with your own server). */
  startJobs() { this.jobs.start(); return this; }

  // ---------------------------------------------------------------- dispatch
  _wrap(kind, event) {
    if (kind === 'message') return new Message(this, event.message);
    if (kind === 'button_press') return new Press(this, event.press);
    if (kind === 'inline_search') return new Search(this, event.search);
    if (kind === 'app_data') return new AppData(this, event.app_data);
    return event;
  }

  /** Runs the right handler for one event (from polling or your own webhook route). */
  async process(event, strict = false) {
    const kind = event.kind;
    const obj = this._wrap(kind, event);
    const handle = async () => {
      let done;
      try { done = await this._dispatch(kind, obj); } finally {
        if (kind === 'button_press' && !obj.answered) await obj.answer().catch(() => {}); // the spinner stops either way
      }
      for (const [h, chain] of this._walk()) {
        if (h.kind === 'on:' + kind && await R.matches(h, event)) { await this._call(h, chain, event); done = true; }
      }
      return done;
    };
    try { return await R.runMiddlewares(this.middlewares, obj, handle); } catch (e) { await this._failed(e, event); if (strict) throw e; return false; }
  }

  async _dispatch(kind, obj) {
    const found = [...this._walk()].filter(([h]) => h.kind === kind);
    if (!found.length) return false;
    let current = null;
    if ((kind === 'message' || kind === 'button_press') && found.some(([h]) => h.state)) current = await obj.state.get();
    const passes = current != null
      ? [found.filter(([h]) => h.state === '*' || (h.state instanceof Set && h.state.has(current))), found.filter(([h]) => h.state == null)]
      : [found.filter(([h]) => h.state == null || h.state === '*')];
    for (const group of passes) {
      const ordered = [...group.filter(([h]) => h.command), ...group.filter(([h]) => !h.command)]; // commands first
      for (const [h, chain] of ordered) {
        if (await R.matches(h, obj)) { await this._call(h, chain, obj); return true; }
      }
    }
    return false;
  }

  _call(h, chain, obj) {
    const inner = chain.slice(1).flatMap((r) => r.middlewares); // the bot's own ran already
    return R.runMiddlewares(inner, obj, () => h.fn(obj));
  }

  async _failed(e, event) {
    if (this.errorH) { try { await this.errorH(e, event); return; } catch (e2) { e = e2; } }
    console.error('[hushavia] handler failed for', event.kind, event.event_id || event.job || '', e); // eslint-disable-line no-console
  }

  async _schedule(event) {
    const id = Number(event.event_id);
    if (!Number.isSafeInteger(id)) throw new TypeError('Invalid event ID');
    const data = event.message || event.press || event.app_data;
    const key = data?.conversation?.id ?? 'other';
    if ((this.pending || 0) >= 256) throw new APIError(503, { code: 'busy' });
    this.pending = (this.pending || 0) + 1;
    const previous = this.chains.get(key) || Promise.resolve();
    const task = previous.then(async () => {
      if (this.completed.has(id)) return;
      if (this.running >= (this.concurrency || 256)) await new Promise(resolve => this.queue.push(resolve));
      else this.running++;
      try {
        await this.process(event, true);
        this.completed.add(id);
        if (this.completed.size > 4096) this.completed.delete(this.completed.values().next().value);
      } finally {
        const next = this.queue.shift();
        if (next) next(); else this.running--;
      }
    });
    this.chains.set(key, task);
    try { await task; } finally {
      this.pending--;
      if (this.chains.get(key) === task) this.chains.delete(key);
    }
  }

  async startPolling({ after = 0, wait = 30 } = {}) {
    if (!this.me) await this.getMe();
    this.stopped = false;
    this.startJobs();
    try {
      while (!this.stopped) {
        let got;
        try { got = await this.call('events.poll', { after, wait, max: 100 }); }
        catch (e) {
          if (!(e instanceof APIError) || (e.status >= 400 && e.status < 500 && ![408,429].includes(e.status))) throw e;
          await sleep((e.retryAfter || 3) * 1000);
          continue;
        }
        const batch = got.events || [];
        const results = await Promise.allSettled(batch.map(ev => this._schedule(ev)));
        if (results.some(r => r.status === 'rejected')) {
          if (!this.stopped) await sleep(1000);
          continue;
        }
        after = Math.max(after, ...batch.map(ev => Number(ev.event_id)));
      }
    } finally { this.jobs.stop(); }
  }
  stop() { this.stopped = true; this.jobs.stop(); }
  /** Starts polling; Ctrl+C stops it. */
  run(opts) {
    const quit = () => this.stop();
    process.once('SIGINT', quit); process.once('SIGTERM', quit);
    return this.startPolling(opts).catch((e) => { console.error('[hushavia]', e.message); process.exitCode = 1; }); // eslint-disable-line no-console
  }

  // ---------------------------------------------------------------- webhook
  setWebhook(url, { secret, dropPending } = {}) { return this.call('hook.set', { url, secret, drop_pending: dropPending || undefined }); }
  removeWebhook({ dropPending } = {}) { return this.call('hook.remove', { drop_pending: dropPending || undefined }); }
  /** For your own server (Express etc.): pass the RAW body. false = reply 401. */
  async handleWebhook(rawBody, signatureHeader, secret) {
    if (!verifyHook(rawBody, signatureHeader, secret)) return false;
    await this._schedule(JSON.parse(Buffer.from(rawBody).toString('utf8')));
    return true;
  }
  /** A small built-in webhook server (put it behind https). Returns the http.Server. */
  runWebhook(secret, { port = 8080, path: p = '/hushavia', host = '0.0.0.0' } = {}) {
    const server = http.createServer((req, res) => {
      if (req.method !== 'POST' || req.url.split('?')[0] !== p) { res.writeHead(404).end(); return; }
      const chunks = []; let size = 0;
      req.on('data', (c) => { size += c.length; if (size > 2e6) req.destroy(); else chunks.push(c); });
      req.on('end', async () => {
        const ok = await this.handleWebhook(Buffer.concat(chunks), req.headers['x-hushavia-signature'], secret).catch(() => null);
        res.writeHead(ok === null ? 503 : ok ? 200 : 401).end();
      });
    });
    this.startJobs();
    return server.listen(port, host);
  }
}

module.exports = {
  Bot, APIError, Message, Press, Search, AppData, Person, Conversation, buttons, verifyHook, miniLogin,
  Router: R.Router, F: R.F, Filter: R.Filter, and: R.and, or: R.or, not: R.not, states: R.states,
  MemoryStorage: R.MemoryStorage, FileStorage: R.FileStorage, StateContext: R.StateContext, version: '0.2.1',
};
