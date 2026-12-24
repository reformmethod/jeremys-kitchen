// Opens fast and survives a wobbly signal. Records themselves are never cached: old numbers are worse than none.
const V = 'a33d0192f997', SHELL = ['/', '/app.js', '/backend.js', '/config.js', '/logo.png'];
addEventListener('install', e => e.waitUntil(caches.open(V).then(c => c.addAll(SHELL.map(u => new Request(u, { cache: 'reload' })))).then(() => skipWaiting())));
addEventListener('activate', e => e.waitUntil(caches.keys().then(k => Promise.all(k.filter(x => x !== V).map(x => caches.delete(x)))).then(() => clients.claim())));
addEventListener('fetch', e => {
  const u = new URL(e.request.url); if (e.request.method !== 'GET' || u.origin !== location.origin || !SHELL.includes(u.pathname)) return;
  // newest version if the signal answers within 4 seconds, otherwise the saved one
  const net = fetch(e.request).then(r => { if (!r.ok) throw Error('bad'); const c = r.clone(); e.waitUntil(caches.open(V).then(x => x.put(u.pathname, c))); return r });
  net.catch(() => {});
  const saved = () => caches.match(u.pathname);
  e.respondWith(Promise.race([net, new Promise((_, no) => setTimeout(no, 4000))]).catch(async () => (await saved()) || net));
});
addEventListener('push', e => { let d = {}; try { d = e.data.json() } catch {} e.waitUntil(registration.showNotification(d.title || 'Kitchen Playbook', { body: d.body || '', icon: '/icon-192.png', badge: '/badge.png' })) });
addEventListener('notificationclick', e => { e.notification.close(); e.waitUntil(clients.matchAll({ type: 'window' }).then(l => l[0] ? l[0].focus() : clients.openWindow('/'))) });
