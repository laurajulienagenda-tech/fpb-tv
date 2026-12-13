/* Site TV France Pare-Brise – service worker V47.45
   Garde en cache l'écran, les réglages et les médias déjà affichés : si le PC serveur s'éteint ou redémarre,
   la TV continue de diffuser. Actif uniquement en contexte sécurisé (127.0.0.1/localhost, ou navigateur lancé par
   « Lancer navigateur TV.bat » qui autorise l'adresse). Désactivation de secours : ouvrir l'adresse avec ?nosw=1 */
const VER = 'V47.45';
const SHELL = 'fpb-shell-' + VER, API = 'fpb-api-' + VER, MEDIA = 'fpb-media-v1';
const MAX_MEDIA_BYTES = 80 * 1024 * 1024, MAX_MEDIA_ENTRIES = 150;
const filling = new Set();

self.addEventListener('install', e => {
  e.waitUntil(caches.open(SHELL).then(c => c.add('/offline.html')).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith('fpb-') && k !== SHELL && k !== API && k !== MEDIA).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});

/* Clé de cache : sans paramètres d'anti-cache (t, cache) pour ne pas multiplier les entrées */
function keyFor(url, noQuery) {
  const u = new URL(url);
  if (noQuery) u.search = '';
  else { u.searchParams.delete('t'); u.searchParams.delete('cache'); }
  return u.pathname + u.search;
}
function withTimeout(p, ms) { return Promise.race([p, new Promise((_, rej) => setTimeout(() => rej(new Error('timeout')), ms))]); }

/* Réglages / listes : réseau d'abord ; le cache ne sert que si le serveur est injoignable (jamais en cas de simple lenteur) */
async function netFirst(req) {
  const c = await caches.open(API), key = keyFor(req.url);
  try {
    const r = await fetch(req);
    if (r && r.ok) c.put(key, r.clone());
    return r;
  } catch (err) {
    const m = await c.match(key);
    if (m) return m;
    throw err;
  }
}
/* Pages : réseau d'abord (6 s), sinon dernière version connue, sinon page « Reconnexion… » */
async function shell(req) {
  const c = await caches.open(SHELL), key = keyFor(req.url, true);
  try {
    const r = await withTimeout(fetch(req), 6000);
    if (r && r.ok) c.put(key, r.clone());
    return r;
  } catch (err) {
    const m = await c.match(key);
    if (m) return m;
    if (req.mode === 'navigate') { const o = await c.match('/offline.html'); if (o) return o; }
    throw err;
  }
}
/* Médias : copie locale servie tout de suite, mise à jour en arrière-plan ; lectures partielles (vidéos) servies depuis la copie si le serveur ne répond plus */
async function trim(c) {
  const ks = await c.keys();
  if (ks.length > MAX_MEDIA_ENTRIES) for (const k of ks.slice(0, ks.length - MAX_MEDIA_ENTRIES + 20)) await c.delete(k);
}
function okSize(r) { const n = parseInt(r.headers.get('content-length') || '0', 10); return n > 0 && n <= MAX_MEDIA_BYTES; }
async function sliceRange(resp, range) {
  const m = /bytes=(\d*)-(\d*)/.exec(range || '');
  const b = await resp.clone().blob(), size = b.size;
  let s = 0, e = size - 1;
  if (m) {
    if (m[1] === '' && m[2] !== '') s = Math.max(0, size - parseInt(m[2], 10));
    else { s = parseInt(m[1] || '0', 10); if (m[2] !== '') e = Math.min(size - 1, parseInt(m[2], 10)); }
  }
  if (s >= size) return new Response('', { status: 416, headers: { 'Content-Range': 'bytes */' + size } });
  return new Response(b.slice(s, e + 1), { status: 206, headers: { 'Content-Type': resp.headers.get('content-type') || 'application/octet-stream', 'Content-Range': 'bytes ' + s + '-' + e + '/' + size, 'Content-Length': String(e - s + 1) } });
}
async function fillFull(c, key, url) {
  if (filling.has(key)) return; filling.add(key);
  try { const r = await fetch(url); if (r && r.status === 200 && okSize(r)) { await c.put(key, r); trim(c); } }
  catch (_) {} finally { filling.delete(key); }
}
async function media(req) {
  const c = await caches.open(MEDIA), key = keyFor(req.url, true), range = req.headers.get('range');
  const cached = await c.match(key);
  if (!range) {
    const net = fetch(req).then(r => {
      if (r && r.status === 200 && okSize(r)) {
        const same = cached && r.headers.get('etag') && r.headers.get('etag') === cached.headers.get('etag');
        if (!same) c.put(key, r.clone()).then(() => trim(c));
      }
      return r;
    });
    if (cached) { net.catch(() => {}); return cached; }
    return net;
  }
  try {
    const r = await fetch(req);
    if (!cached && r && r.status === 206) fillFull(c, key, req.url);
    return r;
  } catch (err) {
    if (cached) return sliceRange(cached, range);
    throw err;
  }
}

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const u = new URL(req.url);
  if (u.origin !== location.origin) return;
  const p = u.pathname;
  if (p === '/api/state' || p === '/api/files' || p === '/api/folders' || p === '/api/rss') { e.respondWith(netFirst(req)); return; }
  if (p.startsWith('/api/')) return;   /* ping, journal, sauvegardes, adresse... : toujours directs */
  if (p.startsWith('/images/')) { e.respondWith(media(req)); return; }
  if (req.mode === 'navigate' || /\.(html|js|css|png|ico|svg|webmanifest)$/i.test(p) || p === '/') e.respondWith(shell(req));
});
