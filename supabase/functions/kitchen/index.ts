import { withSupabase } from 'npm:@supabase/server'
import webpush from 'npm:web-push@3.6.7'
import { handle } from './core.js'

const ALLOWED = [/^https:\/\/jeremys-kitchen\.methodreform\.workers\.dev$/, /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/]
const corsFor = (req: Request) => {
  const origin = req.headers.get('Origin') || ''
  const allow = ALLOWED.some(r => r.test(origin)) ? origin : 'https://jeremys-kitchen.methodreform.workers.dev'
  return { 'Access-Control-Allow-Origin': allow, 'Access-Control-Allow-Headers': 'authorization, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS', Vary: 'Origin' }
}
const reply = (req: Request, o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...corsFor(req), 'Content-Type': 'application/json' } })

const run = withSupabase({ auth: 'user' }, async (req: Request, ctx: any) => {
  try {
    const db = ctx.supabaseAdmin
    const { data: me, error } = await ctx.supabase.rpc('me')
    if (error) throw error
    const push = {
      // made once, on first use, and readable only by this function
      async keys() {
        const get = async () => (await db.from('app_secrets').select('v').eq('k', 'vapid')).data?.[0]?.v
        let k = await get()
        if (!k) { await db.from('app_secrets').insert({ k: 'vapid', v: webpush.generateVAPIDKeys() }); k = await get() }
        return k
      },
      async send(s: any, body: string) {
        const k = await push.keys(), owner = (await db.from('app_secrets').select('v').eq('k', 'owner')).data?.[0]?.v?.email
        try {
          await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, body, { TTL: 86400, timeout: 8000, vapidDetails: { subject: 'mailto:' + owner, publicKey: k.publicKey, privateKey: k.privateKey } })
          return 'ok'
        } catch (e: any) { console.error('push', e?.statusCode); return e?.statusCode === 404 || e?.statusCode === 410 ? 'gone' : 'failed' }
      },
    }
    const admin = db.auth.admin
    const auth = {
      createUser: (a: unknown) => admin.createUser(a),
      updateUserById: (id: string, a: unknown) => admin.updateUserById(id, a),
      deleteUser: (id: string) => admin.deleteUser(id),
      async revokeSessions(id: string) {
        const url = Deno.env.get('SUPABASE_URL'), key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')
        if (url && key) {
          await fetch(url + '/auth/v1/admin/users/' + id + '/logout', { method: 'POST', headers: { Authorization: 'Bearer ' + key, apikey: key } }).catch(() => {})
        }
        await db.rpc('revoke_user_sessions', { p_uid: id })
      },
    }
    return reply(req, await handle(await req.json(), { uid: ctx.userClaims.id, me, db, auth, push }))
  } catch (e: any) { if (!e?.status) console.error(e); return reply(req, { error: e?.status ? e.message : 'Something went wrong.' }, e?.status || 500) }
})

export default { fetch: (req: Request) => req.method === 'OPTIONS' ? new Response('ok', { headers: corsFor(req) }) : run(req) }
