/* ---- Offline support (added by scripts/pwa/make-pwa.mjs) ----
   Caches the app itself so it opens without internet. Room data comes from Supabase and is
   kept offline by the app's own store and outbox, so Supabase requests are not touched here. */
const MM_CACHE = 'mm-pwa-__VERSION__';
const MM_BASE = '__BASE__';
const MM_PRECACHE = /* list */ [];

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
