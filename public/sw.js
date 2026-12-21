// Opens fast and survives a wobbly signal. Records themselves are never cached: old numbers are worse than none.
const V = 'cc7cec8e4635', SHELL = ['/', '/app.js', '/backend.js', '/config.js', '/logo.png'];
addEventListener('install', e => e.waitUntil(caches.open(V).then(c => c.addAll(SHELL.map(u => new Request(u, { cache: 'reload' })))).then(() => skipWaiting())));
addEventListener('activate', e => e.waitUntil(caches.keys().then(k => Promise.all(k.filter(x => x !== V).map(x => caches.delete(x)))).then(() => clients.claim())));
addEventListener('fetch', e => {
  const u = new URL(e.request.url); if (e.request.method !== 'GET' || u.origin !== location.origin || !SHELL.includes(u.pathname)) return;
  e.respondWith(fetch(e.request).then(r => { if (r.ok) { const c = r.clone(); e.waitUntil(caches.open(V).then(x => x.put(u.pathname, c))) } return r }).catch(async () => (await caches.match(u.pathname)) || Response.error()));
});
addEventListener('push', e => { let d = {}; try { d = e.data.json() } catch {} e.waitUntil(registration.showNotification(d.title || 'Kitchen Playbook', { body: d.body || '', icon: '/icon-192.png', badge: '/badge.png' })) });
addEventListener('notificationclick', e => { e.notification.close(); e.waitUntil(clients.matchAll({ type: 'window' }).then(l => l[0] ? l[0].focus() : clients.openWindow('/'))) });
