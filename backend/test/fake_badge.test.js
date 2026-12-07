'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const v = require('../src/utils/validate');

test('names may not carry look-alike verified marks', () => {
  for (const bad of ['OutlookFX ✅', 'Signals ☑️', 'Real ✔️', 'Official ✓']) {
    assert.throws(() => v.name(bad, { field: 'title' }), (e) => e.code === 'fake_badge', bad);
  }
  assert.equal(v.name('OutlookFX 📈', { field: 'title' }), 'OutlookFX 📈');
  assert.equal(v.name('Ali ❤️', { field: 'first_name' }), 'Ali ❤️');
  assert.equal(v.name(undefined, { field: 'x' }), undefined);
});
