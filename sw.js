/* Twilight Sword Champions service worker.
   VERSION tracks APP_VERSION + APP_BUILD in index.html — bump together. */
const VERSION = 'v2026.12.12-rolls-feed';
const CACHE = 'ts-champions-' + VERSION;
const PRECACHE = [
  './',
  './index.html',
  './manifest.webmanifest',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './icons/icon-maskable-512.png',
  './icons/apple-touch-icon.png'
];

self.addEventListener('install', e => {
  // No skipWaiting here: updates wait until the user taps Reload in the
  // in-app prompt (first install activates immediately, nothing to replace).
  e.waitUntil(caches.open(CACHE).then(c =>
    c.addAll(PRECACHE.map(u => new Request(u, { cache: 'reload' })))));
});

self.addEventListener('activate', e => {
  e.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k)));
    await self.clients.claim();
  })());
});

self.addEventListener('message', e => {
  if (e.data && e.data.type === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return; // CDN/Supabase: network, untouched

  const isPage = req.mode === 'navigate' || /\/(index\.html)?$/.test(url.pathname);
  if (isPage) {
    // Network-first: fresh HTML (and its new CSP hash) whenever online,
    // cached copy offline. Query strings (?v=...) don't fork the cache.
    e.respondWith((async () => {
      try {
        const fresh = await fetch(req);
        if (fresh && fresh.ok) {
          const c = await caches.open(CACHE);
          c.put('./index.html', fresh.clone());
        }
        return fresh;
      } catch (err) {
        const hit = await caches.match('./index.html', { ignoreSearch: true });
        if (hit) return hit;
        throw err;
      }
    })());
    return;
  }

  // Static same-origin (manifest, icons): cache-first, fill on miss.
  e.respondWith((async () => {
    const hit = await caches.match(req, { ignoreSearch: true });
    if (hit) return hit;
    const fresh = await fetch(req);
    if (fresh && fresh.ok) {
      const c = await caches.open(CACHE);
      c.put(req, fresh.clone());
    }
    return fresh;
  })());
});
