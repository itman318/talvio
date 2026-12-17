'use strict';

/**
 * Hushavia Bot API v2: GET/POST /api/bots/v2/<method>, key in "X-Bot-Key" (or "Authorization: Bearer", or ?key=).
 * JSON, form or multipart (one file in the field "file"). → { ok: true, data } | { ok: false, error: { code, message } }
 */
const multer = require('multer');
const config = require('../config');
const settings = require('../services/settings.service');
const v2 = require('../services/botv2.service');
const { storage } = require('./routes.user');
const { AppError } = require('../utils/errors');
const guard = require('./botGuard');
const botlog = require('../services/botlog.service');

async function parseMultipart(req, res) {
  if (!req.is('multipart/form-data')) return null;
  if (req.params.method === 'message.album') {
    const max = Math.min(await settings.get('max_upload_mb'), config.uploadHardLimitMb);
    return new Promise((resolve, reject) => {
      multer({ storage, limits: { fileSize: max * 1024 * 1024, files: 10, fields: 30 } }).any()(req, res, err => {
        if (err) return reject(err);
        resolve(Object.fromEntries((req.files || []).map(part => [part.fieldname, part])));
      });
    });
  }
  const maxMb = Math.min(await settings.get('max_upload_mb'), config.uploadHardLimitMb);
  return new Promise((resolve, reject) => {
    multer({ storage, limits: { fileSize: maxMb * 1024 * 1024, files: 1, fields: 30 } }).single('file')(req, res, (err) => (err ? reject(err) : resolve(req.file || null)));
  });
}

/** GET /api/bots/v2/file/<id> with X-Bot-Key: a file the bot may see, as a download. */
async function fileDownload(req, res) {
  try {
    guard.checkIp(req);
    const auth = req.headers.authorization || '';
    const key = req.get('x-bot-key') || (auth.startsWith('Bearer ') ? auth.slice(7).trim() : String(req.query.key || ''));
    const b = await require('../services/bot.service').authenticate(key); // eslint-disable-line global-require
    const media = require('../services/media.service'); // eslint-disable-line global-require
    const m = await media.getAccessible(b.user_id, req.params.id);
    res.set('X-Content-Type-Options', 'nosniff');
    res.type('application/octet-stream');
    res.attachment(m.original_name || 'file');
    res.sendFile(media.absolutePath(m));
  } catch (err) {
    guard.noteFailure(req, err);
    const status = err instanceof AppError ? err.status : 500;
    res.status(status).json({ ok: false, error: { code: err.code || 'internal_error', message: status === 500 ? 'Internal Server Error' : err.message } });
  }
}

async function botApiV2(req, res) {
  let file = null;
  try {
    guard.checkIp(req);
    const auth = req.headers.authorization || '';
    const early = req.get('x-bot-key') || (auth.startsWith('Bearer ') ? auth.slice(7).trim() : String((req.query && req.query.key) || ''));
    if (early && req.is('multipart/form-data')) await require('../services/bot.service').authenticate(early); // eslint-disable-line global-require
    file = await parseMultipart(req, res);
    const params = { ...req.query, ...(req.body && typeof req.body === 'object' ? req.body : {}) };
    const key = early || String(params.key || '');
    delete params.key;
    const data = await v2.call(key, req.params.method, params, file);
    botlog.done('v2', req.params.method, 200);
    res.json({ ok: true, data });
  } catch (err) {
    guard.noteFailure(req, err);
    if (req.params.method !== 'message.album' && !file?.registered) guard.dropFiles(file);
    const status = err instanceof AppError ? err.status : err.code === 'LIMIT_FILE_SIZE' ? 413 : 500;
    if (status === 500) console.error('bot api v2 error', err); // eslint-disable-line no-console
    const error = { code: status === 500 ? 'internal_error' : err.code || 'bad_request', message: status === 500 ? 'Internal Server Error' : err.message };
    if (err.extra && err.extra.retry_after) error.retry_after = err.extra.retry_after;
    botlog.done('v2', req.params.method, status, error.code, error.message);
    res.status(status).json({ ok: false, error });
  } finally {
    if (req.params.method === 'message.album') {
      for (const part of req.files || []) if (!part.registered) guard.dropFiles(part);
    }
  }
}

// each request in its own log context (filled once the key is accepted)
module.exports = (req, res) => botlog.track(() => botApiV2(req, res));
module.exports.fileDownload = fileDownload;
