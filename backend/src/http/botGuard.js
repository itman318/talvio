'use strict';

/**
 * Shared by the three Bot API doors (v1, v2, classic):
 *  • an address that keeps sending wrong tokens is slowed down (30 wrong tries a minute), before any database work;
 *  • when the token comes in the header or the address, it is checked BEFORE a file upload is read, so nobody
 *    without a valid token can make the server store files;
 *  • a file uploaded with a request that failed is deleted at once.
 */
const fs = require('fs');
const rateLimit = require('../utils/rateLimit');
const { AppError, tooMany } = require('../utils/errors');

const LIMIT = 30;
const key = (req) => `botauth:${req.ip}`;

function checkIp(req) {
  if (rateLimit.blocked(key(req), LIMIT)) throw tooMany(60, 'Too many wrong bot tokens from this address — wait a minute');
}

function noteFailure(req, err) {
  if (err && (err.code === 'invalid_token' || err.status === 401)) rateLimit.hit(key(req), LIMIT, 60 * 1000);
}

/** Deletes uploads that no media row took (a method that failed, or one that doesn't use a file). */
function dropFiles(files) {
  for (const f of [].concat(files || [])) if (f && f.path && !f.registered) fs.promises.unlink(f.path).catch(() => {});
}

/**
 * HTTP status for an error from a bot method. A request the bot got wrong (JSON that doesn't parse,
 * a file in a field the method doesn't take) is 400, not a server error.
 */
function statusOf(err) {
  if (err instanceof AppError) return err.status;
  if (err && err.code === 'LIMIT_FILE_SIZE') return 413;
  if (err && (err.name === 'MulterError' || err instanceof SyntaxError)) return 400;
  return 500;
}

/** The message a bot sees for an error that isn't an AppError. */
function messageOf(err, status) {
  if (status === 500) return 'Internal Server Error';
  if (err instanceof SyntaxError) return 'A parameter that should be JSON could not be read';
  if (err && err.name === 'MulterError' && err.code === 'LIMIT_UNEXPECTED_FILE') return `This method doesn’t take a file in the field "${err.field}"`;
  return err.message;
}

module.exports = { checkIp, noteFailure, dropFiles, statusOf, messageOf };
