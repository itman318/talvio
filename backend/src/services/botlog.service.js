'use strict';

/**
 * The bot's API log for its owner (Developer Console → Logs). Never the contents of a request:
 * only which method, when, how it ended and how long it took.
 *
 *  - per hour, per method and status: calls and total time (kept 7 days)
 *  - the latest errors (status ≥ 400) with their code and message (the newest 200 per bot, 7 days)
 *
 * A request is logged only once its key was accepted (authenticate() fills the request's context),
 * so nobody can write into another bot's log by trying keys. Writes are batched every few seconds.
 */
const { AsyncLocalStorage } = require('async_hooks');
const db = require('../db');

const context = new AsyncLocalStorage();
const hourly = new Map(); // "bot|hour|api|method|status" → {n, ms}
let errors = [];
let timer = null;

/** Runs fn with a fresh request context (the API routes do this). */
function track(fn) {
  return context.run({ botId: null, started: Date.now() }, fn);
}

/** authenticate() calls this when a key is accepted. */
function authenticated(botId) {
  const s = context.getStore();
  if (s) s.botId = Number(botId);
}

const hourOf = (t) => new Date(Math.floor(t / 3600000) * 3600000).toISOString();

/** The route calls this when the answer is known. */
function done(api, method, status, code, message) {
  const s = context.getStore();
  if (!s || !s.botId) return;
  const ms = Date.now() - s.started;
  const name = String(method || '').replace(/[^A-Za-z0-9_.\-]/g, '').slice(0, 64) || '?';
  const k = [s.botId, hourOf(s.started), api, name, status].join('|');
  const row = hourly.get(k) || { n: 0, ms: 0 };
  row.n += 1;
  row.ms += ms;
  hourly.set(k, row);
  if (status >= 400 && errors.length < 5000) {
    errors.push([s.botId, new Date(s.started).toISOString(), api, name, status, String(code || '').slice(0, 48), String(message || '').slice(0, 200), ms]);
  }
  if (!timer) {
    timer = setTimeout(() => flush().catch(() => {}), 5000);
    timer.unref();
  }
}

async function flush() {
  timer = null;
  const rows = [...hourly.entries()];
  hourly.clear();
  const errs = errors;
  errors = [];
  if (rows.length) {
    const cols = rows.map(([k, v]) => [...k.split('|'), v.n, v.ms]);
    await db.query(
      `INSERT INTO bot_api_hourly (bot_id, hour, api, method, status, calls, ms)
       SELECT * FROM unnest($1::bigint[], $2::timestamptz[], $3::text[], $4::text[], $5::int[], $6::int[], $7::bigint[])
       ON CONFLICT (bot_id, hour, api, method, status) DO UPDATE
         SET calls = bot_api_hourly.calls + EXCLUDED.calls, ms = bot_api_hourly.ms + EXCLUDED.ms`,
      [0, 1, 2, 3, 4, 5, 6].map((i) => cols.map((c) => c[i])),
    );
  }
  if (errs.length) {
    await db.query(
      `INSERT INTO bot_api_errors (bot_id, at, api, method, status, code, message, ms)
       SELECT * FROM unnest($1::bigint[], $2::timestamptz[], $3::text[], $4::text[], $5::int[], $6::text[], $7::text[], $8::int[])`,
      [0, 1, 2, 3, 4, 5, 6, 7].map((i) => errs.map((e) => e[i])),
    );
    // the newest 200 per bot
    await db.query(
      `DELETE FROM bot_api_errors e USING (
         SELECT id FROM (SELECT id, row_number() OVER (PARTITION BY bot_id ORDER BY id DESC) AS r
                           FROM bot_api_errors WHERE bot_id = ANY($1::bigint[])) x WHERE r > 200) old
       WHERE e.id = old.id`,
      [[...new Set(errs.map((e) => e[0]))]],
    );
  }
}

/** What the Console shows: the last 24 hours by method, 7 days by day, and the latest errors. */
async function forOwner(botId) {
  await flush().catch(() => {});
  const [methods, days, recent] = await Promise.all([
    db.many(
      `SELECT api, method, sum(calls)::int AS calls, sum(calls) FILTER (WHERE status >= 400)::int AS errors,
              round(sum(ms)::numeric / nullif(sum(calls), 0))::int AS avg_ms
         FROM bot_api_hourly WHERE bot_id = $1 AND hour >= now() - interval '24 hours'
        GROUP BY api, method ORDER BY calls DESC LIMIT 50`,
      [botId],
    ),
    db.many(
      `SELECT to_char(hour AT TIME ZONE 'UTC', 'YYYY-MM-DD') AS day, sum(calls)::int AS calls,
              coalesce(sum(calls) FILTER (WHERE status >= 400), 0)::int AS errors
         FROM bot_api_hourly WHERE bot_id = $1 AND hour >= now() - interval '7 days' GROUP BY 1 ORDER BY 1`,
      [botId],
    ),
    db.many(
      `SELECT at, api, method, status, code, message, ms FROM bot_api_errors
        WHERE bot_id = $1 AND at >= now() - interval '7 days' ORDER BY id DESC LIMIT 100`,
      [botId],
    ),
  ]);
  return { methods: methods.map((m) => ({ ...m, errors: m.errors || 0 })), days, errors: recent };
}

async function sweep() {
  await db.query(`DELETE FROM bot_api_hourly WHERE hour < now() - interval '8 days'`);
  await db.query(`DELETE FROM bot_api_errors WHERE at < now() - interval '8 days'`);
}

module.exports = { track, authenticated, done, flush, forOwner, sweep };
