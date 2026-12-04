'use strict';

/**
 * In-app updates: the newest Android build comes from the project's GitHub release
 * ("android-latest", published by CI). The app asks the server — not GitHub — so it
 * works the same for everyone and GitHub's rate limits never reach the phones.
 */

const fs = require('fs');
const path = require('path');
const config = require('../config');
const settings = require('./settings.service');

const REPO = process.env.APP_RELEASE_REPO || 'itman318/talvio';
const TAG = process.env.APP_RELEASE_TAG || 'android-latest';
// Only approved Android builds are offered to phones. The range can be changed on the server
// (APP_UPDATE_MIN_BUILD / APP_UPDATE_MAX_BUILD); 0 means no limit on that side.
// Approved: 409 (Dec 2 2026). A new build reaches phones only after this number is raised.
const MIN_BUILD = Number(process.env.APP_UPDATE_MIN_BUILD ?? 393);
const MAX_BUILD = Number(process.env.APP_UPDATE_MAX_BUILD ?? 409);
// The admin panel's "Approve" sets app_update_approved_build; until then the server default above.
async function maxBuild() {
  return Number(await settings.get('app_update_approved_build')) || MAX_BUILD;
}
const approved = (d, max) => !!d && (!MIN_BUILD || d.build >= MIN_BUILD) && (!max || d.build <= max);
const TTL_MS = 2 * 60 * 1000; // a new build reaches phones within ~2 minutes
const FAILURE_RETRY_MS = 60 * 1000;
const FRESH_MS = 20 * 1000; // "Check for updates" button: ask GitHub again if older than this

let cache = { at: 0, data: null };
let retryAt = 0;
let inFlight = null;

/** Turns a GitHub release into { build, version, published_at, assets: { name: { url, size, sha256 } } }. */
function parseRelease(r) {
  if (!r || !Array.isArray(r.assets)) return null;
  const m = /#(\d+)/.exec(r.name || '') || /Hushavia \d+\.\d+\.(\d+)/.exec(r.body || '');
  if (!m) return null;
  const build = Number(m[1]);
  const assets = {};
  for (const a of r.assets) {
    if (!a || !/\.apk$/.test(a.name) || typeof a.browser_download_url !== 'string' ||
        !a.browser_download_url.startsWith('https://')) continue;
    const sha = typeof a.digest === 'string' && a.digest.startsWith('sha256:') ? a.digest.slice(7) : null;
    assets[a.name] = { url: a.browser_download_url, size: a.size, sha256: sha };
  }
  if (!Object.keys(assets).length) return null;
  return { build, version: `1.1.${build}`, published_at: r.published_at || r.created_at || null, assets };
}

/**
 * Our own server first: CI copies every build to downloadDir with latest.json
 * { build, published_at, files: { "hushavia.apk": { file, size, sha256 }, ... } }.
 */
function fromOwnServer() {
  try {
    const j = JSON.parse(fs.readFileSync(path.join(config.downloadDir, 'latest.json'), 'utf8'));
    const build = parseInt(j.build, 10);
    if (!build) return null;
    const assets = {};
    for (const [name, f] of Object.entries(j.files || {})) {
      if (f && /^[A-Za-z0-9._-]+\.apk$/.test(f.file || '') && fs.existsSync(path.join(config.downloadDir, f.file))) {
        assets[name] = { url: `/download/${f.file}`, size: f.size || null, sha256: f.sha256 || null };
      }
    }
    return Object.keys(assets).length ? { build, version: `1.1.${build}`, published_at: j.published_at || null, assets } : null;
  } catch (_) {
    return null;
  }
}

async function refreshRelease() {
  try {
    const res = await fetch(`https://api.github.com/repos/${REPO}/releases/tags/${TAG}`, {
      headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'hushavia-server' },
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) throw new Error(`github ${res.status}`);
    const data = parseRelease(await res.json());
    if (!data) throw new Error('Release has no usable APKs');
    cache = { at: Date.now(), data };
    retryAt = 0;
  } catch (_) {
    retryAt = Date.now() + FAILURE_RETRY_MS; // keep the last answer, even for manual checks
  }
}

