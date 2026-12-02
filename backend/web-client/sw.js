/* Service worker: caches the app shell so the desktop app opens instantly (API calls always go to the network). */
const CACHE = 'hushavia-web-v12';
const SHELL = ['./', 'index.html', 'web.css', 'app.js', 'qr.js', 'icon.svg', 'manifest.webmanifest'];

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || !url.pathname.startsWith('/web/')) return;
  // network first, fall back to the cached shell when offline
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        const copy = res.clone();
        caches.open(CACHE).then((c) => c.put(e.request, copy)).catch(() => {});
        return res;
      })
      .catch(() => caches.match(e.request).then((r) => r || caches.match('index.html'))),
  );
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
