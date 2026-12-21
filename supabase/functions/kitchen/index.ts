import { withSupabase } from 'npm:@supabase/server'
import webpush from 'npm:web-push@3.6.7'
import { handle } from './core.js'

const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type', 'Access-Control-Allow-Methods': 'POST, OPTIONS' }
const reply = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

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
    return reply(await handle(await req.json(), { uid: ctx.userClaims.id, me, db, auth: db.auth.admin, push }))
  } catch (e: any) { if (!e?.status) console.error(e); return reply({ error: e?.status ? e.message : 'Something went wrong.' }, e?.status || 500) }
})

export default { fetch: (req: Request) => req.method === 'OPTIONS' ? new Response('ok', { headers: cors }) : run(req) }
