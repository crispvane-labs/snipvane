// Change the number with every release. Browsers that have the app keep using the old files otherwise.
const CACHE_NAME = "txp-pwa-shell-v2";

const APP_SHELL = [
  "./",
  "./index.html",
  "./manifest.webmanifest",
  "./styles.css",
  "./icons/icon.svg",
  "./src/app.js",
  "./src/oauth-pkce.js",
  "./src/crypto.js",
  "./src/storage.js",
  "./src/engine-adapter.js",
  "./src/drive-sync.js",
  "./wasm/text_expander_wasm.js",
  "./wasm/text_expander_wasm_bg.wasm",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) =>
        Promise.all(
          APP_SHELL.map((asset) =>
            cache.add(asset).catch(() => {
              // Ignore optional pre-cache misses during local dev.
            }),
          ),
        ),
      )
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => key !== CACHE_NAME)
            .map((staleKey) => caches.delete(staleKey)),
        ),
      )
      .then(() => self.clients.claim()),
  );
});

self.addEventListener("fetch", (event) => {
  if (event.request.method !== "GET") {
    return;
  }

  const url = new URL(event.request.url);

  // Never intercept or cache OAuth tokens, Google Drive API responses, or cross-origin requests.
  if (url.origin !== self.location.origin) {
    return;
  }

  // Never cache OAuth callback URLs carrying temporary authorization codes or state.
  if (
    url.searchParams.has("code") ||
    url.searchParams.has("state") ||
    url.searchParams.has("error")
  ) {
    return;
  }

  event.respondWith(
    caches.match(event.request).then((cached) => {
      const networkFetch = fetch(event.request)
        .then((response) => {
          if (response && response.ok && response.type === "basic") {
            const copy = response.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(event.request, copy));
          }
          return response;
        })
        .catch(() => cached || Response.error());

      return cached || networkFetch;
    }),
  );
});
