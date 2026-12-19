'use strict';
/**
 * Handlers, routers, middleware, filters (F), conversation steps and scheduled jobs.
 *
 *   const { Router, F, states } = require('hushavia');
 *   const shop = new Router();
 *   shop.message(F.text.lower().startsWith('buy '), (msg) => msg.reply('OK'));
 *   bot.include(shop);
 */
const fs = require('fs');
const path = require('path');

// ------------------------------------------------------------------ filters
class Filter {
  constructor(fn, name = 'filter') { this.fn = fn; this.name = name; }
  async check(event) { return !!(await this.fn(event)); }
  and(...others) { const all = [this, ...others.map(asFilter)]; return new Filter(async (e) => { for (const f of all) if (!(await f.check(e))) return false; return true; }, all.map((f) => f.name).join(' & ')); }
  or(...others) { const all = [this, ...others.map(asFilter)]; return new Filter(async (e) => { for (const f of all) if (await f.check(e)) return true; return false; }, all.map((f) => f.name).join(' | ')); }
  not() { const a = this; return new Filter(async (e) => !(await a.check(e)), '!' + a.name); }
}

const pick = (v, k) => (v == null ? undefined : v[k]);
const PATH_METHODS = new Set(['eq', 'ne', 'gt', 'gte', 'lt', 'lte', 'in', 'startsWith', 'endsWith', 'includes', 'match', 'func',
  'lower', 'trim', 'length', 'check', 'and', 'or', 'not', 'fn', 'name', 'then']);

/** F.text, F.author.id, F.attachment.kind … — a value on the event; on its own it means "there is one". */
function makePath(keys = [], transforms = []) {
  const value = (e) => {
    let v = e;
    for (const k of keys) v = pick(v, k);
    for (const t of transforms) { if (v == null) return v; v = t(v); }
    return v;
  };
  const label = 'F' + keys.map((k) => '.' + k).join('');
  const test = (fn, name) => new Filter((e) => { const v = value(e); try { return v != null && fn(v); } catch (_) { return false; } }, label + name);
  const base = new Filter((e) => { const v = value(e); return v != null && v !== '' && v !== false; }, label);
  const api = {
    eq: (x) => new Filter((e) => value(e) === x, `${label} === ${JSON.stringify(x)}`),
    ne: (x) => new Filter((e) => value(e) !== x, `${label} !== ${JSON.stringify(x)}`),
    gt: (x) => test((v) => v > x, ` > ${x}`),
    gte: (x) => test((v) => v >= x, ` >= ${x}`),
    lt: (x) => test((v) => v < x, ` < ${x}`),
    lte: (x) => test((v) => v <= x, ` <= ${x}`),
    in: (list) => { const s = new Set(list); return test((v) => s.has(v), '.in(…)'); },
    startsWith: (...p) => test((v) => p.some((x) => String(v).startsWith(x)), `.startsWith(${p.join(',')})`),
    endsWith: (...p) => test((v) => p.some((x) => String(v).endsWith(x)), `.endsWith(${p.join(',')})`),
    includes: (x) => test((v) => v.includes(x), `.includes(${x})`),
    match: (rx) => { const r = rx instanceof RegExp ? rx : new RegExp(rx, 'i'); return test((v) => { r.lastIndex = 0; return r.test(String(v)); }, `.match(${r})`); },
    func: (fn) => test((v) => fn(v), '.func(…)'),
    lower: () => makePath(keys, [...transforms, (v) => String(v).toLowerCase()]),
    trim: () => makePath(keys, [...transforms, (v) => String(v).trim()]),
    length: () => makePath(keys, [...transforms, (v) => v.length]),
  };
  return new Proxy(base, {
    get(target, prop) {
      if (typeof prop === 'symbol') return target[prop];
      if (prop in api) return api[prop];
      if (prop === 'then') return undefined; // not a promise
      if (PATH_METHODS.has(prop)) { const v = target[prop]; return typeof v === 'function' ? v.bind(target) : v; }
      return makePath([...keys, prop], transforms);
    },
  });
}
const F = makePath();

function textOf(e) {
  for (const k of ['text', 'data', 'query']) if (e && typeof e[k] === 'string') return e[k];
  return '';
}

