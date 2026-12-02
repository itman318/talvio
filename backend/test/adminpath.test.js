'use strict';

const test = require('node:test');
const assert = require('node:assert');
const adminPath = require('../src/services/adminpath.service');

test('admin panel stays at /admin outside the live server', () => {
  assert.strictEqual(adminPath.get(), '/admin');
});

test('only safe admin addresses are accepted', () => {
  assert.strictEqual(adminPath.clean('console-abc123'), '/console-abc123');
  assert.strictEqual(adminPath.clean('/my_panel_2026/'), '/my_panel_2026');
  assert.strictEqual(adminPath.clean('abc'), null); // too short
  assert.strictEqual(adminPath.clean('../etc/passwd'), null);
  assert.strictEqual(adminPath.clean('a b c d e f'), null);
  assert.strictEqual(adminPath.clean(''), null);
});
