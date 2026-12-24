// Logins and phone alerts. Pure logic: index.ts supplies the real database, auth and push.
const say = (s, m) => { const e = new Error(m); e.status = s; throw e };
const temp = () => { const a = 'abcdefghjkmnpqrstuvwxyz23456789', b = crypto.getRandomValues(new Uint8Array(12)); return [...b].map((x, i) => (i && i % 4 === 0 ? '-' : '') + a[x % a.length]).join('') };
const mail = e => { e = String(e || '').trim().toLowerCase(); if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e) || e.length > 200) say(400, 'That email doesn\'t look right.'); return e };
const day = s => new Date(s + 'T12:00:00Z').toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' });
const ok = r => { if (r.error) say(500, r.error.message || 'Database error'); return r.data };

export async function handle(b, { uid, me, db, auth, push }) {
  // changing your own password is the one thing you can do before you've changed it
  if (b.action === 'password') {
    if (!me) say(403, 'Not a member.');
    if (me.kind === 'kitchen') say(403, 'The kitchen computer password is changed by management.');
    const p = String(b.password || ''); if (p.length < 8 || p.length > 72) say(400, 'At least 8 characters, chef.');
    const r = await auth.updateUserById(uid, { password: p }); if (r.error) say(400, r.error.message);
    ok(await db.from('members').update({ must_change: false }).eq('user_id', uid)); return { ok: true };
  }
  if (!me || me.must_change) say(403, 'Not a member.');
  if (b.action === 'key') return { key: (await push.keys()).publicKey };
  if (b.action === 'notify') return notify(b.id, { me, db, push });
  if (!me.mgr) say(403, 'Management only.');

  // tells everyone with alerts on that the rota is final; once per time it's marked final
  if (b.action === 'rota') {
    const w = String(b.week || ''), r = ok(await db.from('docs').select('data').eq('col', 'rota').eq('id', w))[0]?.data; if (!r?.pub) return { sent: 0 };
    if ((await db.from('notified').insert({ key: 'r:' + w + ':' + r.pub.at })).error) return { sent: 0 };
    const on = ok(await db.from('docs').select('id,data').eq('col', 'team')).filter(t => !t.data.out && t.id !== me.team_id).map(t => t.id);
    return { sent: await tell(on, { title: 'The rota\'s up', body: 'Week of ' + day(w) + '. Have a look.' }, { db, push }) };
  }
  if (b.action === 'list') return { logins: ok(await db.from('members').select('team_id,kind,email,must_change')) };
  if (b.action === 'create') {
    const email = mail(b.email), kitchen = !!b.kitchen, team_id = kitchen ? null : String(b.team_id || '');
    if (!kitchen && !ok(await db.from('docs').select('id').eq('col', 'team').eq('id', team_id)).length) say(400, 'They need to be on the team list first.');
    const has = ok(await (kitchen ? db.from('members').select('user_id').eq('kind', 'kitchen') : db.from('members').select('user_id').eq('team_id', team_id)));
    if (has.length) say(400, kitchen ? 'The kitchen computer already has a login.' : 'They already have a login.');
    const password = temp(), r = await auth.createUser({ email, password, email_confirm: true });
    if (r.error) say(400, /already/i.test(r.error.message) ? 'That email already has a login.' : r.error.message);
    const m = await db.from('members').insert({ user_id: r.data.user.id, email, team_id, kind: kitchen ? 'kitchen' : 'person', must_change: !kitchen });
    if (m.error) { await auth.deleteUser(r.data.user.id); say(500, 'That didn\'t save. Try again.') }
    return { email, password };
  }
  const find = async () => { const q = db.from('members').select('user_id,email,kind'), r = ok(await (b.kitchen ? q.eq('kind', 'kitchen') : q.eq('team_id', String(b.team_id || '')))); if (!r.length) say(400, 'They haven\'t got a login.'); return r[0] };
  if (b.action === 'reset') {
    const m = await find(); if (m.user_id === uid) say(400, 'Use Change password for your own.');
    const password = temp(), r = await auth.updateUserById(m.user_id, { password }); if (r.error) say(400, r.error.message);
    if (auth.revokeSessions) await auth.revokeSessions(m.user_id);
    else ok(await db.rpc('revoke_user_sessions', { p_uid: m.user_id }));
    ok(await db.from('members').update({ must_change: m.kind !== 'kitchen' }).eq('user_id', m.user_id)); return { email: m.email, password };
  }
  if (b.action === 'remove') {
    const m = await find(); if (m.user_id === uid) say(400, 'You can\'t remove yourself.');
    if (auth.revokeSessions) await auth.revokeSessions(m.user_id);
    else ok(await db.rpc('revoke_user_sessions', { p_uid: m.user_id }));
    const r = await auth.deleteUser(m.user_id); if (r.error) say(400, r.error.message); return { ok: true };
  }
  say(400, 'Unknown action.');
}

// The message is built from what's in the database, never from what the browser sends.
async function notify(id, { me, db, push }) {
  const h = ok(await db.from('docs').select('data').eq('col', 'holidays').eq('id', String(id || '')))[0]?.data;
  if (!h || h.off) return { sent: 0 };
  if (me.kind === 'person' && !me.mgr && h.t !== me.team_id) say(403, 'Not yours.');
  const key = 'h:' + id + ':' + (h.ok ? h.ok.at : 'new');
  if ((await db.from('notified').insert({ key })).error) return { sent: 0 };
  const team = ok(await db.from('docs').select('id,data').eq('col', 'team')), nm = team.find(t => t.id === h.t)?.data.n || 'Someone', when = h.a === h.b ? day(h.a) : day(h.a) + ' to ' + day(h.b);
  const to = h.ok ? [h.t] : team.filter(t => !t.data.out && (t.data.b || t.data.g === 'Management')).map(t => t.id);
  const msg = h.ok ? { title: h.ok.v === 'y' ? 'Time off approved' : 'Time off turned down', body: when + (h.ok.y ? ': ' + h.ok.y : '') } : { title: nm + ' wants time off', body: when + (h.sh ? '. Less than 2 weeks\' notice.' : '') };
  return { sent: await tell(to, msg, { db, push }) };
}

async function tell(to, msg, { db, push }) {
  if (!to.length) return 0;
  const who = ok(await db.from('members').select('user_id').in('team_id', to)).map(m => m.user_id);
  const subs = who.length ? ok(await db.from('push_subs').select('*').in('user_id', who)) : [], body = JSON.stringify(msg);
  const res = await Promise.all(subs.map(async s => { const r = await push.send(s, body); if (r === 'gone') await db.from('push_subs').delete().eq('endpoint', s.endpoint); return r }));
  return res.filter(r => r === 'ok').length;
}
