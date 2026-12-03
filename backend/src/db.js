'use strict';

const { Pool, types } = require('pg');
const config = require('./config');

// Return BIGINT/COUNT(*) values as JS numbers (ids stay far below 2^53).
types.setTypeParser(20, (v) => (v === null ? null : parseInt(v, 10)));
// BIGINT[] columns → arrays of numbers
types.setTypeParser(1016, (v) => (v === null ? null : v.replace(/[{}]/g, '').split(',').filter(Boolean).map((x) => parseInt(x, 10))));
// DATE columns stay 'YYYY-MM-DD' strings (no timezone shifts).
types.setTypeParser(1082, (v) => v);

const pool = new Pool({
  connectionString: config.databaseUrl,
  max: 20,
  idleTimeoutMillis: 30000,
});

pool.on('error', (err) => {
  // eslint-disable-next-line no-console
  console.error('Postgres pool error:', err.code || '', err.message); // one line (the full object dump flooded the log)
});

function query(text, params) {
  return pool.query(text, params);
}

async function one(text, params) {
  const r = await pool.query(text, params);
  return r.rows[0] || null;
}

async function many(text, params) {
  const r = await pool.query(text, params);
  return r.rows;
}

/**
 * Run fn(client) inside a transaction. The client has the same query() API.
 */
async function tx(fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    try {
      await client.query('ROLLBACK');
    } catch (_) {
      /* ignore */
    }
    throw err;
  } finally {
    client.release();
  }
}

async function close() {
  await pool.end();
}

module.exports = { pool, query, one, many, tx, close };
