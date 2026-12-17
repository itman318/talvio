'use strict';
// Hushavia Bot API v2 for Node.js 20+. Server-side use only.
const { createHash, createHmac, timingSafeEqual } = require('node:crypto');

class APIError extends Error {
  constructor(status, error) {
    super(error?.message || 'Unexpected API response');
    this.status = status;
    this.code = error?.code || 'invalid_response';
    this.retryAfter = error?.retry_after;
  }
}

class Bot {
  #key;
  constructor(key = process.env.HUSHAVIA_KEY) {
    if (typeof key !== 'string' || !/^(?:hsv|tlv|hcap)_[0-9]+_[A-Za-z0-9_]+$/.test(key)) {
      throw new TypeError('Set HUSHAVIA_KEY to a native Hushavia key');
    }
    this.#key = key;
  }
  async call(method, params = {}) {
    if (typeof method !== 'string' || !/^[a-zA-Z]+(?:\.[a-zA-Z_-]+)+$/.test(method)) {
      throw new TypeError('Invalid API method');
    }
    const response = await fetch('https://hushavia.com/api/bots/v2/' + method, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(65000),
      headers: { 'X-Bot-Key': this.#key, 'Content-Type': 'application/json' },
      body: JSON.stringify(params),
    });
    const result = await response.json().catch(() => null);
    if (!response.ok || result?.ok !== true) throw new APIError(response.status, result?.error);
    return result.data;
  }
  send(to, text, options = {}) {
    return this.call('message.send', { ...options, to, text });
  }
  async *events(after = 0) {
    for (;;) {
      const batch = await this.call('events.poll', { after, wait: 30 });
      for (const event of batch.events) {
        yield event;
        after = event.event_id;
      }
    }
  }
  link(to, text, label, url, { miniApp = false } = {}) {
    const parsed = new URL(url);
    if (parsed.protocol !== 'https:' || parsed.username || parsed.password) {
      throw new TypeError('Use a hosted HTTPS URL without credentials');
    }
    return this.send(to, text, { buttons: [[{ label, [miniApp ? 'app' : 'link']: parsed.href }]] });
  }
}

function verifyHook(rawBody, header, secret) {
  if (!secret || typeof header !== 'string' || !/^sha256=[a-f0-9]{64}$/.test(header)) return false;
  const expected = createHmac('sha256', secret).update(rawBody).digest('hex');
  return timingSafeEqual(Buffer.from(expected), Buffer.from(header.slice(7)));
}

// consume(id, expiresUnix) must atomically claim a new ID and return true once.
async function miniLogin(initData, key, consume) {
  const fields = new URLSearchParams(initData);
  const given = fields.get('hash');
  const issued = Number(fields.get('auth_date'));
  const age = Math.floor(Date.now() / 1000) - issued;
  if (!key || !fields.get('query_id') || !/^[a-f0-9]{64}$/.test(given) ||
      !/^[0-9]{10}$/.test(fields.get('auth_date')) || age < -30 || age > 300 ||
      new Set(fields.keys()).size !== [...fields.keys()].length) return null;
  fields.delete('hash');
  const check = [...fields.keys()].sort().map(k => k + '=' + fields.get(k)).join('\n');
  const digest = createHash('sha256').update(key).digest('hex');
  const signing = createHmac('sha256', 'HushaviaMiniApp').update(digest).digest();
  const expected = createHmac('sha256', signing).update(check).digest('hex');
  if (!timingSafeEqual(Buffer.from(expected), Buffer.from(given))) return null;
  const user = JSON.parse(fields.get('user'));
  return (await consume(digest + ':' + fields.get('query_id'), issued + 331)) === true ? user : null;
}

function classicBot(token = process.env.HUSHAVIA_CLASSIC_TOKEN) {
  const { Bot: Classic } = require('grammy');
  return new Classic(token, { client: { apiRoot: 'https://hushavia.com/api/classic' } });
}

module.exports = { APIError, Bot, verifyHook, miniLogin, classicBot };