async function latest({ fresh = false } = {}) {
  const max = await maxBuild();
  const own = fromOwnServer();
  if (own) return approved(own, max) ? own : null;
  const now = Date.now();
  if (inFlight) {
    await inFlight;
  } else if ((!retryAt && (!cache.at || now - cache.at >= (fresh ? FRESH_MS : TTL_MS))) ||
             (retryAt && now >= retryAt)) {
    inFlight = Promise.resolve().then(refreshRelease).finally(() => { inFlight = null; });
    await inFlight;
  }
  return approved(cache.data, max) ? cache.data : null;
}

/** For the admin panel: the newest build on the server and the one phones are offered. */
async function approvalStatus() {
  const own = fromOwnServer();
  const max = await maxBuild();
  const apk = own && own.assets['hushavia.apk'];
  return {
    available: own ? { build: own.build, version: own.version, published_at: own.published_at, size: apk ? apk.size : null } : null,
    approved_build: max,
    waiting: !!own && own.build > max,
  };
}

/** Approve the newest build on the server: phones start getting it within ~2 minutes. */
async function approve(build, adminId) {
  const { badRequest, conflict } = require('../utils/errors'); // eslint-disable-line global-require
  const own = fromOwnServer();
  const b = parseInt(build, 10);
  if (!own || b !== own.build) {
    throw conflict('not_latest', 'That build is not the newest one on the server. Refresh and try again.');
  }
  if (MIN_BUILD && b < MIN_BUILD) {
    throw badRequest('too_old', 'That build is too old.');
  }
  await settings.update({ app_update_approved_build: b }, adminId);
  return approvalStatus();
}

const ABI_FILES = new Map([
  ['', 'hushavia.apk'], // older callers may not send an ABI
  ['arm64-v8a', 'hushavia.apk'],
  ['armeabi-v7a', 'hushavia-arm32.apk'],
  ['x86_64', 'hushavia-x86_64-emulator.apk'],
]);

function olderThan(a, b) {
  const pa = String(a || '0').split('.').map((x) => parseInt(x, 10) || 0);
  const pb = String(b || '0').split('.').map((x) => parseInt(x, 10) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i += 1) {
    if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) < (pb[i] || 0);
  }
  return false;
}

/** What the phone (build N, CPU type abi) should do. */
async function check({ build, abi, fresh = false, base = '' } = {}) {
  const current = Math.max(0, parseInt(build, 10) || 0);
  const l = await latest({ fresh });
  const notes = String((await settings.get('app_update_notes')) || '');
  const minVersion = await settings.get('min_app_version');
  const force = olderThan(`1.1.${current}`, minVersion);
  // "nothing newer" is reported as the phone's own build, so apps already installed (which compare the two
  // numbers) say "you have the newest" instead of "could not confirm" — e.g. on a test build newer than the published one
  if (!current) return { update: false, force, current_build: current, latest_build: l ? l.build : null };
  if (!l) return { update: false, force, current_build: current, latest_build: current };
  const file = ABI_FILES.get(abi ?? '');
  const asset = file ? l.assets[file] : null; // do not guess an architecture
  if (!asset || l.build <= current) return { update: false, force, current_build: current, latest_build: Math.max(l.build, current) };
  return {
    update: true,
    force,
    current_build: current,
    latest_build: l.build,
    version: l.version,
    url: asset.url.startsWith('/') ? `${base}${asset.url}` : asset.url, // the phone needs a full address
    size: asset.size,
    sha256: asset.sha256,
    notes,
    published_at: l.published_at,
  };
}

/** Tests: pretend this is what GitHub said. */
function _setRelease(release) {
  cache = { at: Date.now(), data: release ? parseRelease(release) : null };
  retryAt = 0;
}

module.exports = {
  approvalStatus,
  approve, check, latest, parseRelease, _setRelease };
