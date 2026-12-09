// 브리딩 스킬북 알림 일꾼: 폰·PC 마감 알림을 보여 주고, 누르면 그 마감의 로드맵을 연다
// 인터넷이 끊겼을 때 보여 줄 화면 (앱으로 열었을 때 빈 화면 대신)
const OFFLINE = 'offline.html';
self.addEventListener('install', e => {
  self.skipWaiting();
  e.waitUntil(caches.open('skillbook-offline-v1').then(c => c.add(OFFLINE)).catch(() => {}));
});
// 화면 이동만 지켜보고, 늘 인터넷에서 새로 받아 오다가 실패할 때만 안내 화면을 보여 줌 (저장해 둔 옛 화면을 쓰지 않음)
self.addEventListener('fetch', e => {
  if (e.request.mode !== 'navigate') return;
  e.respondWith(fetch(e.request).catch(() => caches.match(OFFLINE).then(r => r || Response.error())));
});
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { title: '브리딩 스킬북', body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || '브리딩 스킬북', {
    body: d.body || '', icon: 'app-icon-512.png', badge: 'app-icon-180.png', tag: d.tag || 'skillbook', data: { url: d.url || './#cal' }
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = new URL((e.notification.data && e.notification.data.url) || './#cal', self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    for (const c of list) if (c.url.startsWith(self.registration.scope) && 'focus' in c) { c.navigate(url); return c.focus(); }
    return self.clients.openWindow(url);
  }));
});
