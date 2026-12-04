"use strict";

const scope = self.registration.scope;
const cachePrefix = `my-workouts:${scope}:`;
const cacheName = `${cachePrefix}v5`;
const page = new URL("index.html", scope).href;
const assets = ["manifest.webmanifest", "icon-192.png", "icon-512.png"]
  .map(path => new URL(path, scope).href);

self.addEventListener("install", event => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    const files = [page, ...assets].map(url => new Request(url, { cache: "reload" }));
    await cache.addAll(files);
    await self.skipWaiting();
  })());
});

self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys
      .filter(key => key.startsWith(cachePrefix) && key !== cacheName)
      .map(key => caches.delete(key)));
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", event => {
  if (event.request.method !== "GET") return;
  const url = new URL(event.request.url);
  url.search = "";
  const isPage = event.request.mode === "navigate" && (url.href === scope || url.href === page);
  if (!isPage && !assets.includes(url.href)) return;

  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    try {
      const response = await fetch(event.request);
      if (response.ok) {
        try {
          await cache.put(isPage ? page : url.href, response.clone());
        } catch {
          // Хранилище может быть заполнено. Онлайн-страница остаётся доступной.
        }
      }
      return response;
    } catch (error) {
      const saved = await cache.match(isPage ? page : url.href);
      if (saved) return saved;
      throw error;
    }
  })());
});
