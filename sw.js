/* IRIS service worker — app shell only.
 * Bump C on every release. Supabase / API / cross-origin requests are never
 * intercepted or cached: data always comes from the server.
 */
const C = "iris-v17";
const SHELL = [
  "./",
  "./index.html",
  "./admin.html",
  "./config.js",
  "./vendor/supabase-js-2.119.2.min.js"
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

  const last = url.pathname.split("/").pop();

  // The manifest and icons decide whether Chrome can build a real WebAPK.
  // Leave them entirely to the network so the worker can never answer with a
  // stale or wrongly typed copy (which makes Android fall back to a shortcut).
  if (last === "manifest.webmanifest" || last === "sw.js" || /\.png$/i.test(last)) return;

  // The APK download and Digital Asset Links must always hit the network.
  if (url.pathname.startsWith("/download/") || /\.apk$/i.test(url.pathname)) return;
  if (url.pathname.startsWith("/.well-known/")) return;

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
