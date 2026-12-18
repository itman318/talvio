// Library guide pages: this server's address in the examples, copy buttons, tabs (your language is
// remembered), light code colours, finding a page from the menu, and the theme switch.
(function () {
  'use strict';
  var base = location.origin;
  document.querySelectorAll('.base').forEach(function (el) { el.textContent = base; });

  // ---- light syntax colours (comments, strings, keywords, numbers) — runs on plain text, so nothing is injected
  var KEYS = {
    python: /\b(import|from|def|return|if|elif|else|while|for|in|not|and|or|True|False|None|raise|as|with|async|await)\b/,
    js: /\b(const|let|var|function|return|if|else|for|of|in|async|await|new|throw|true|false|null|require)\b/,
    php: /\b(if|else|function|return|true|false|null|exit|echo)\b/,
    bash: /\b(curl)\b/,
    json: /\b(true|false|null)\b/,
  };
  function esc(s) { return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
  function paint(el) {
    var lang = el.getAttribute('data-lang');
    var key = KEYS[lang];
    if (!key) return;
    var com = lang === 'python' || lang === 'bash' ? '#[^\\n]*' : '\\/\\/[^\\n]*';
    var re = new RegExp('(' + com + ')|("(?:[^"\\\\\\n]|\\\\.)*"|\'(?:[^\'\\\\\\n]|\\\\.)*\'|`[^`]*`)|' + key.source + '|\\b(\\d+(?:\\.\\d+)?)\\b', 'g');
    var text = el.textContent;
    var out = '';
    var last = 0;
    text.replace(re, function (m, c, s, k, n, i) {
      out += esc(text.slice(last, i));
      var cls = c ? 'c' : s ? 's' : k ? 'k' : 'n';
      // "#" inside a shell line that isn't a comment (e.g. URLs) — leave it
      if (c && lang === 'bash' && i > 0 && text[i - 1] !== '\n' && text[i - 1] !== ' ') cls = '';
      out += cls ? '<span class="' + cls + '">' + esc(m) + '</span>' : esc(m);
      last = i + m.length;
      return m;
    });
    el.innerHTML = out + esc(text.slice(last));
  }
  document.querySelectorAll('pre code[data-lang]').forEach(paint);

  // ---- copy
  function copyText(text, btn) {
    var done = function () {
      btn.textContent = 'Copied';
      btn.classList.add('ok');
      setTimeout(function () { btn.textContent = 'Copy'; btn.classList.remove('ok'); }, 1400);
    };
    if (navigator.clipboard && window.isSecureContext) navigator.clipboard.writeText(text).then(done, function () {});
    else {
      var t = document.createElement('textarea');
      t.value = text; t.style.position = 'fixed'; t.style.opacity = '0';
      document.body.appendChild(t); t.select();
      try { document.execCommand('copy'); done(); } catch (e) { /* ignore */ }
      t.remove();
    }
  }
  document.querySelectorAll('.copy').forEach(function (btn) {
    btn.addEventListener('click', function () {
      var box = btn.closest('.tabs') || btn.closest('.code');
      var code = box.classList.contains('tabs') ? box.querySelector('[role=tabpanel]:not([hidden]) code') : box.querySelector('code');
      copyText(code.textContent, btn);
    });
  });

  // ---- tabs (the choice is remembered, so every example shows your language)
  var saved = null;
  try { saved = localStorage.getItem('hv_docs_lang'); } catch (e) { /* private mode */ }
  function choose(tabs, i) {
    tabs.querySelectorAll('[role=tab]').forEach(function (t, j) { t.setAttribute('aria-selected', String(i === j)); t.tabIndex = i === j ? 0 : -1; });
    tabs.querySelectorAll('[role=tabpanel]').forEach(function (p, j) { p.hidden = i !== j; });
  }
  document.querySelectorAll('.tabs').forEach(function (tabs) {
    var list = tabs.querySelectorAll('[role=tab]');
    list.forEach(function (t, i) {
      if (saved && t.textContent.indexOf(saved) === 0) choose(tabs, i);
      t.addEventListener('click', function () {
        choose(tabs, i);
        var lang = t.textContent.split(' ')[0];
        try { localStorage.setItem('hv_docs_lang', lang); } catch (e) { /* ignore */ }
      });
      t.addEventListener('keydown', function (e) {
        if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') return;
        var n = (i + (e.key === 'ArrowRight' ? 1 : list.length - 1)) % list.length;
        choose(tabs, n); list[n].focus();
      });
    });
  });

  // ---- find a page or section in the menu
  var q = document.getElementById('q');
  var side = document.getElementById('side');
  if (q && side) {
    q.addEventListener('input', function () {
      var v = q.value.trim().toLowerCase();
      side.querySelectorAll('a').forEach(function (a) { a.hidden = v && a.textContent.toLowerCase().indexOf(v) < 0 && (a.getAttribute('data-k') || '').indexOf(v) < 0; });
      side.querySelectorAll('h4').forEach(function (h) {
        var n = h.nextElementSibling; var any = false;
        while (n && n.tagName === 'A') { if (!n.hidden) any = true; n = n.nextElementSibling; }
        h.hidden = !any;
      });
    });
    q.addEventListener('keydown', function (e) {
      if (e.key === 'Enter') { var first = side.querySelector('a:not([hidden])'); if (first) location.href = first.href; }
      else if (e.key === 'Escape') { q.value = ''; q.dispatchEvent(new Event('input')); q.blur(); }
    });
    document.addEventListener('keydown', function (e) {
      if (e.key === '/' && document.activeElement !== q && !/input|textarea/i.test(document.activeElement.tagName)) { e.preventDefault(); q.focus(); }
    });
  }

  // ---- menu on small screens
  var side = document.getElementById('side');
  var menu = document.querySelector('.menu');
  menu.addEventListener('click', function () {
    var open = side.classList.toggle('open');
    menu.setAttribute('aria-expanded', String(open));
  });
  side.addEventListener('click', function (e) {
    if (e.target.tagName === 'A') { side.classList.remove('open'); menu.setAttribute('aria-expanded', 'false'); }
  });

  var top = document.getElementById('totop');
  window.addEventListener('scroll', function () { top.classList.toggle('show', window.scrollY > 900); }, { passive: true });
  top.addEventListener('click', function () { window.scrollTo({ top: 0 }); });

  // ---- light / dark
  var root = document.documentElement;
  try { var th = localStorage.getItem('hv_docs_theme'); if (th) root.setAttribute('data-theme', th); } catch (e) { /* ignore */ }
  document.getElementById('theme').addEventListener('click', function () {
    var dark = root.getAttribute('data-theme') ? root.getAttribute('data-theme') === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches;
    var next = dark ? 'light' : 'dark';
    root.setAttribute('data-theme', next);
    try { localStorage.setItem('hv_docs_theme', next); } catch (e) { /* ignore */ }
  });
}());
