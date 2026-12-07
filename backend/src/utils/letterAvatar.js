'use strict';

/**
 * Letter avatar (initials on the app's gradient) as a PNG, for notifications of people and groups
 * without a photo — the same colours the app uses (Brand.avatarGradients, picked by id).
 */
let sharp;
try {
  sharp = require('sharp');
} catch (err) {
  console.warn('Letter avatar rendering unavailable:', err.message);
}

const GRADIENTS = [
  ['#F59A82', '#DA6A52'], ['#E884A8', '#C4547E'], ['#9C8DF0', '#6A59D8'], ['#55C4B2', '#26968A'],
  ['#EFC37C', '#D89C45'], ['#74AEEA', '#4881CF'], ['#82C79A', '#44A068'], ['#9AA2BE', '#636B89'],
];
const cache = new Map(); // "text|c" → PNG (small: a few KB each)
const MAX = 500;

/** "Mr Ms" → "MM", "ali" → "A"; letters only from the first and last word. */
function initials(name) {
  const parts = String(name || '').trim().split(/\s+/).filter((p) => p && !p.startsWith('@') && /^[\p{L}\p{N}]/u.test(p));
  if (!parts.length) return '?';
  const first = [...parts[0]][0] || '';
  const last = parts.length > 1 ? [...parts[parts.length - 1]][0] || '' : '';
  return (first + last).toUpperCase();
}

/** Only what initials() can produce: up to 2 characters, nothing that could break the SVG. */
function clean(text) {
  return [...String(text || '?').replace(/[<>&"'\\\s]/g, '')].slice(0, 2).join('') || '?';
}

async function png(textRaw, colorRaw) {
  if (!sharp) return null;
  const text = clean(textRaw);
  const c = Math.abs(Number.parseInt(colorRaw, 10) || 0) % GRADIENTS.length;
  const key = `${text}|${c}`;
  const hit = cache.get(key);
  if (hit) return hit;
  const [a, b] = GRADIENTS[c];
  const size = [...text].length > 1 ? 50 : 60;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="192" height="192" viewBox="0 0 192 192">
<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient></defs>
<rect width="192" height="192" fill="url(#g)"/>
<text x="96" y="96" dy="0.35em" text-anchor="middle" font-family="DejaVu Sans, Noto Sans, sans-serif" font-weight="700" font-size="${size * 1.25}" fill="#fff">${text}</text>
</svg>`;
  const out = await sharp(Buffer.from(svg)).png({ compressionLevel: 9 }).toBuffer();
  if (cache.size >= MAX) cache.delete(cache.keys().next().value);
  cache.set(key, out);
  return out;
}

/** Public URL of the letter avatar for a name; id picks the colour (as in the app). */
function urlFor(publicUrl, name, id) {
  if (!sharp) return undefined;
  return `${publicUrl}/api/avatar/letters.png?t=${encodeURIComponent(initials(name))}&c=${Math.abs(Number(id) || 0) % GRADIENTS.length}`;
}

module.exports = { png, urlFor, initials, clean };