/** A filter from: a Filter / F…, a RegExp or string (text or button data), or a function (event) => boolean. */
function asFilter(x) {
  if (x instanceof Filter) return x;
  if (typeof x === 'string') x = new RegExp(x, 'i');
  if (x instanceof RegExp) { const r = x; return new Filter((e) => { r.lastIndex = 0; return r.test(textOf(e)); }, String(r)); }
  if (typeof x === 'function') return new Filter(x, x.name || 'function');
  throw new TypeError('A filter is F…, a RegExp or a function (event) => boolean');
}
const and = (...f) => asFilter(f[0]).and(...f.slice(1));
const or = (...f) => asFilter(f[0]).or(...f.slice(1));
const not = (f) => asFilter(f).not();

// ------------------------------------------------------------------ conversation steps
/** states('Signup', ['name', 'phone']) → { name: 'Signup.name', phone: 'Signup.phone' } */
function states(group, names) { return Object.freeze(Object.fromEntries(names.map((n) => [n, `${group}.${n}`]))); }

class MemoryStorage {
  constructor() { this.map = new Map(); }
  async get(key) { return this.map.get(key) || [null, {}]; }
  async put(key, state, data) {
    if (state == null && (!data || !Object.keys(data).length)) this.map.delete(key);
    else this.map.set(key, [state, { ...data }]);
  }
}

/** Conversation steps in a JSON file, so they survive a restart (one bot process). */
class FileStorage extends MemoryStorage {
  constructor(file = 'hushavia-states.json') {
    super();
    this.file = file;
    try { for (const [k, v] of Object.entries(JSON.parse(fs.readFileSync(file, 'utf8')))) this.map.set(k, v); } catch (e) { if (e.code !== 'ENOENT') throw e; }
  }
  async put(key, state, data) {
    await super.put(key, state, data);
    const tmp = path.join(path.dirname(path.resolve(this.file)), `.hushavia-${process.pid}-${Date.now()}`);
    fs.writeFileSync(tmp, JSON.stringify(Object.fromEntries(this.map)), { mode: 0o600 });
    fs.renameSync(tmp, this.file);
  }
}

/** One person's conversation steps in one chat: msg.state / press.state. */
class StateContext {
  constructor(storage, key) { this.storage = storage; this.key = key; }
  /** The current step, or null. */
  async get() { return (await this.storage.get(this.key))[0]; }
  /** Moves to a step (keeps saved data); null ends the steps but keeps the data. */
  async set(step) { const [, data] = await this.storage.get(this.key); await this.storage.put(this.key, step == null ? null : String(step), data); }
  async data() { return { ...(await this.storage.get(this.key))[1] }; }
  /** Saves values for later steps; returns everything saved. */
  async update(values) { const [st, data] = await this.storage.get(this.key); const next = { ...data, ...values }; await this.storage.put(this.key, st, next); return next; }
  /** Ends the conversation and forgets its data. */
  async clear() { await this.storage.put(this.key, null, {}); }
}

function stateSpec(state) {
  if (state == null) return null;
  if (state === '*') return '*';
  if (Array.isArray(state)) return new Set(state.map(String));
  if (typeof state === 'object') return new Set(Object.values(state).map(String)); // a states(...) group
  return new Set([String(state)]);
}

// ------------------------------------------------------------------ routers
const OPTION_KEYS = ['state', 'kinds', 'prefix'];
const isOptions = (x) => x && typeof x === 'object' && !(x instanceof Filter) && !(x instanceof RegExp) && !Array.isArray(x) &&
  Object.keys(x).length > 0 && Object.keys(x).every((k) => OPTION_KEYS.includes(k));

function splitArgs(args) {
  const list = [...args];
  const fn = list.pop();
  if (typeof fn !== 'function') throw new TypeError('The last argument is the handler function');
  const opts = {};
  const filters = [];
  for (const a of list) {
    if (a == null) continue;
    if (isOptions(a)) Object.assign(opts, a); else filters.push(a);
  }
  return { fn, opts, filters };
}

/**
 * A group of handlers. bot.include(router) adds them; routers can include routers.
 * Every handler: (…filters, [{ state }], fn). With state it runs only in that conversation step;
 * the current step's handlers (and state: '*') go first, handlers without state after them.
 */
class Router {
  constructor(name) { this.name = name || 'router'; this.handlers = []; this.routers = []; this.middlewares = []; this.parent = null; }

