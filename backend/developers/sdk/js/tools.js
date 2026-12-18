'use strict';

class Menu {
  constructor(columns = 2) {
    if (!Number.isInteger(columns) || columns < 1 || columns > 8) throw new RangeError('Choose 1–8 columns');
    this.columns = columns;
    this.items = [];
  }
  add(label, action) {
    if (typeof action === 'string') action = { data: action };
    const keys = Object.keys(action || {});
    if (!label || keys.length !== 1 || !['data', 'link', 'app', 'inline', 'copy'].includes(keys[0])) {
      throw new TypeError('Give a label and one action');
    }
    if (keys[0] === 'data' && (!action.data || Buffer.byteLength(String(action.data)) > 64)) {
      throw new RangeError('Callback must be 1–64 bytes');
    }
    this.items.push({ label, ...action });
    return this;
  }
  build(page = 0, size = 98, prefix = 'page') {
    const start = page * size;
    if (!Number.isInteger(size) || size < 1 || size > 98 || !Number.isInteger(page) || page < 0 || start >= this.items.length) {
      throw new RangeError('Invalid page or size');
    }
    const selected = this.items.slice(start, start + size);
    const rows = [], nav = new Menu();
    for (let i = 0; i < selected.length; i += this.columns) rows.push(selected.slice(i, i + this.columns));
    if (page) nav.add('‹', prefix + ':' + (page - 1));
    if (start + size < this.items.length) nav.add('›', prefix + ':' + (page + 1));
    if (nav.items.length) rows.push(nav.items);
    return rows;
  }
}

class I18n {
  constructor(catalogs, fallback = 'en') { this.catalogs = catalogs; this.fallback = fallback; }
  t(locale, key, values = {}) {
    for (const lang of [locale, (locale || '').split('-')[0], this.fallback]) {
      if (!Object.hasOwn(this.catalogs, lang) || !Object.hasOwn(this.catalogs[lang], key)) continue;
      let text = this.catalogs[lang][key];
      for (const [name, value] of Object.entries(values)) text = text.split('{' + name + '}').join(String(value));
      return text;
    }
    return key;
  }
}

module.exports = { Menu, I18n };
