'use strict';

const fs = require('fs');
const path = require('path');
const config = require('../config');
const db = require('../db');
const settings = require('./settings.service');
const rateLimit = require('../utils/rateLimit');
const v = require('../utils/validate');
const { badRequest, notFound, forbidden } = require('../utils/errors');
const images = require('../utils/images');

const KINDS = ['image', 'video', 'voice', 'file', 'avatar', 'sticker'];
const SAFE_IMAGE_MIMES = ['image/jpeg', 'image/png', 'image/gif', 'image/webp', 'image/heic', 'image/heif'];
const VOICE_EXT = ['.m4a', '.aac', '.ogg', '.opus', '.mp3', '.wav', '.webm'];

function mimeAllowed(kind, mime, originalName) {
  const ext = path.extname(originalName || '').toLowerCase();
  switch (kind) {
    case 'image':
      return SAFE_IMAGE_MIMES.includes(mime);
    case 'avatar':
      return ['image/jpeg', 'image/png', 'image/webp', 'image/gif'].includes(mime); // GIF / animated WebP: Plus
    case 'sticker':
      return ['image/png', 'image/webp', 'image/gif'].includes(mime);
    case 'video':
      return mime.startsWith('video/');
    case 'voice':
      return mime.startsWith('audio/') || (mime === 'application/octet-stream' && VOICE_EXT.includes(ext));
    case 'file':
      return true;
    default:
      return false;
  }
}

function optInt(value, max) {
  if (value === undefined || value === null || value === '') return null;
  const n = parseInt(value, 10);
  return Number.isFinite(n) && n >= 0 && n <= max ? n : null;
}

function serialize(m, opts = {}) {
  if (!m) return null;
  return {
    id: m.id,
    kind: m.kind,
    mime: m.mime,
    size: m.size_bytes,
    name: m.original_name,
    duration: m.duration_sec,
    width: m.width,
    height: m.height,
    ...(m.thumb && !opts.noThumb ? { thumb: m.thumb } : {}),
    url: m.is_public ? `/api/media/${m.id}/public` : `/api/media/${m.id}`,
  };
}

function removeFile(file) {
  if (file && file.path) fs.unlink(file.path, () => {});
}

/**
 * Registers a file that multer already wrote to disk.
 * `file` = multer file ({ path, size, mimetype, originalname }), `body` = form fields.
 */