  include(...routers) {
    for (const r of routers) {
      if (!(r instanceof Router) || r === this) throw new TypeError('include() takes routers');
      if (r.parent) throw new Error('That router is already included somewhere');
      for (let n = this; n; n = n.parent) if (n === r) throw new Error("A router can't include itself");
      r.parent = this; this.routers.push(r);
    }
    return this;
  }
  /** (event, next) => …: runs around this router's handlers; `return next()` to go on, return without it to stop.
   *  On the bot itself it runs for every event, before a handler is chosen. */
  use(fn) { this.middlewares.push(fn); return this; }

  _add(kind, filters, state, fn, command = false) { this.handlers.push({ kind, filters, state: stateSpec(state), fn, command }); return this; }

  /** command('start', fn) · command(['start', 'help'], fn) · command('ban', F.author.id.eq(1), { state: '*' }, fn) */
  command(names, ...rest) {
    const { fn, opts, filters } = splitArgs(rest);
    const set = new Set([].concat(names).map((n) => String(n).toLowerCase().replace(/^\//, '')));
    const isCmd = new Filter((m) => set.has(m.command), '/' + [...set].join('|'));
    return this._add('message', [isCmd, ...filters.map(asFilter)], opts.state, fn, true);
  }
  /** message(fn) — any · message(/^gold/i, fn) · message(F.text.startsWith('buy'), fn) · message({ kinds: ['photo'] }, fn) */
  message(...args) {
    const { fn, opts, filters } = splitArgs(args);
    const fsList = filters.map(asFilter);
    if (opts.kinds) { const k = new Set(opts.kinds); fsList.unshift(new Filter((m) => !!m.attachment && k.has(m.attachment.kind), 'kinds')); }
    return this._add('message', fsList, opts.state, fn);
  }
  /** A message in the private chats of someone who connected the bot to their account; msg.reply() answers as them. */
  businessMessage(...args) { const { fn, opts, filters } = splitArgs(args); return this._add('business_message', filters.map(asFilter), opts.state, fn); }
  /** button('buy', fn) — exact data · button({ prefix: 'item:' }, fn) · button(/^p\d+$/, fn) · button(fn) — every press */
  button(...args) {
    const { fn, opts, filters } = splitArgs(args);
    const fsList = filters.map((f) => (typeof f === 'string' ? new Filter((p) => p.data === f, `data === ${f}`) : asFilter(f)));
    if (opts.prefix != null) fsList.push(new Filter((p) => p.data.startsWith(opts.prefix), 'prefix ' + opts.prefix));
    return this._add('button_press', fsList, opts.state, fn);
  }
  /** Someone typed "@yourbot …"; answer with search.reply([...]). */
  inline(...args) { const { fn, filters } = splitArgs(args); return this._add('inline_search', filters.map(asFilter), null, fn); }
  /** A mini app called Hushavia.sendData(...). */
  appData(...args) { const { fn, filters } = splitArgs(args); return this._add('app_data', filters.map(asFilter), null, fn); }
  /** Any event kind (member_joined, member_left, join_request, poll, poll_answer…); fn gets the raw event; all matching ones run. */
  on(kind, ...args) { const { fn, filters } = splitArgs(args); return this._add('on:' + kind, filters.map(asFilter), null, fn); }

  * _walk(chain = []) {
    const here = [...chain, this];
    for (const h of this.handlers) yield [h, here];
    for (const r of this.routers) yield* r._walk(here);
  }
}

async function runMiddlewares(list, event, last) {
  const step = async (i) => (i === list.length ? last() : list[i](event, () => step(i + 1)));
  return step(0);
}

async function matches(h, event) {
  for (const f of h.filters) if (!(await f.check(event))) return false;
  return true;
}

// ------------------------------------------------------------------ scheduled jobs
const DAYS = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
/** 'mon-fri', 'sat,sun', ['mon', 'thu'], [0, 3] → weekday numbers (Monday = 0) */
function parseDays(days) {
  if (days == null) return new Set([0, 1, 2, 3, 4, 5, 6]);
  const idx = (d) => { const i = typeof d === 'number' ? d : DAYS.indexOf(String(d).toLowerCase().slice(0, 3)); if (i < 0 || i > 6) throw new Error('Unknown day: ' + d); return i; };
  if (typeof days === 'string') {
    const out = new Set();
    for (const part of days.toLowerCase().replace(/\s/g, '').split(',').filter(Boolean)) {
      if (part.includes('-')) {
        const [a, b] = part.split('-').map(idx);
        for (let i = a; ; i = (i + 1) % 7) { out.add(i); if (i === b) break; }
      } else out.add(idx(part));
    }
    return out;
  }
  return new Set(days.map(idx));
}

/** The wall-clock time in a time zone at instant t, as if it were UTC (ms). */
function wallClock(t, tz) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
    .formatToParts(new Date(t)).map((p) => [p.type, p.value]));
  return Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour % 24, +parts.minute, +parts.second);
}

