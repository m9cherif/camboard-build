const CACHE = 'camboard-v3';
const ASSETS = [
  '/',
  '/index.html',
  '/web/styles.css',
  '/web/js/main.js',
  '/web/js/geometry.js',
  '/web/js/detector.js',
  '/web/js/tracker.js',
  '/web/js/ai.js',
  '/web/js/calibration.js',
  '/web/js/control.js',
  '/web/js/gestures.js',
  '/web/js/recorder.js',
  '/web/js/ui.js',
  '/web/js/config.js',
  '/web/manifest.webmanifest',
  '/assets/icon.svg',
];
self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(ASSETS)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (event) => {
  event.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET' || new URL(request.url).origin !== location.origin) return;
  event.respondWith(
    caches.match(request).then((cached) => cached || fetch(request).then((response) => {
      const copy = response.clone();
      caches.open(CACHE).then((cache) => cache.put(request, copy)).catch(() => {});
      return response;
    }).catch(() => caches.match('/index.html'))),
  );
});
