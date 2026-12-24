// Keeps the whole app on the device. Change VERSION whenever any file changes.
const VERSION = 'blink-2';
const FILES = ['./', 'index.html', 'style.css', 'manifest.webmanifest', 'icons/192.png', 'icons/512.png',
  'js/app.js', 'js/codec.js', 'js/fountain.js', 'js/qr.js', 'js/sender.js', 'js/receiver.js', 'js/scan-worker.js', 'js/assemble-worker.js',
  'vendor/share.js', 'vendor/reader/index.js', 'vendor/reader/zxing_reader.wasm', 'vendor/writer/index.js', 'vendor/writer/zxing_writer.wasm'];

self.addEventListener('install', e => e.waitUntil(
  caches.open(VERSION).then(c => c.addAll(FILES.map(f => new Request(f, { cache: 'reload' }))))));
self.addEventListener('activate', e => e.waitUntil((async () => {
  for (const k of await caches.keys()) if (k.startsWith('blink-') && k !== VERSION) await caches.delete(k);
  await clients.claim();
})()));
self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET' || new URL(e.request.url).origin !== location.origin) return;
  e.respondWith(caches.open(VERSION).then(c => c.match(e.request, { ignoreSearch: true })).then(hit => hit || fetch(e.request)));
});
