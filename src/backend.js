/* Talks to Supabase with plain fetch. Gives the app the small document store it was written for:
   db.doc(path), db.collection(name), live updates by asking "what changed?" every few seconds. */
(() => {
const C = window.JK_CONFIG || {}, ready = !!(C.url && C.key), KEY = 'jk_sess', DATED = { days: 1, logs: 1, weeks: 7, rota: 7, months: 31 };
const store = { get() { try { return JSON.parse(localStorage.getItem(KEY)) } catch { return null } }, set(v) { try { v ? localStorage.setItem(KEY, JSON.stringify(v)) : localStorage.removeItem(KEY) } catch {} } };
let base = store.get(), up = null, meBase = null, meUp = null, cache = {}, maxRev = 0, loaded = false, from = '', subs = new Set(), fails = 0;
const S = () => up || base;
const londonParts = (ms = Date.now()) => Object.fromEntries(new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/London', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', hourCycle: 'h23' }).formatToParts(new Date(ms)).filter(x => x.type !== 'literal').map(x => [x.type, x.value]));
const londonDate = (ms = Date.now()) => { const p = londonParts(ms); return p.year + '-' + p.month + '-' + p.day };
const addDays = (s, n) => { const [y, m, d] = s.split('-').map(Number), t = new Date(Date.UTC(y, m - 1, d + n)); return t.toISOString().slice(0, 10) };
const kitchenToday = () => { const p = londonParts(); return +p.hour < 4 ? addDays(p.year + '-' + p.month + '-' + p.day, -1) : p.year + '-' + p.month + '-' + p.day };
const iso = d => londonDate(d instanceof Date ? d.getTime() : Date.now()), ago = n => addDays(kitchenToday(), -n);
const fail = (m, code, status) => Object.assign(Error(m), { code, status });
async function http(path, { method = 'POST', body, token } = {}) {
  const c = new AbortController(), t = setTimeout(() => c.abort(), 15000); let r;
  try { r = await fetch(C.url + path, { method, signal: c.signal, headers: { apikey: C.key, 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) }, body: body === undefined ? undefined : JSON.stringify(body) }) }
  catch { throw fail('No signal', 'offline') } finally { clearTimeout(t) }
  if (r.status >= 502) throw fail('The server is having a moment', 'offline', r.status);
  const j = await r.json().catch(() => null); if (!r.ok) throw fail(j?.message || j?.error_description || j?.msg || j?.error || 'Error ' + r.status, j?.code || j?.error_code, r.status); return j;
}
const pack = j => ({ a: j.access_token, r: j.refresh_token, x: Date.now() + (j.expires_in - 60) * 1000 });
let refreshing = null;
async function refreshNow() {
  const s = S(); if (!s) throw fail('Logged out', 'auth');
  const isUp = s === up;
  if (!isUp) { const l = store.get(); if (l && l.r !== s.r && Date.now() < l.x) { base = l; return } if (l) base = l }
  const cur = S(); if (!cur) throw fail('Logged out', 'auth'); if (Date.now() < cur.x) return;
  try { const n = pack(await http('/auth/v1/token?grant_type=refresh_token', { body: { refresh_token: cur.r } })); if (isUp) up = n; else store.set(base = n) }
  catch (e) { if (e.status >= 400 && e.status < 500 && e.status !== 429) { if (isUp) { up = meUp = null; JK.onup() } else { base = meBase = null; store.set(null); JK.onout() } throw fail('Logged out', 'auth') } throw e }
}
async function token() {
  const s = S(); if (!s) throw fail('Logged out', 'auth'); if (Date.now() < s.x) return s.a;
  const run = async () => { if (!up) { const l = store.get(); if (l) base = l } await refreshNow() };
  if (navigator.locks?.request) await navigator.locks.request('jk_refresh', run);
  else { refreshing ??= run().finally(() => refreshing = null); await refreshing }
  return S().a;
}
const rpc = async (f, a = {}) => http('/rest/v1/rpc/' + f, { body: a, token: await token() });
const put = (col, id, data, rev) => { const m = cache[col] ??= new Map(), o = m.get(id); if (o && o.rev >= rev) return false; m.set(id, { data, rev }); return true };
const take = rows => rows.map(r => put(...r)).some(Boolean), fire = () => subs.forEach(f => f());
let pulling = null, gen = 0;
function pull() { return pulling ??= (async () => { const g = gen; try { from ||= ago(40); const j = await rpc('pull', { p_after: maxRev, p_from: from }); if (g !== gen) return; maxRev = Math.max(maxRev, j.rev); const ch = take(j.rows) || !loaded; loaded = true; if (fails) { fails = 0; JK.onnet(true) } if (ch) fire() }
  catch (e) { if (e.code === '42501' || e.status === 401) { JK.onout(); return } if (e.code !== 'auth' && ++fails === 2) JK.onnet(false); throw e } })().finally(() => pulling = null) }