/** The next instant (ms) after `now` when it is hh:mm in `tz` on one of `days`. */
function nextDaily(now, hh, mm, tz, days) {
  const local = wallClock(now, tz);
  const d0 = new Date(local);
  for (let add = 0; add < 8; add += 1) {
    const day = Date.UTC(d0.getUTCFullYear(), d0.getUTCMonth(), d0.getUTCDate() + add);
    const weekday = (new Date(day).getUTCDay() + 6) % 7;
    if (!days.has(weekday)) continue;
    const want = day + (hh * 60 + mm) * 60000; // that wall-clock time, written as UTC
    let t = want - (wallClock(want, tz) - want); // shift by the zone's offset
    t -= wallClock(t, tz) - want; // again, in case the offset changed in between (summer time)
    if (t > now) return t;
  }
  throw new Error('No day to run on');
}

class Job {
  constructor(name, fn, args, plan) { this.name = name; this.fn = fn; this.args = args; this.plan = plan; this.timer = null; this.cancelled = false; this.done = false; }
  /** Stops this job (it won't run again). */
  cancel() { this.cancelled = true; clearTimeout(this.timer); }
}

class Scheduler {
  constructor(onError) { this.jobs = []; this.onError = onError; this.running = false; }
  add(job) { this.jobs.push(job); if (this.running) this._arm(job); return job; }
  start() { if (this.running) return; this.running = true; for (const j of this.jobs) this._arm(j); }
  stop() { this.running = false; for (const j of this.jobs) clearTimeout(j.timer); }
  _arm(job) {
    if (job.cancelled || !this.running) return;
    const delay = job.plan(Date.now());
    if (delay == null) { job.done = true; return; }
    this._waitUntil(job, Date.now() + Math.max(0, delay));
  }
  _waitUntil(job, at) {
    const left = at - Date.now();
    if (left > 300000 && !job.plan.replan) {
      job.timer = setTimeout(() => this._waitUntil(job, at), 300000);
    } else if (left > 300000 && job.plan.replan) { // long waits in steps, so a changed clock can't delay a daily job
      job.timer = setTimeout(() => this._waitUntil(job, Date.now() + job.plan(Date.now())), 300000);
    } else {
      job.timer = setTimeout(() => this._run(job), Math.max(0, left));
    }
  }
  async _run(job) {
    if (job.cancelled || !this.running) return;
    try { await job.fn(...job.args); } catch (e) { await this.onError(e, { kind: 'job', job: job.name }); }
    if (job.plan.once) { job.done = true; this.jobs = this.jobs.filter(x => x !== job); return; }
    this._arm(job);
  }
}

const everyPlan = (ms, now) => { let first = true; return () => { if (first) { first = false; if (now) return 0; } return ms; }; };
const dailyPlan = (hh, mm, tz, days) => { const p = (now) => nextDaily(now, hh, mm, tz, days) - now; p.replan = true; return p; };
const oncePlan = (ms) => { const p = () => ms; p.once = true; return p; };

module.exports = {
  Filter, F, asFilter, and, or, not, states, MemoryStorage, FileStorage, StateContext, Router, runMiddlewares, matches,
  Job, Scheduler, parseDays, nextDaily, everyPlan, dailyPlan, oncePlan,
};

class RedisStorage {
  constructor(client, prefix) {
    if (typeof prefix !== 'string' || !prefix.trim()) throw new TypeError('Give each bot its own Redis prefix');
    this.client = client;
    this.prefix = prefix + ':';
  }
  async get(key) {
    const raw = await this.client.get(this.prefix + key);
    return raw == null ? [null, {}] : JSON.parse(raw);
  }
  async put(key, state, data) {
    if (state == null && !Object.keys(data).length) await this.client.del(this.prefix + key);
    else await this.client.set(this.prefix + key, JSON.stringify([state, data]));
  }
}
module.exports.RedisStorage = RedisStorage;
