#!/bin/bash
# Throwaway local database with just enough of Supabase's auth schema to test the real migration.
set -e; B=/usr/lib/postgresql/16/bin; D=${PGD:-/tmp/jkpg}; R=$(cd "$(dirname "$0")/.." && pwd)
as_pg(){ if su postgres -c true >/dev/null 2>&1; then su postgres -c "$1"; else sudo -u postgres bash -lc "$1"; fi; }
as_pg "$B/pg_ctl -D $D stop -m immediate" >/dev/null 2>&1 || true; rm -rf $D 2>/dev/null || as_pg "rm -rf $D"
as_pg "$B/initdb -D $D -A trust >/dev/null && $B/pg_ctl -D $D -o '-p 5499 -k /tmp' -w -l /tmp/jkpg.log start >/dev/null"
P="psql -h /tmp -p 5499 -U postgres -q -v ON_ERROR_STOP=1"
$P <<'S'
create role anon; create role authenticated; create role service_role bypassrls; create schema auth;
create table auth.users(id uuid primary key default gen_random_uuid(), email text unique, pw text, email_confirmed_at timestamptz default now());
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
grant usage on schema auth, public to anon, authenticated, service_role; grant execute on function auth.uid() to anon, authenticated, service_role;
S
for m in $R/supabase/migrations/*.sql; do $P -f $m; done; $P -f $R/supabase/seed.sql; echo ready
