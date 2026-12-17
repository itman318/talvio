'use strict';

/**
 * Hushavia Bot API — Classic (see services/botclassic.service.js):
 *   {base}/bot<token>/<method>  and  {base}/file/bot<token>/<file_path>,  base = /api/classic
 * Accepts JSON, urlencoded and multipart (files in any field).
 */
const fs = require('fs');
const multer = require('multer');
const config = require('../config');
const settings = require('../services/settings.service');
const classic = require('../services/botclassic.service');
const media = require('../services/media.service');
const { storage } = require('./routes.user');
const guard = require('./botGuard');
const botlog = require('../services/botlog.service');

async function parseMultipart(req, res) {
  if (!req.is('multipart/form-data')) return {};
  const maxMb = Math.min(await settings.get('max_upload_mb'), config.uploadHardLimitMb);
  return new Promise((resolve, reject) => {
    multer({ storage, limits: { fileSize: maxMb * 1024 * 1024, files: 10, fields: 60 } }).any()(req, res, (err) => {
      if (err) return reject(err);
      const files = Object.create(null);
      for (const f of req.files || []) files[f.fieldname] = f;
      return resolve(files);
    });
  });
}

async function method(req, res) {
  let files = {};
  try {
    guard.checkIp(req);
    if (req.is('multipart/form-data')) await classic.checkToken(req.params[0]); // before any upload is stored
    files = await parseMultipart(req, res);
    const params = { ...req.query, ...(req.body && typeof req.body === 'object' ? req.body : {}) };
    const result = await classic.call(req.params[0], req.params[1], params, files);
    botlog.done('classic', req.params[1], 200);
    res.json({ ok: true, result });
  } catch (err) {
    guard.noteFailure(req, err);
    const { status, body } = classic.errorBody(err);
    if (status === 500) console.error('classic bot api error', err); // eslint-disable-line no-console
    botlog.done('classic', req.params[1], status, body && body.error_code, body && body.description);
    res.status(status).json(body);
  } finally {
    for (const f of req.files || []) {
      if (!f.registered) fs.promises.unlink(f.path).catch(() => {});
    }
  }
}

async function file(req, res) {
  try {
    guard.checkIp(req);
    const m = await classic.fileFor(req.params[0], req.params[1]);
    // a file someone uploaded must never run as a web page on our address
    res.set('X-Content-Type-Options', 'nosniff');
    if (media.isInlineSafe(m)) {
      res.type(m.mime);
    } else {
      res.type('application/octet-stream');
      res.attachment(m.original_name || 'file');
    }
    res.sendFile(media.absolutePath(m));
  } catch (err) {
    guard.noteFailure(req, err);
    const { status, body } = classic.errorBody(err);
    res.status(status).json(body);
  }
}

module.exports = { method: (req, res) => botlog.track(() => method(req, res)), file };
