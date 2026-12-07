'use strict';

const test = require('node:test');
const assert = require('node:assert');
const letters = require('../src/utils/letterAvatar');

test('initials come from the first and last word', () => {
  assert.strictEqual(letters.initials('Mr Ms'), 'MM');
  assert.strictEqual(letters.initials('ali'), 'A');
  assert.strictEqual(letters.initials('  '), '?');
  assert.strictEqual(letters.initials('OutlookFX ✅'), 'O');
});

test('nothing that could break the picture gets in', () => {
  assert.strictEqual(letters.clean('<x>&y'), 'xy');
  assert.strictEqual(letters.clean('"\''), '?');
});

test('a PNG comes out, and the url carries only initials and a colour', async () => {
  const png = await letters.png('MM', 3);
  assert.ok(png.length > 100);
  assert.strictEqual(png.subarray(1, 4).toString(), 'PNG');
  assert.strictEqual(letters.urlFor('https://x.com', 'Mr Ms', 11), 'https://x.com/api/avatar/letters.png?t=MM&c=3');
});
