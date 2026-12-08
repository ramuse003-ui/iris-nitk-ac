/* IRIS service worker — app shell only.
 * Bump C on every release. Supabase / API / cross-origin requests are never
 * intercepted or cached: data always comes from the server.
 */
const C = "iris-v13";
const SHELL = [
  "./",
  "./index.html",
  "./admin.html",
  "./config.js",
  "./vendor/supabase-js-2.119.2.min.js",
  "./manifest.webmanifest",
  "./icon-192.png",
  "./icon-512.png",
  "./icon-maskable-512.png"
];

self.addEventListener("install", e => {
  e.waitUntil(
    caches.open(C)
      .then(c => Promise.all(SHELL.map(u => c.add(u).catch(() => {}))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", e => {
  e.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(k => k !== C).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method !== "GET") return;

  let url;
  try { url = new URL(req.url); } catch (err) { return; }

  // Never cache API traffic (Supabase auth, REST, storage, functions).
  if (url.origin !== self.location.origin) return;

  // Navigations: network first so a deploy is picked up, cache when offline.
  if (req.mode === "navigate") {
    e.respondWith(
      fetch(req)
        .then(res => {
          const copy = res.clone();
          caches.open(C).then(c => c.put(req, copy)).catch(() => {});
          return res;
        })
        .catch(() => caches.match(req).then(r =>
          r || caches.match(url.pathname.endsWith("admin.html") ? "./admin.html" : "./index.html")
        ))
    );
    return;
  }

  // The manifest decides whether Chrome offers a real install, so it must never
  // be served stale; same for the worker itself.
  const last = url.pathname.split("/").pop();
  if (last === "manifest.webmanifest" || last === "sw.js") {
    e.respondWith(
      fetch(req)
        .then(res => {
          const copy = res.clone();
          caches.open(C).then(c => c.put(req, copy)).catch(() => {});
          return res;
        })
        .catch(() => caches.match(req))
    );
    return;
  }

  // Static shell assets: cache first, then network.
  e.respondWith(
    caches.match(req).then(r =>
      r || fetch(req).then(res => {
        const copy = res.clone();
        caches.open(C).then(c => c.put(req, copy)).catch(() => {});
        return res;
      }).catch(() => caches.match(url.pathname.endsWith("admin.html") ? "./admin.html" : "./index.html"))
    )
  );
});
