/* Service worker: caches the app shell so the desktop app opens instantly (API calls always go to the network). */
const CACHE = 'hushavia-web-v14';
const SHELL = ['./', 'index.html', 'web.css', 'app.js', 'qr.js', 'icon.svg', 'manifest.webmanifest'];
const BASE = self.registration.scope;
const SHELL_URLS = new Set(SHELL.map((file) => new URL(file, BASE).href));
const ENTRY = new URL('index.html', BASE).href;

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => /^hushavia-web-v\d+$/.test(k) && k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', (e) => {
  const request = e.request;
  if (request.method !== 'GET' || !SHELL_URLS.has(request.url)) return;
  // Keep a failed response from replacing the last working shell. Do not
  // return HTML for a missing script, stylesheet or other asset.
  e.respondWith((async () => {
    try {
      const response = await fetch(request);
      if (response.ok && !response.redirected) {
        try {
          const cache = await caches.open(CACHE);
          await cache.put(request, response.clone());
        } catch (_) {} // A cache failure should not hide a valid network response.
      }
      return response;
    } catch (_) {
      try {
        const cache = await caches.open(CACHE);
        const cached = await cache.match(request);
        if (cached) return cached;
        if (request.mode === 'navigate') {
          const page = await cache.match(ENTRY);
          if (page) return page;
        }
      } catch (_) {}
      return Response.error();
    }
  })());
});
self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const chat = e.notification.data && e.notification.data.chat;
  e.waitUntil(self.clients.matchAll({ type: 'window' }).then((list) => {
    if (list[0]) {
      if (chat) list[0].postMessage({ type: 'open-chat', chat });
      return list[0].focus();
    }
    return self.clients.openWindow(chat ? `/web/#${chat}` : '/web/');
  }));
});
