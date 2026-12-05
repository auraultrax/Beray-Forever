const CACHE_NAME = 'libertag-v46';
// Kullanıcının seçtiği uygulama simgesi burada saklanır (sayfa yazar, service worker okur).
// activate sırasında silinmemesi için CACHE_NAME'den ayrıdır.
const PREFS_CACHE = 'libertag-prefs';
const LEGACY_PREFS_CACHE = 'forever-prefs';
const ICON_PREF_PATH = './__app-icon-preset';
const APP_SHELL = [
  './',
  './index.html',
  './manifest.json',
  './manifest-violet.json',
  './icons/libertag-violet.svg',
  './icons/libertag-violet-192.png'
];

self.addEventListener('push', event => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch (_) {
    data = { body: event.data ? event.data.text() : '' };
  }
  const title = data.title || 'LIBERTAG';
  const body = data.body || data.text || 'Yeni bildirim';
  const tag = data.tag || ('libertag-' + Date.now());
  const targetUrl = data.url || './';
  event.waitUntil((async () => {
    // Uygulama ekranda görünürken Web Push penceresi gösterme:
    // açık sekme uygulama içi bildirimi gösterecek; arka planda ise sistem bildirimi gösterilir.
    const openWindows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const appIsVisible = openWindows.some(client => client.visibilityState === 'visible');
    if (appIsVisible) return;

    await self.registration.showNotification(title, {
      body: String(body).slice(0, 240),
      icon: './icons/libertag-violet-192.png',
      badge: './icons/libertag-violet-192.png',
      tag,
      // Aynı bildirim tekrar ulaşırsa ikinci kez ses/titreşim üretmesin.
      renotify: false,
      requireInteraction: false,
      data: { targetUrl, roomId: data.roomId || null, postId: data.postId || null, notificationId: data.notificationId || null }
    });
  })());
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const data = event.notification?.data || {};
  const target = new URL(data.targetUrl || './', self.location.origin);
  if (data.roomId) target.searchParams.set('room', data.roomId);
  if (data.postId) target.searchParams.set('post', data.postId);
  event.waitUntil(clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    const existing = list.find(c => 'focus' in c);
    if (existing) {
      existing.focus();
      existing.postMessage({ type: 'AURA_NOTIFICATION_CLICK', roomId: data.roomId || null, postId: data.postId || null, notificationId: data.notificationId || null });
      return;
    }
    if (clients.openWindow) return clients.openWindow(target.href);
  }));
});

self.addEventListener('install', event => {
  event.waitUntil(caches.open(CACHE_NAME).then(cache => cache.addAll(APP_SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    // Önceki Forever cache adındaki kullanıcı simge tercihini kaybetme.
    try {
      const oldPrefs = await caches.open(LEGACY_PREFS_CACHE);
      const savedKeys = await oldPrefs.keys();
      if (savedKeys.length) {
        const nextPrefs = await caches.open(PREFS_CACHE);
        for (const request of savedKeys) {
          const response = await oldPrefs.match(request);
          if (response) await nextPrefs.put(request, response);
        }
      }
      await caches.delete(LEGACY_PREFS_CACHE);
    } catch (error) {
      console.warn('Eski simge tercihi taşınamadı:', error);
    }
    const keys = await caches.keys();
    await Promise.all(keys.filter(key => key !== CACHE_NAME && key !== PREFS_CACHE).map(key => caches.delete(key)));
    await self.clients.claim();
  })());
});

// Tek ve sabit bir manifest adresi (./manifest.json) kullanılır; içeriği kullanıcının seçtiği
// simgeye göre burada üretilir. Böylece kurulu uygulama (Android/Chrome) sayfa açılır açılmaz,
// giriş yapılmasını beklemeden doğru simgeli manifest'i görür ve simgesini kendiliğinden günceller.
async function serveAppManifest() {
  const scope = self.registration.scope;
  let preset = 'violet';
  try {
    const prefs = await caches.open(PREFS_CACHE);
    const saved = await prefs.match(new URL(ICON_PREF_PATH, scope).href);
    if (saved) preset = (await saved.text()).trim();
  } catch (_) {}
  if (!/^[a-z]{2,20}$/.test(preset)) preset = 'violet';
  const candidates = preset === 'violet' ? ['./manifest.json'] : [`./manifest-${preset}.json`, './manifest.json'];
  for (const file of candidates) {
    try {
      const res = await fetch(new URL(file, scope).href, { cache: 'no-store' });
      if (res && res.ok) {
        return new Response(await res.text(), {
          status: 200,
          headers: { 'Content-Type': 'application/manifest+json', 'Cache-Control': 'no-store' }
        });
      }
    } catch (_) {}
  }
  return (await caches.match('./manifest.json')) || Response.error();
}

self.addEventListener('fetch', event => {
  if (event.request.method !== 'GET') return;
  const url = new URL(event.request.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname === new URL('./manifest.json', self.registration.scope).pathname) {
    event.respondWith(serveAppManifest());
    return;
  }
  if (event.request.mode === 'navigate') {
    event.respondWith(fetch(event.request, { cache: 'no-store' }).then(response => {
      const copy = response.clone();
      caches.open(CACHE_NAME).then(c => c.put('./index.html', copy));
      return response;
    }).catch(() => caches.match('./index.html')));
    return;
  }
  event.respondWith(caches.match(event.request).then(cached => {
    const network = fetch(event.request, { cache: 'no-store' }).then(response => {
      if (response && response.ok) { const copy = response.clone(); caches.open(CACHE_NAME).then(c => c.put(event.request, copy)); }
      return response;
    }).catch(() => cached);
    return cached || network;
  }));
});
