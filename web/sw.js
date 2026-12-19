const CACHE = 'camboard-v36';
const ASSETS = [
  '/',
  '/index.html',
  '/web/styles.css?v=0.4.18',
  '/web/js/main.js?v=0.4.18',
  '/web/js/geometry.js?v=0.4.18',
  '/web/js/detector.js?v=0.4.18',
  '/web/js/tracker.js?v=0.4.18',
  '/web/js/ai.js?v=0.4.18',
  '/web/js/calibration.js?v=0.4.18',
  '/web/js/control.js?v=0.4.18',
  '/web/js/gestures.js?v=0.4.18',
  '/web/js/recorder.js?v=0.4.18',
  '/web/js/ui.js?v=0.4.18',
  '/web/js/config.js?v=0.4.18',
  '/web/js/hand_tracker.js?v=0.4.18',
  '/web/js/gesture_detector.js?v=0.4.18',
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
  if (new URL(request.url).pathname.startsWith('/web/api/')) return;
  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request).then((response) => {
        const copy = response.clone();
        caches.open(CACHE).then((cache) => cache.put('/index.html', copy)).catch(() => {});
        return response;
      }).catch(() => caches.match('/index.html')),
    );
    return;
  }
  event.respondWith(
    caches.match(request).then((cached) => cached || fetch(request).then((response) => {
      const copy = response.clone();
      caches.open(CACHE).then((cache) => cache.put(request, copy)).catch(() => {});
      return response;
    }).catch(() => caches.match('/index.html'))),
  );
});
