/* PlotPals Service Worker: lädt die App immer frisch, offline die letzte Version */
const CACHE='plotpals-v3';
const SHELL=['./','./index.html','./manifest.webmanifest','./icon-192.png','./fonts/inter-regular.woff','./fonts/inter-medium.woff','./fonts/inter-semibold.woff','./fonts/inter-bold.woff'];
self.addEventListener('install',e=>{e.waitUntil(caches.open(CACHE).then(c=>c.addAll(SHELL)).then(()=>self.skipWaiting()))});
self.addEventListener('activate',e=>{e.waitUntil(caches.keys().then(ks=>Promise.all(ks.filter(k=>k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim()))});
self.addEventListener('fetch',e=>{
  const u=new URL(e.request.url);
  if(e.request.method!=='GET'||u.origin!==location.origin||u.pathname.endsWith('/version.txt'))return; // Datenbank und Suche nie zwischenspeichern
  const net=e.request.mode==='navigate'?fetch(u.href,{cache:'no-cache',credentials:'same-origin'}):fetch(e.request);
  e.respondWith(net.then(r=>{const c=r.clone();caches.open(CACHE).then(x=>x.put(e.request,c));return r}).catch(()=>caches.match(e.request).then(r=>r||caches.match('./index.html'))));
});