async function fresh() { gen++; if (pulling) await pulling.catch(() => {}); cache = {}; maxRev = 0; loaded = false; from = ''; await pull(); fire() }
/* older records, fetched only when a manager looks that far back */
async function ensure(f) { from ||= ago(40); if (f >= from || !JK.mgr()) return; const g = gen; const rows = await rpc('older', { p_from: f < '2020-01-01' ? '2020-01-01' : f, p_to: from }); if (g !== gen) return; if (f < from) from = f; if (take(rows)) fire() }
async function span(f, t) { if (!JK.mgr()) return; const rows = await rpc('older', { p_from: f < '2020-01-01' ? '2020-01-01' : f, p_to: t }); if (take(rows)) fire(); return rows }
const snap = (id, e) => ({ id, exists: !!e, data: () => e && e.data, metadata: { fromCache: !loaded } });
function query(col, w = [], o = null, n = 10000) {
  const run = () => { let a = [...(cache[col] || new Map())].filter(([, e]) => w.every(([f, p, v]) => { const x = e.data[f]; return p === '>=' ? x >= v : p === '<=' ? x <= v : x === v }));
    if (o) a.sort((x, y) => { const p = x[1].data[o[0]], q = y[1].data[o[0]]; return (p > q ? 1 : p < q ? -1 : 0) * (o[1] === 'desc' ? -1 : 1) }); return a.slice(0, n) };
  const need = () => { if (!DATED[col]) return; const lo = w.find(x => x[1] === '>='); return ensure(lo ? (lo[2].length === 7 ? lo[2] + '-01' : lo[2]) : ago(n * DATED[col])) };
  const out = (a, ok = true) => ({ docs: a.map(([id, e]) => snap(id, e)), metadata: { fromCache: !loaded || !ok } });
  return { where: (f, p, v) => query(col, [...w, [f, p, v]], o, n), orderBy: (f, d) => query(col, w, [f, d], n), limit: k => query(col, w, o, k), async get() { await need(); return out(run()) }, onSnapshot: f => listen(run, (a, ok) => f(out(a, ok)), a => a.map(([id, e]) => id + e.rev).join(), DATED[col] && need) }
}
function listen(run, f, sig, need) { let last = null, ok = !need, busy = false; const g = () => { if (!loaded) return; const a = run(), s = sig(a) + ok; if (s !== last) { last = s; f(a, ok) } if (!ok) get() };
  const get = async () => { if (busy) return; busy = true; try { await need(); ok = true } catch { await new Promise(r => setTimeout(r, 4000)) } busy = false; if (subs.has(g)) g() };
  subs.add(g); setTimeout(g); return () => subs.delete(g) }
const doc = path => { const [col, id] = path.split('/'), e = () => cache[col]?.get(id); return {
  async get() { if (DATED[col]) await ensure(id.length === 7 ? id + '-01' : id); return snap(id, e()) }, onSnapshot: f => listen(e, x => f(snap(id, x)), x => String(x?.rev || 0)) } };
const locked = (c, i) => (c === 'plan' && (i === 'lists' || i === 'shifts')) || c === 'allergens';
const db = { doc, collection: c => query(c), span, async put(path, patch) { const [c, i] = path.split('/'), rev = locked(c, i) ? cache[c]?.get(i)?.rev : null, j = await rpc('doc_put', { p_col: c, p_id: i, p_patch: patch, ...(rev != null ? { p_rev: rev } : {}), ...(JK.pin ? { p_pin: JK.pin } : {}) }); if (put(c, i, j.data, j.rev)) fire() } };
const downloads = { async save({ filename, data }) { const u = URL.createObjectURL(data instanceof Blob ? data : new Blob([data])), a = document.createElement('a'); a.href = u; a.download = filename; document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(u), 30000) } };
window.claude = { use: async n => n === 'db' ? (JK.me ? db : null) : n === 'downloads' ? downloads : null };
const b64 = s => Uint8Array.from(atob((s + '==='.slice((s.length + 3) % 4)).replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));