async function registerUpload(userId, file, body) {
  if (!file) throw badRequest('file_required', 'No file uploaded (form field name must be "file")');
  try {
    rateLimit.enforce(`upload:${userId}`, 60, 10 * 60 * 1000, 'Too many uploads, please wait a bit');
    const kind = v.oneOf(body.kind || 'file', KINDS, 'kind');
    const mime = String(file.mimetype || 'application/octet-stream').toLowerCase();
    if (!mimeAllowed(kind, mime, file.originalname)) {
      throw badRequest('invalid_file_type', `This file type is not allowed for ${kind}`);
    }
    if (kind === 'sticker' && file.size > 1024 * 1024) throw badRequest('file_too_large', 'A sticker must be smaller than 1 MB');
    if (kind === 'avatar' && (mime === 'image/gif' || (mime === 'image/webp' && (await images.isAnimated(file.path))))) {
      if (file.size > 8 * 1024 * 1024) throw badRequest('file_too_large', 'An animated profile photo must be smaller than 8 MB');
      if (!(await require('./payment.service').limitsFor(userId)).animated_avatar) { // eslint-disable-line global-require
        throw forbidden('premium_required', 'Animated profile photos are part of Hushavia Plus');
      }
    }
    const maxMb = (await require('./payment.service').limitsFor(userId)).upload_mb; // lazy: avoids circular import
    if (file.size > maxMb * 1024 * 1024) {
      throw badRequest('file_too_large', `File is larger than ${maxMb} MB`);
    }
    const rel = path.relative(config.uploadDir, file.path);
    if (rel.startsWith('..') || path.isAbsolute(rel)) throw new Error('Upload stored outside upload dir');
    const name = String(file.originalname || '').replace(/[\r\n"\\/]/g, '_').slice(0, 255);
    const row = await db.one(
      `INSERT INTO media (uploader_id, kind, mime, size_bytes, storage_path, original_name, duration_sec, width, height, is_public)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING *`,
      [
        userId,
        kind,
        mime,
        file.size,
        rel,
        name,
        optInt(body.duration, 86400),
        optInt(body.width, 100000),
        optInt(body.height, 100000),
        kind === 'avatar' || kind === 'sticker',
      ],
    );
    if (kind === 'image') await addPhotoInfo(row);
    if (kind === 'video') await addVideoInfo(row);
    return serialize(row);
  } catch (err) {
    removeFile(file);
    throw err;
  }
}

function timeout(ms) {
  return new Promise((resolve) => setTimeout(() => resolve(null), ms).unref());
}

/** Fills the tiny inline thumb (and real size) of a photo; makes the bubble preview in the background. */
async function addPhotoInfo(row) {
  if (!images.available() || !images.PREVIEWABLE.includes(row.mime)) return row;
  const abs = path.resolve(config.uploadDir, row.storage_path);
  try {
    const info = await Promise.race([images.analyze(abs, row.mime), timeout(4000)]);
    if (info && info.thumb) {
      const width = row.width || info.width;
      const height = row.height || info.height;
      await db.query('UPDATE media SET thumb = $2, width = $3, height = $4 WHERE id = $1', [row.id, info.thumb, width, height]);
      Object.assign(row, { thumb: info.thumb, width, height });
    }
  } catch (_) {
    // a photo sharp can't read still sends — just without the instant preview
  }
  images.preview(abs, row.mime, Number(row.size_bytes)).catch(() => {});
  return row;
}

/** Video: poster frame (served as ?v=p), inline thumb, and size/length when the phone didn't send them. */
async function addVideoInfo(row) {
  const abs = path.resolve(config.uploadDir, row.storage_path);
  try {
    const info = await Promise.race([images.videoPoster(abs), timeout(8000)]);
    if (info && info.thumb) {
      const width = row.width || info.width;
      const height = row.height || info.height;
      const duration = row.duration_sec || info.duration;
      await db.query('UPDATE media SET thumb = $2, width = $3, height = $4, duration_sec = $5 WHERE id = $1', [row.id, info.thumb, width, height, duration]);
      Object.assign(row, { thumb: info.thumb, width, height, duration_sec: duration });
    }
  } catch (_) {
    // the video still sends, just without a poster
  }
  return row;
}

/** Older photos: adds thumbs a few at a time in the background (after a deploy). */
async function backfillThumbs(limit = 300) {
  if (!images.available()) return 0;
  const rows = await db.many(
    `SELECT * FROM media WHERE thumb IS NULL AND NOT thumb_failed
     AND ((kind = 'image' AND mime = ANY($1::text[])) OR (kind = 'video' AND $3::boolean)) ORDER BY id DESC LIMIT $2`,
    [images.PREVIEWABLE, limit, images.hasFfmpeg()],
  );
  for (const r of rows) {
    if (r.kind === 'video') await addVideoInfo(r);
    else await addPhotoInfo(r);
    if (!r.thumb) await db.query('UPDATE media SET thumb_failed = TRUE WHERE id = $1', [r.id]);
  }
  return rows.length; // rows looked at: 0 = nothing left
}

/** Returns the media row if the user may download it, otherwise throws 404. */
async function getAccessible(userId, mediaIdRaw) {
  const mediaId = v.id(mediaIdRaw, 'media_id');
  const storyVisible = require('./story.service').visibleSql('$2'); // lazy: avoids circular import
  const highlightVisible = require('./story.service').highlightVisibleSql('$2');
  const m = await db.one(
    `SELECT m.* FROM media m
     WHERE m.id = $1 AND (NOT m.verification_proof OR m.uploader_id = $2) AND (
       m.is_public
       OR m.uploader_id = $2
       OR EXISTS (
         SELECT 1 FROM messages msg
         JOIN chat_members cm ON cm.chat_id = msg.chat_id AND cm.user_id = $2
         WHERE msg.media_id = m.id AND msg.deleted_at IS NULL AND msg.id > cm.cleared_before_id
           -- view once: only right after opening it (the sender always can)
           AND (NOT COALESCE((msg.meta->>'view_once')::boolean, FALSE) OR msg.sender_id = $2 OR EXISTS (
             SELECT 1 FROM message_once_views ov WHERE ov.message_id = msg.id AND ov.user_id = $2 AND ov.opened_at > now() - interval '3 minutes'
           ))
           -- paid photos and videos: only for the sender and the people who paid
           AND (msg.meta->'paid' IS NULL OR msg.sender_id = $2 OR EXISTS (
             SELECT 1 FROM paid_unlocks pu WHERE pu.message_id = msg.id AND pu.user_id = $2
           ))
       )
       OR EXISTS (SELECT 1 FROM stories s WHERE (s.media_id = m.id OR s.music_media_id = m.id) AND ${storyVisible})
       OR EXISTS (SELECT 1 FROM stories s JOIN story_highlight_items hi ON hi.story_id = s.id WHERE (s.media_id = m.id OR s.music_media_id = m.id) AND ${highlightVisible})
       -- a reply / reaction / mention in a chat keeps showing its story's picture after the 24 hours
       -- (until the story's owner deletes it), for the people in that chat with the story's owner
       OR EXISTS (
         SELECT 1 FROM stories s
         JOIN messages msg ON (msg.meta->'story'->>'id') = s.id::text AND msg.meta->'story' IS NOT NULL
         JOIN chat_members cm ON cm.chat_id = msg.chat_id AND cm.user_id = $2
         JOIN chat_members co ON co.chat_id = msg.chat_id AND co.user_id = s.user_id
         WHERE s.media_id = m.id AND s.deleted_at IS NULL AND msg.deleted_at IS NULL AND msg.id > cm.cleared_before_id
       )
       OR EXISTS (
         SELECT 1 FROM secret_messages sm JOIN secret_chats sc ON sc.id = sm.secret_chat_id
         WHERE sm.media_id = m.id AND sc.status = 'active' AND (sc.initiator_id = $2 OR sc.peer_id = $2)
       )
     )`,
    [mediaId, userId],
  );
  if (!m) throw notFound('media_not_found', 'File not found');
  return m;
}

/** Bubble-size version of a photo when one exists (or can be made), else the original. */
async function previewPath(m, variant = 'p') {
  const abs = absolutePath(m);
  if (m.kind === 'video') {
    // a video's preview is its poster frame — never the video itself
    const poster = images.previewPathFor(abs, 'p');
    if (variant === 'p' && fs.existsSync(poster)) return poster;
    throw notFound('no_preview', 'This video has no preview');
  }
  if (m.kind !== 'image' && m.kind !== 'avatar') return abs;
  return (await images.preview(abs, m.mime, Number(m.size_bytes), variant)) || abs;
}

/** Part of a view-once message? Then nothing may keep a copy (no browser cache). */
async function isViewOnce(mediaId) {
  const r = await db.one("SELECT 1 AS x FROM messages WHERE media_id = $1 AND COALESCE((meta->>'view_once')::boolean, FALSE) LIMIT 1", [mediaId]);
  return !!r;
}

async function getPublic(mediaIdRaw) {
  const m = await db.one('SELECT * FROM media WHERE id = $1 AND is_public AND NOT verification_proof', [v.id(mediaIdRaw, 'media_id')]);
  if (!m) throw notFound('media_not_found', 'File not found');
  return m;
}

function absolutePath(m) {
  const abs = path.resolve(config.uploadDir, m.storage_path);
  if (!abs.startsWith(config.uploadDir + path.sep)) throw notFound('media_not_found', 'File not found');
  return abs;
}

/** Browsers may render these inline safely; everything else is served as a download. */
function isInlineSafe(m) {
  return SAFE_IMAGE_MIMES.includes(m.mime) || m.mime.startsWith('video/') || m.mime.startsWith('audio/');
}

module.exports = { KINDS, isViewOnce, serialize, registerUpload, backfillThumbs, previewPath, getAccessible, getPublic, absolutePath, isInlineSafe };
