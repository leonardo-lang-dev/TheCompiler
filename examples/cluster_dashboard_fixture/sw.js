// examples/cluster_dashboard_fixture/sw.js — a real two-strategy service
// worker, not an empty install-listener stub.
//
//   - App shell (/, /index.html, /styles.css, /app.js, /manifest.webmanifest,
//     /icon.svg): cache-first. These change rarely; serving from cache is
//     both faster and what makes the shell itself load instantly offline.
//   - /api/* : network-first, falling back to the cache on failure. Every
//     successful response is cached as it comes in, so the LAST time the
//     dashboard heard from the node is exactly what a client sees the next
//     time it can't reach the network — app.js's own `timestamp_ms`-based
//     staleness check (not this file) is what tells the user that data is
//     old, not a fake "still live" reading.
//
// CACHE_VERSION is the only thing that needs bumping when the shell's own
// files change — activate() removes every other cache this origin owns.
const CACHE_VERSION = "leo-dashboard-v1";

const APP_SHELL = [
  "/",
  "/index.html",
  "/styles.css",
  "/app.js",
  "/manifest.webmanifest",
  "/icon.svg",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_VERSION)
      .then((cache) => cache.addAll(APP_SHELL))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((names) => Promise.all(
        names.filter((n) => n !== CACHE_VERSION).map((n) => caches.delete(n))
      ))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  if (url.pathname.startsWith("/api/")) {
    event.respondWith(networkFirst(req));
    return;
  }

  event.respondWith(cacheFirst(req));
});

async function cacheFirst(req) {
  const cache = await caches.open(CACHE_VERSION);
  const cached = await cache.match(req);
  if (cached) return cached;

  try {
    const fresh = await fetch(req);
    if (fresh.ok) cache.put(req, fresh.clone());
    return fresh;
  } catch (err) {
    // Nothing cached and no network — let the browser show its own
    // offline error rather than fabricating a response.
    throw err;
  }
}

async function networkFirst(req) {
  const cache = await caches.open(CACHE_VERSION);
  try {
    const fresh = await fetch(req);
    if (fresh.ok) cache.put(req, fresh.clone());
    return fresh;
  } catch (err) {
    const cached = await cache.match(req);
    if (cached) return cached;
    throw err;
  }
}
