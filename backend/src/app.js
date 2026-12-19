'use strict';

const path = require('path');
const { readFile } = require('node:fs/promises');
const { cut } = require('./utils/text');
const express = require('express');
require('./services/notice.service'); // in-app notifications listen to support replies etc.
require('./services/business.service'); // business auto-replies listen to new messages
require('./services/businessbot.service');
require('./services/botextras.service'); // business bots get their owners' private messages
const config = require('./config');
const db = require('./db');
const { securityHeaders, cors, notFoundHandler, errorHandler } = require('./http/middleware');
const userRoutes = require('./http/routes.user');
const adminRoutes = require('./http/routes.admin');
const adminPath = require('./services/adminpath.service');

function createApp() {
  const app = express();
  // Exactly ONE proxy (nginx) is trusted. With `true` the address would be taken from the left end of
  // X-Forwarded-For — which the client writes itself — so anyone could fake their IP and walk around
  // every per-IP limit (login codes, admin login, blocked networks).
  app.set('trust proxy', config.trustProxy ? 1 : false);
  app.disable('x-powered-by');
  app.use(securityHeaders);
  app.use(cors);
  // card-payment webhooks are signed over the exact bytes: keep them
  app.use(express.json({ limit: '1mb', verify: (req, res, buf) => { if (req.originalUrl.startsWith('/pay/stripe/')) req.rawBody = buf.toString('utf8'); } }));

  // Digital Asset Links for the APK signed with the published release certificate.
  app.get('/.well-known/assetlinks.json', (_req, res) => {
    res.json([{
      relation: ['delegate_permission/common.handle_all_urls'],
      target: {
        namespace: 'android_app',
        package_name: 'com.hushavia.app',
        sha256_cert_fingerprints: ['08:F2:D9:24:99:08:4B:13:A9:93:20:FF:9F:DB:1E:80:30:15:10:BE:66:2A:96:FD:DB:97:47:B9:4B:1B:27:8E'],
      },
    }]);
  });

  app.get('/health', async (req, res) => {
    try {
      await db.query('SELECT 1');
      res.json({ ok: true });
    } catch (_) {
      res.status(503).json({ ok: false });
    }
  });

  // Hushavia Bot API: /api/bot/v1/<method>, token in "Authorization: Bearer <token>"
  app.all('/api/bot/v1/:method', express.urlencoded({ extended: false, limit: '1mb' }), require('./http/routes.botapi'));
  // Hushavia Bot API v2 (own naming, Hushavia events, signed hooks): /api/bots/v2/<method>, key in "X-Bot-Key"
  app.get('/api/bots/v2/file/:id', require('./http/routes.botv2').fileDownload);
  app.all('/api/bots/v2/:method', express.urlencoded({ extended: false, limit: '1mb' }), require('./http/routes.botv2'));

  // Hushavia Bot API — Classic: existing bot libraries work by pointing them at /api/classic
  const classicRoutes = require('./http/routes.botclassic');
  app.get(/^\/api\/classic\/file\/bot([^/]+)\/(.+)$/, classicRoutes.file);
  app.all(/^\/api\/classic\/bot([^/]+)\/([A-Za-z]+)$/, express.urlencoded({ extended: false, limit: '1mb' }), classicRoutes.method);

  // Payment pages for JazzCash / Easypaisa hosted checkout
  app.use('/pay', require('./http/routes.pay'));

  app.use('/api/admin', adminRoutes.router);
  // APKs for in-app updates: /download/hushavia-228.apk (a build's file never changes)
  app.use('/download', express.static(config.downloadDir, {
    index: false,
    dotfiles: 'deny',
    setHeaders: (res, file) => {
      if (file.endsWith('.apk')) {
        res.setHeader('Content-Type', 'application/vnd.android.package-archive');
        res.setHeader('Cache-Control', /^hushavia-\d+\.apk$/.test(path.basename(file)) ? 'public, max-age=31536000, immutable' : 'no-cache');
      } else {
        res.setHeader('Cache-Control', 'no-cache');
      }
    },
  }));
  app.use('/api', userRoutes.router);

  // pages always load fresh (their css / js links carry a ?v= version, so those can be cached)
  const noCacheHtml = (res, file) => {
    if (file.endsWith('.html')) res.setHeader('Cache-Control', 'no-cache');
  };

  // Bot API guide for developers at /developers
  app.use('/developers', (req, res, next) => {
    if (/^\/sdk\/(?:js|python)\/hushavia-0\.(?:2\.[01]|3\.[01]|4\.0|5\.0|6\.0)(?:\.tgz|-py3-none-any\.whl)$/.test(req.path)) req.url = "/sdk/archive/" + path.basename(req.path);
    res.setHeader('Content-Security-Policy', "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; frame-ancestors 'none'; base-uri 'none'");
    next();
  }, express.static(path.join(__dirname, '..', 'developers'), { setHeaders: noCacheHtml }));

  // Web / desktop app (installable PWA) at /web
  app.use('/previews', express.static(path.join(__dirname, '..', 'public-home', 'previews'), { index: false, maxAge: 0 }));
  app.use('/home-media', express.static(path.join(__dirname, '..', 'public-home', 'media')));
  const webDir = path.join(__dirname, '..', 'web-client');
  app.use(
    '/web',
    (req, res, next) => {
      res.setHeader(
        'Content-Security-Policy',
        "default-src 'self'; img-src 'self' data: blob: https:; media-src 'self' blob: https:; style-src 'self' 'unsafe-inline'; script-src 'self'; " +
          "connect-src 'self' ws: wss:; worker-src 'self'; manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'",
      );
      res.setHeader('Service-Worker-Allowed', '/web/');
      next();
    },
    express.static(webDir, { index: 'index.html', maxAge: config.isProd ? '10m' : 0, setHeaders: noCacheHtml }),
  );

  // Admin panel (static single-page app)
  // search engines: keep the admin panel and the API out of results
  app.get('/robots.txt', (req, res) => res.type('text/plain').send('User-agent: *\nDisallow: /admin\nDisallow: /api/\nDisallow: /download/\n'));
  app.use('/api/admin', (req, res, next) => {
    res.setHeader('X-Robots-Tag', 'noindex, nofollow');
    next();
  });
  // the panel lives at a private address on the live server (see adminpath.service); "/admin" elsewhere
  const adminDir = path.join(__dirname, '..', 'admin-panel');
  const adminPanel = express.Router();
  adminPanel.use(
    (req, res, next) => {
      res.setHeader('X-Robots-Tag', 'noindex, nofollow');
      res.setHeader('Referrer-Policy', 'no-referrer');
      res.setHeader(
        'Content-Security-Policy',
        "default-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; style-src 'self' 'unsafe-inline'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'",
      );
      next();
    },
    express.static(adminDir, { index: 'index.html', maxAge: config.isProd ? '1h' : 0, setHeaders: noCacheHtml }),
  );
  app.use((req, res, next) => {
    const base = adminPath.get();
    if (!base || (req.method !== 'GET' && req.method !== 'HEAD')) return next();
    if (req.path === base) return res.redirect(301, `${base}/`);
    if (!req.path.startsWith(`${base}/`)) return next();
    const saved = req.url;
    req.url = req.url.slice(base.length) || '/';
    return adminPanel(req, res, (err) => {
      req.url = saved;
      next(err);
    });
  });
  app.get('/', async (req, res, next) => {
    res.setHeader('Cache-Control', 'no-cache');
    res.setHeader('Content-Security-Policy', "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'");
    try {
      const page = await readFile(path.join(__dirname, '..', 'public-home', 'index.html'), 'utf8');
      let releaseInfo = '';
      let checksum = '';
      try {
        const manifest = JSON.parse(await readFile(path.join(config.downloadDir, 'latest.json'), 'utf8'));
        const bytes = manifest.files?.['hushavia.apk']?.size;
        const sha = manifest.files?.['hushavia.apk']?.sha256;
        if (Number.isSafeInteger(manifest.build) && manifest.build > 0 && Number.isSafeInteger(bytes) && bytes > 0) {
          releaseInfo = `Build ${manifest.build} · ${(bytes / 1000000).toFixed(1)} MB`;
          if (/^[a-f0-9]{64}$/.test(sha || '')) checksum = `<p class="apk-sum">SHA-256 of the recommended APK (build ${manifest.build}):<br><code>${sha}</code></p>`;
        }
      } catch (_) {
        // Downloads and instructions remain usable when release metadata is unavailable.
      }
      // the big hero button downloads the APK on Android phones; everyone else goes to the platform list
      const android = /Android/i.test(req.get('user-agent') || '');
      res.setHeader('Vary', 'User-Agent');
      let html = page
        .replace('<!-- android-release-info -->', releaseInfo)
        .replace('<!-- android-checksum -->', checksum)
        .replace('<!-- hero-download-href -->', android ? '/download/hushavia.apk' : '#downloads');
      if (!android) html = html.replace(/(<div class="actions"><a class="btn" href="#downloads">[\s\S]*?<\/svg>)Download for Android</, '$1Download Hushavia<');
      res.type('html').send(html);
    } catch (err) {
      next(err);
    }
  });
  // Public legal pages, e.g. https://chat.example.com/p/privacy (for Play Store / App Store listings)
  app.get('/p/:slug', async (req, res, next) => {
    try {
      // eslint-disable-next-line global-require
      const content = require('./services/content.service');
      const page = await content.get(req.params.slug);
      res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'");
      res.type('html').send(content.renderHtml(page));
    } catch (err) {
      next(err);
    }
  });

  // Shared links (they open the app):
  //   /@<username>  → public group / channel / bot (also /@<username>/<post>)
  //   /i/<code>     → invite to a private group / channel
  //   /call/<code>  → call me
  // Older forms keep working: /c/<username>, /join/<code>
  const esc = (t) => String(t).replace(/[&<>"']/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);
  const landing = (res, { emoji, title, text, deep }) => {
    res.setHeader('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:");
    res.type('html').send(`<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(title)} · Hushavia</title><meta property="og:title" content="${esc(title)}"><meta property="og:description" content="${esc(text)}">
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;font-family:system-ui,sans-serif;background:#0f1222;color:#fff;text-align:center}
.c{padding:32px 24px;max-width:380px}.e{font-size:54px}h1{margin:10px 0 6px;font-size:24px}a{display:inline-block;margin-top:22px;padding:14px 30px;border-radius:999px;color:#fff;text-decoration:none;font-weight:700;
background:linear-gradient(135deg,#ff7a59,#f0446e 55%,#8b5cf6)}p{color:#b8bdd6;line-height:1.5}small{display:block;margin-top:18px;color:#6d7393}</style></head>
<body><div class="c"><div class="e">${emoji}</div><h1>${esc(title)}</h1><p>${esc(text)}</p><a href="${esc(deep)}">Open in Hushavia</a>
<small>Don’t have Hushavia yet? Install the app, then open this link again.</small></div></body></html>`);
  };
  const clean = (v) => String(v).replace(/[^A-Za-z0-9_-]/g, '').slice(0, 64);
  app.get('/call/:code', (req, res) => {
    const code = clean(req.params.code);
    landing(res, { emoji: '📞', title: 'Hushavia call', text: 'Someone shared a call link with you. Open it in the Hushavia app to start the call.', deep: `hushavia://call/${code}` });
  });
  app.get(['/c/:username', '/c/:username/:post', '/@:username', '/@:username/:post'], async (req, res) => {
    const name = clean(req.params.username);
    let title = `@${name}`;
    let text = 'A public group or channel on Hushavia.';
    try {
      // eslint-disable-next-line global-require
      const db = require('./db');
      const c = await db.one(
        `SELECT title, type, description, (SELECT count(*) FROM chat_members m WHERE m.chat_id = c.id) AS n
         FROM chats c WHERE lower(username) = lower($1) AND is_public AND NOT is_suspended`,
        [name],
      );
      if (c) {
        title = c.title;
        text = `${c.n} ${c.type === 'channel' ? 'subscribers' : 'members'}${c.description ? ` · ${cut(c.description, 140)}` : ''}`;
      }
      if (!c) {
        const b = await db.one(
          `SELECT u.first_name, b.about FROM users u JOIN bots b ON b.user_id = u.id WHERE lower(u.username) = lower($1) AND b.status = 'active'`,
          [name],
        );
        if (b) {
          title = b.first_name;
          text = `Bot · ${cut(b.about || 'Open it in Hushavia to start.', 160)}`;
        }
      }
    } catch (_) {
      /* the page still works without the details */
    }
    const start = /^[A-Za-z0-9_-]{1,64}$/.test(String(req.query.start || '')) ? `?start=${req.query.start}` : '';
    landing(res, { emoji: '👥', title, text, deep: `hushavia://c/${name}${start}` });
  });
  app.get(['/join/:code', '/i/:code'], (req, res) => {
    const code = clean(req.params.code);
    landing(res, { emoji: '✉️', title: 'You’re invited', text: 'You have an invite to a private group or channel on Hushavia.', deep: `hushavia://join/${code}` });
  });

  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}

module.exports = { createApp };