const JK = window.JK = {
  ready, pin: '', pins: [], onnet() {}, onout() {}, onup() {}, async recheck() { const m = await rpc('me'); if (!m) return JK.onout(); if (up) meUp = m; else meBase = m }, get me() { return meUp || meBase }, get base() { return meBase }, get up() { return !!up }, mgr: () => !!(meUp || meBase)?.mgr,
  async pinWho() { JK.pins = await rpc('pin_who') || []; return JK.pins },
  async pinCheck(id, pin) { await rpc('pin_check', { p_team_id: id, p_pin: pin }); JK.pin = pin },
  async pinSet(id, pin) { await rpc('pin_set', { p_team_id: id, p_pin: pin }); await JK.pinWho() },
  async pinClear(id) { await rpc('pin_clear', { p_team_id: id }); await JK.pinWho() },
  async start() { if (!ready || !base) return null; meBase = await rpc('me'); if (!meBase) { await JK.out(); throw fail('That login isn\'t on the team any more.', 'auth') } if (!meBase.must_change) await fresh(); return meBase },
  async login(email, password, elevate) { let s; try { s = pack(await http('/auth/v1/token?grant_type=password', { body: { email: email.trim(), password } })) } catch (e) { throw e.status === 400 ? fail('Wrong email or password.') : e.status === 429 ? fail('Too many goes. Give it a minute.') : e }
    if (!elevate) { store.set(base = s); return JK.start() }
    const m = await http('/rest/v1/rpc/me', { body: {}, token: s.a }); if (!m?.mgr) { await http('/auth/v1/logout?scope=local', { token: s.a }).catch(() => {}); throw fail('That login isn\'t management.') } if (m.must_change) { await http('/auth/v1/logout?scope=local', { token: s.a }).catch(() => {}); throw fail('Log in on your own phone first and set your password.') } up = s; meUp = m; await fresh(); return m },
  async drop() { if (!up) return; const t = up.a; up = meUp = null; JK.pin = ''; http('/auth/v1/logout?scope=local', { token: t }).catch(() => {}); await fresh().catch(() => {}) },
  async out() { const t = base?.a; base = up = meBase = meUp = null; JK.pin = ''; JK.pins = []; store.set(null); cache = {}; loaded = false; if (t) await http('/auth/v1/logout?scope=local', { token: t }).catch(() => {}) },
  async fn(action, a = {}) { return http('/functions/v1/kitchen', { body: { action, ...a }, token: await token() }) },
  async password(p, email) { await JK.fn('password', { password: p }); const s = pack(await http('/auth/v1/token?grant_type=password', { body: { email, password: p } })); if (up) up = s; else store.set(base = s); if (!up) await JK.start() },
  email() { try { return JSON.parse(atob(S().a.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))).email } catch { return '' } },
  pull, canPush: () => 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window,
  async pushOn() { if (await Notification.requestPermission() !== 'granted') throw fail('Your phone said no. Allow notifications for this app in its settings.'); const r = await navigator.serviceWorker.ready, { key } = await JK.fn('key'), s = (await r.pushManager.getSubscription()) || await r.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64(key) }), j = s.toJSON(); await rpc('push_on', { p_endpoint: j.endpoint, p_p256dh: j.keys.p256dh, p_auth: j.keys.auth }) },
  async pushIs() { if (!JK.canPush() || Notification.permission !== 'granted') return false; const r = await navigator.serviceWorker.getRegistration(); return !!(await r?.pushManager.getSubscription()) },
  async pushOff() { const r = await navigator.serviceWorker.getRegistration(), s = await r?.pushManager.getSubscription(); if (s) { await rpc('push_off', { p_endpoint: s.endpoint }).catch(() => {}); await s.unsubscribe() } }
};
setInterval(() => { if (loaded && !document.hidden) pull().catch(() => {}) }, 5000);
document.addEventListener('visibilitychange', () => { if (loaded && !document.hidden) pull().catch(() => {}) });
addEventListener('online', () => { if (loaded) pull().catch(() => {}) });
if ('serviceWorker' in navigator && location.protocol === 'https:') navigator.serviceWorker.register('/sw.js').catch(() => {});
})();
