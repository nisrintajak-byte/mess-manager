/* Mess Manager service worker: shows phone notifications sent by the server even when the site
   is closed, and opens the app when one is tapped. Nothing is cached here. */
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

self.addEventListener('push', (event) => {
  let d = {};
  try {
    d = event.data ? event.data.json() : {};
  } catch {
    d = { body: event.data ? event.data.text() : '' };
  }
  event.waitUntil(
    self.registration.showNotification(d.title || 'Mess Manager', {
      body: d.body || '',
      tag: d.tag,
      dir: d.dir || 'auto',
      lang: d.lang || '',
      icon: self.registration.scope + 'icons/icon-192.png',
      data: { room_id: d.room_id || null },
      // New Need Request with the special alert on: stays on screen until tapped or swiped away,
      // and vibrates longer (browsers do not allow a custom sound here).
      // A new settlement also stays until the member opens it.
      requireInteraction: !!d.loud || !!d.sticky,
      renotify: !!d.loud && !!d.tag,
      vibrate: d.loud ? [600, 250, 600, 250, 1000] : undefined,
    }),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const scope = self.registration.scope;
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
      for (const c of list) if (c.url.startsWith(scope) && 'focus' in c) return c.focus();
      return self.clients.openWindow(scope);
    }),
  );
});

/* ---- Offline support (added by scripts/pwa/make-pwa.mjs) ----
   Caches the app itself so it opens without internet. Room data comes from Supabase and is
   kept offline by the app's own store and outbox, so Supabase requests are not touched here. */
const MM_CACHE = 'mm-pwa-7691109d8259';
const MM_BASE = '/mess-manager/app';
const MM_PRECACHE = [
  "/mess-manager/app/",
  "/mess-manager/app/_expo/static/js/web/index-06dcaf55afd6426499520c6990278405.js",
  "/mess-manager/app/favicon.ico",
  "/mess-manager/app/icons/apple-touch-icon.png",
  "/mess-manager/app/icons/icon-192.png",
  "/mess-manager/app/icons/icon-512.png",
  "/mess-manager/app/manifest.webmanifest"
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(MM_CACHE)
      .then((cache) => cache.addAll(MM_PRECACHE.map((u) => new Request(u, { cache: 'reload' }))))
      .catch(() => {}),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys.filter((k) => k.startsWith('mm-pwa-') && k !== MM_CACHE).map((k) => caches.delete(k)),
        ),
      ),
  );
});

function mmTimeout(ms) {
  return new Promise((_, reject) => setTimeout(() => reject(new Error('timeout')), ms));
}

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin || !url.pathname.startsWith(MM_BASE + '/')) return;
  if (url.pathname === MM_BASE + '/sw.js') return;

  // Pages: try the network first (fresh app after an update), fall back to the saved app.
  if (req.mode === 'navigate') {
    event.respondWith(
      Promise.race([fetch(req), mmTimeout(6000)])
        .then((res) => {
          if (res && res.ok) {
            const copy = res.clone();
            caches.open(MM_CACHE).then((c) => c.put(MM_BASE + '/', copy));
          }
          return res;
        })
        .catch(() =>
          caches
            .match(MM_BASE + '/')
            .then((hit) => hit || caches.match(MM_BASE + '/index.html'))
            .then(
              (hit) =>
                hit ||
                new Response('Mess Manager is offline. Connect to the internet and try again.', {
                  status: 503,
                  headers: { 'Content-Type': 'text/plain; charset=utf-8' },
                }),
            ),
        ),
    );
    return;
  }

  // App files (code, fonts, icons, sounds): file names change on every update, so cache-first is safe.
  event.respondWith(
    caches.match(req).then(
      (hit) =>
        hit ||
        fetch(req).then((res) => {
          if (res && res.ok && res.type === 'basic') {
            const copy = res.clone();
            caches.open(MM_CACHE).then((c) => c.put(req, copy));
          }
          return res;
        }),
    ),
  );
});
