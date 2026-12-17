/*
 * Hushavia Mini Apps — tiny helper (no dependencies). Include it on your mini app's page:
 *   <script src="https://hushavia.com/developers/sdk/hushavia-webapp.js"></script>
 *   HushaviaApp.ready(function (app) { app.user; app.theme; app.BackButton.show(); ... });
 * Inside the Hushavia app it hands you the app's bridge (window.Hushavia). Opened in a normal
 * browser, it gives the same shape with what a browser can do (the signed data from the address,
 * close → window.close, invoices → the checkout page), so one page works in both places.
 * Always check app.initData on YOUR server (see "Mini Apps" in the docs) before trusting the user.
 */
(function () {
  'use strict';
  var waiting = [];
  var done = null;

  function fromAddress() {
    var hash = (location.hash || '').slice(1);
    var initData = '';
    try { initData = new URLSearchParams(hash).get('hushaviaData') || ''; } catch (e) { initData = ''; }
    var user = {};
    try { user = JSON.parse(new URLSearchParams(initData).get('user') || '{}'); } catch (e) { user = {}; }
    var dark = !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
    var noop = function () {};
    var handlers = {};
    var app = {
      version: '2-browser', platform: 'web', initData: initData, user: user,
      colorScheme: dark ? 'dark' : 'light',
      theme: dark
        ? { bg: '#14151f', secondary_bg: '#1d1f2d', text: '#f2f3f8', hint: '#8a8fa8', link: '#8b7bff', button: '#6c4dff', button_text: '#ffffff' }
        : { bg: '#ffffff', secondary_bg: '#f2f2f7', text: '#1b1f33', hint: '#7a7f99', link: '#6c4dff', button: '#6c4dff', button_text: '#ffffff' },
      ready: noop,
      close: function () { window.close(); },
      sendData: noop,
      openLink: function (u) { window.open(String(u), '_blank', 'noopener'); },
      openInvoice: function (ref) {
        var id = String(ref).split('#pay=').pop();
        window.open('https://hushavia.com/developers/store/#pay=' + encodeURIComponent(id), '_blank', 'noopener');
      },
      haptic: noop,
      onEvent: function (n, cb) { (handlers[n] = handlers[n] || []).push(cb); },
      offEvent: function (n, cb) { handlers[n] = (handlers[n] || []).filter(function (f) { return f !== cb; }); },
      BackButton: { isVisible: false, show: noop, hide: noop, onClick: noop, offClick: noop },
    };
    return app;
  }

  function finish(app) {
    if (done) return;
    done = app;
    waiting.splice(0).forEach(function (cb) { try { cb(app); } catch (e) { setTimeout(function () { throw e; }); } });
  }

  window.HushaviaApp = {
    /** Calls back once with the app object (right away when it is already there). */
    ready: function (cb) { if (done) cb(done); else waiting.push(cb); },
    /** True inside the Hushavia app. */
    get inApp() { return !!window.Hushavia; },
  };

  if (window.Hushavia) finish(window.Hushavia);
  else {
    window.addEventListener('hushaviaready', function () { finish(window.Hushavia); });
    // the app adds its bridge when the page has loaded; in a browser it never comes
    var start = function () { setTimeout(function () { finish(window.Hushavia || fromAddress()); }, 600); };
    if (document.readyState === 'complete') start(); else window.addEventListener('load', start);
  }
})();
