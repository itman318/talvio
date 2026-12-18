'use strict';

/**
 * Hushavia Bot API endpoint: GET/POST /api/bot/v1/<method> with "Authorization: Bearer <bot token>"
 * (or ?token=…), JSON / form / multipart (photo, document).
 *   → { ok: true, data } | { ok: false, error: { code, message, retry_after? } }
 */
const multer = require('multer');
const config = require('../config');
const settings = require('../services/settings.service');
const botService = require('../services/bot.service');
const { storage } = require('./routes.user');
const { AppError } = require('../utils/errors');
const guard = require('./botGuard');
const botlog = require('../services/botlog.service');

async function parseMultipart(req, res) {
  if (!req.is('multipart/form-data')) return null;
  const maxMb = Math.min(await settings.get('max_upload_mb'), config.uploadHardLimitMb); // bots: the normal limit
  return new Promise((resolve, reject) => {
    multer({ storage, limits: { fileSize: maxMb * 1024 * 1024, files: 1, fields: 30 } }).fields([
      { name: 'photo', maxCount: 1 },
      { name: 'document', maxCount: 1 },
    ])(req, res, (err) => {
      if (err) return reject(err);
      const f = req.files || {};
      return resolve((f.photo && f.photo[0]) || (f.document && f.document[0]) || null);
    });
  });
}

async function botApi(req, res) {
  let file = null;
  try {
    guard.checkIp(req);
    const auth = req.headers.authorization || '';
    const early = auth.startsWith('Bearer ') ? auth.slice(7).trim() : String((req.query && req.query.token) || '');
    if (early && req.is('multipart/form-data')) await botService.authenticate(early); // before any upload is stored
    file = await parseMultipart(req, res);
    const params = { ...req.query, ...(req.body && typeof req.body === 'object' ? req.body : {}) };
    const token = early || String(params.token || '');
    delete params.token;
    const data = await botService.callMethod(token, req.params.method, params, file);
    botlog.done('v1', req.params.method, 200);
    res.json({ ok: true, data });
  } catch (err) {
    guard.noteFailure(req, err);
    const status = guard.statusOf(err);
    if (status === 500) console.error('bot api error', err); // eslint-disable-line no-console
    const error = { code: status === 500 ? 'internal_error' : (err instanceof AppError && err.code) || (status === 413 ? 'file_too_large' : 'bad_request'), message: guard.messageOf(err, status) };
    if (err.extra && err.extra.retry_after) error.retry_after = err.extra.retry_after;
    botlog.done('v1', req.params.method, status, error.code, error.message);
    res.status(status).json({ ok: false, error });
  } finally {
    guard.dropFiles(Object.values(req.files || {}).flat()); // uploads the method didn't keep
  }
}
module.exports = (req, res) => botlog.track(() => botApi(req, res));
