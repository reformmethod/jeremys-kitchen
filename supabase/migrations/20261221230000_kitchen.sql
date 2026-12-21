-- Jeremy's Kitchen Playbook: storage, logins and rules.
-- The browser never writes to a table. Everything goes through doc_put(), which decides who may change what.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table public.docs (
  col text not null, id text not null, data jsonb not null default '{}', rev bigint not null default 0,
  updated_at timestamptz not null default now(), primary key (col, id));
create index docs_rev on public.docs (rev);
create sequence private.rev;

create table public.members (
  user_id uuid primary key references auth.users on delete cascade,
  email text not null, kind text not null default 'person' check (kind in ('person','kitchen')),
  team_id text unique, must_change boolean not null default true, created_at timestamptz not null default now(),
  check ((kind = 'person') = (team_id is not null)));

-- Every accepted change, for good. Nothing in the app can edit or read this; it's for the day somebody asks.
create table public.audit (
  n bigint generated always as identity primary key, at timestamptz not null default now(),
  user_id uuid, name text, col text not null, id text not null, patch jsonb not null);

create table public.push_subs (
  endpoint text primary key, user_id uuid not null references auth.users on delete cascade,
  p256dh text not null, auth text not null, created_at timestamptz not null default now());
create index push_subs_user on public.push_subs (user_id);
create table public.notified (key text primary key, at timestamptz not null default now());
create table public.app_secrets (k text primary key, v jsonb not null);

alter table public.docs enable row level security;
alter table public.members enable row level security;
alter table public.audit enable row level security;
alter table public.push_subs enable row level security;
alter table public.notified enable row level security;
alter table public.app_secrets enable row level security;
revoke all on public.docs, public.members, public.audit, public.push_subs, public.notified, public.app_secrets from anon, authenticated;
grant select, insert, update, delete on public.docs, public.members, public.push_subs, public.notified, public.app_secrets to service_role;
grant select on public.audit to service_role;

-- who is asking
create function private.who(out uid uuid, out kind text, out team_id text, out name text, out mgr boolean, out must_change boolean)
language sql stable security definer set search_path = '' as $$
  select m.user_id, m.kind, m.team_id, t.data->>'n',
         m.kind = 'person' and (coalesce(t.data->>'b','') = 'true' or coalesce(t.data->>'g','') = 'Management'), m.must_change
  from public.members m left join public.docs t on t.col = 'team' and t.id = m.team_id
  where m.user_id = auth.uid() and (m.kind = 'kitchen' or (t.id is not null and coalesce(t.data->>'out','') <> 'true'))
$$;

create function private.today() returns date language sql stable set search_path = '' as $$
  select ((now() at time zone 'Europe/London') - interval '4 hours')::date $$;

create function private.is_manager_name(n text) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.docs where col = 'team' and coalesce(data->>'out','') <> 'true'
    and (coalesce(data->>'b','') = 'true' or data->>'g' = 'Management') and lower(trim(data->>'n')) = lower(trim(n))) $$;

-- Whatever the browser claims, signatures carry the real name and the server's clock.
create function private.sign(p jsonb, is_kitchen boolean, nm text, depth int default 0) returns jsonb
language plpgsql stable set search_path = '' as $$
declare k text; v jsonb; r jsonb := p;
begin
  if depth > 8 then raise exception 'too deep' using errcode = '22023'; end if;
  if jsonb_typeof(p) = 'array' then
    if jsonb_array_length(p) > 500 then raise exception 'too long' using errcode = '22023'; end if;
    return p;
  end if;
  if jsonb_typeof(p) <> 'object' then return p; end if;
  for k, v in select * from jsonb_each(p) loop
    if jsonb_typeof(v) = 'object' then r := jsonb_set(r, array[k], private.sign(v, is_kitchen, nm, depth + 1)); end if;
  end loop;
  if p ? 'by' then
    if is_kitchen then
      if jsonb_typeof(p->'by') <> 'string' or length(trim(p->>'by')) not between 1 and 24 then raise exception 'who are you' using errcode = '22023'; end if;
      if private.is_manager_name(p->>'by') then raise exception 'managers have to log in' using errcode = '42501'; end if;
    else r := r || jsonb_build_object('by', nm); end if;
    r := r || jsonb_build_object('at', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
  elsif p ? 'at' then raise exception 'unsigned time' using errcode = '22023';
  end if;
  return r;
end $$;

-- Merge a patch in. A signed entry can only be replaced by another signed entry, never quietly altered.
create function private.merge(o jsonb, p jsonb) returns jsonb language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb; r jsonb := o;
begin
  if o ? 'by' and not p ? 'by' and exists (select 1 from jsonb_object_keys(p) x where x not in ('void','done','ok','off','p','d')) then
    raise exception 'signed entry' using errcode = '42501'; end if;
  for k, v in select * from jsonb_each(p) loop
    if jsonb_typeof(v) = 'object' and jsonb_typeof(o->k) = 'object' then r := jsonb_set(r, array[k], private.merge(o->k, v));
    else r := r || jsonb_build_object(k, v); end if;
  end loop;
  return r;
end $$;

create function public.doc_put(p_col text, p_id text, p_patch jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w record; o jsonb; n jsonb; p jsonb; t date := private.today(); is_new boolean; new_rev bigint; k text;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if jsonb_typeof(p_patch) is distinct from 'object' or p_id !~ '^[A-Za-z0-9_-]{1,60}$' then raise exception 'bad request' using errcode = '22023'; end if;
  if p_col not in ('days','weeks','months','logs','rota','problems','holidays','team','recipes','allergens','plan') then raise exception 'bad collection' using errcode = '22023'; end if;
  if p_col in ('days','logs','weeks','rota') and p_id !~ '^\d{4}-\d\d-\d\d$' or p_col = 'months' and p_id !~ '^\d{4}-\d\d$' then raise exception 'bad date' using errcode = '22023'; end if;
  if p_col in ('weeks','rota') and extract(isodow from p_id::date) <> 1 then raise exception 'weeks start on Monday' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(724001); -- one write at a time, so change numbers arrive in order
  select data into o from public.docs where col = p_col and id = p_id for update;
  is_new := o is null; o := coalesce(o, '{}');
  p := private.sign(p_patch, w.kind = 'kitchen', w.name);
  if p_col in ('days','logs','weeks','rota','months') then p := p || jsonb_build_object('d', p_id); end if;

  -- true for everyone, managers included: history and logged entries can't be wiped
  if p ? 'h' and (jsonb_typeof(p->'h') <> 'object' or exists (select 1 from jsonb_object_keys(p->'h') x where coalesce(o->'h','{}') ? x)) then raise exception 'history is history' using errcode = '42501'; end if;
  if p_col = 'logs' then
    if jsonb_typeof(p->'e') is distinct from 'object' or exists (select 1 from jsonb_each(p->'e') x where jsonb_typeof(x.value) <> 'object' or (coalesce(o->'e','{}') ? x.key and (x.value - 'void') <> '{}') or (not coalesce(o->'e','{}') ? x.key and not x.value ? 'by')) then
      raise exception 'strike it out instead' using errcode = '42501'; end if;
  end if;

  if not w.mgr then
    if p_col in ('rota','team','recipes','allergens') or p_col = 'plan' and p_id not in ('nye','board') or p_col = 'plan' and p_id = 'nye' and p ? 'p' then
      raise exception 'management only' using errcode = '42501'; end if;
    if p_col in ('days','logs') and p_id::date not between t - 1 and t + 1 then raise exception 'that day is closed' using errcode = '42501'; end if;
    if p_col = 'days' and (o->'lead' is not null and o->'lead' <> 'null' or o->'shut' is not null and o->'shut' <> 'null') then raise exception 'already signed off' using errcode = '42501'; end if;
    if p_col = 'weeks' and p_id::date not between t - 7 and t + 1 or p_col = 'months' and p_id not in (to_char(t,'YYYY-MM'), to_char(t - 1,'YYYY-MM'), to_char(t + 1,'YYYY-MM')) then raise exception 'that one is closed' using errcode = '42501'; end if;
    if p_col in ('weeks','months') then
      if p ? 'rev' or o->'rev' is not null and o->'rev' <> 'null' then raise exception 'management only' using errcode = '42501'; end if;
      if p_col = 'months' and exists (select 1 from jsonb_object_keys(p) x where x ~ '^([qn]\d+|ice|boil)$') then raise exception 'management only' using errcode = '42501'; end if;
    end if;
    if p_col = 'problems' and not is_new and exists (select 1 from jsonb_object_keys(p) x where x <> 'done') then raise exception 'not yours to change' using errcode = '42501'; end if;
    if p_col = 'holidays' then
      if is_new then
        if w.kind = 'person' and p->>'t' is distinct from w.team_id then raise exception 'ask for yourself' using errcode = '42501'; end if;
        if coalesce(p->'ok','null') <> 'null' or p ? 'p' or p ? 'off' then raise exception 'nice try' using errcode = '42501'; end if;
        if w.kind = 'kitchen' and not exists (select 1 from public.docs d where d.col = 'team' and d.id = p->>'t' and d.data->>'n' = p->>'by') then raise exception 'ask for yourself' using errcode = '42501'; end if;
      elsif (p - 'off') <> '{}' or coalesce(o->'ok','null') <> 'null' or w.kind = 'person' and o->>'t' is distinct from w.team_id
        or w.kind = 'kitchen' and (p->'off'->>'by') is distinct from (o->>'by') then raise exception 'not yours to change' using errcode = '42501'; end if;
    end if;
  end if;

  if p_col = 'holidays' and is_new then
    if coalesce(p->>'a','') !~ '^\d{4}-\d\d-\d\d$' or coalesce(p->>'b','') !~ '^\d{4}-\d\d-\d\d$' or not p ? 'by' or (p->>'a')::date < t or (p->>'b')::date < (p->>'a')::date or (p->>'b')::date - (p->>'a')::date > 60 then raise exception 'check the dates' using errcode = '22023'; end if;
    p := p || jsonb_build_object('sh', (p->>'a')::date - t < 14);
  end if;
  if p_col = 'problems' and is_new and not p ? 'by' then raise exception 'unsigned' using errcode = '22023'; end if;
  if p_col in ('days','weeks','months') then
    for k in select x.key from jsonb_each(p) x where x.key not in ('d','h') and x.value <> 'null' and (jsonb_typeof(x.value) <> 'object' or not x.value ? 'by') loop raise exception 'unsigned entry %', k using errcode = '22023'; end loop;
  end if;

  n := private.merge(o, p);
  if p_col = 'team' then
    if coalesce(trim(n->>'n'),'') = '' then raise exception 'needs a name' using errcode = '22023'; end if;
    if exists (select 1 from public.docs d where d.col = 'team' and d.id <> p_id and coalesce(d.data->>'out','') <> 'true' and coalesce(n->>'out','') <> 'true' and lower(trim(d.data->>'n')) = lower(trim(n->>'n'))) then raise exception 'name taken' using errcode = '23505'; end if;
  end if;
  if pg_column_size(n) > 262144 then raise exception 'too big' using errcode = '22023'; end if;
  new_rev := nextval('private.rev');
  insert into public.docs (col, id, data, rev) values (p_col, p_id, n, new_rev)
    on conflict (col, id) do update set data = excluded.data, rev = excluded.rev, updated_at = now();
  -- somebody with a login must always be able to run the place
  if p_col = 'team' and not exists (select 1 from public.members m join public.docs d on d.col = 'team' and d.id = m.team_id
      where coalesce(d.data->>'out','') <> 'true' and (coalesce(d.data->>'b','') = 'true' or d.data->>'g' = 'Management')) then raise exception 'that would lock everyone out' using errcode = '42501'; end if;
  insert into public.audit (user_id, name, col, id, patch) values (w.uid, coalesce(w.name, w.kind), p_col, p_id, p);
  return jsonb_build_object('data', n, 'rev', new_rev);
end $$;

-- everything changed since p_after; dated records only back to p_from
create function public.pull(p_after bigint default 0, p_from date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare w record; f text := coalesce(p_from, private.today() - 40)::text;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if not w.mgr then f := greatest(f, (private.today() - 40)::text); end if;
  return (select jsonb_build_object('rev', coalesce(max(d.rev), p_after), 'rows', coalesce(jsonb_agg(jsonb_build_array(d.col, d.id, d.data, d.rev) order by d.rev), '[]'))
    from public.docs d where d.rev > p_after
      and (d.col not in ('days','logs','weeks','rota') or d.id >= f) and (d.col <> 'months' or d.id >= left(f, 7))
      and (d.col <> 'holidays' or w.mgr or w.kind = 'kitchen' or d.data->>'t' = w.team_id));
end $$;

create function public.older(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null or w.must_change or not w.mgr then raise exception 'management only' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_array(d.col, d.id, d.data, d.rev)), '[]') from public.docs d
    where d.col in ('days','logs','weeks','rota') and d.id between p_from::text and p_to::text
       or d.col = 'months' and d.id between left(p_from::text, 7) and left(p_to::text, 7));
end $$;

-- Who am I? The first owner is claimed once, by a confirmed email set in app_secrets, then never again.
create function public.me() returns jsonb language plpgsql security definer set search_path = '' as $$
declare w record; e text; ow jsonb;
begin
  if auth.uid() is null then return null; end if;
  if not exists (select 1 from public.members) then
    perform pg_advisory_xact_lock(724002);
    select v into ow from public.app_secrets where k = 'owner';
    select lower(u.email) into e from auth.users u where u.id = auth.uid() and u.email_confirmed_at is not null;
    if ow is not null and e = lower(ow->>'email') and not exists (select 1 from public.members) then
      insert into public.members (user_id, email, team_id, must_change) values (auth.uid(), e, ow->>'team_id', false); end if;
  end if;
  select * into w from private.who();
  if w.uid is null then return null; end if;
  return jsonb_build_object('kind', w.kind, 'team_id', w.team_id, 'name', w.name, 'mgr', w.mgr, 'must_change', w.must_change);
end $$;

create function public.push_on(p_endpoint text, p_p256dh text, p_auth text) returns void language plpgsql security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null or w.kind <> 'person' then raise exception 'personal logins only' using errcode = '42501'; end if;
  if p_endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com|notify\.windows\.com)/' or length(p_endpoint) > 1000 or length(p_p256dh) > 200 or length(p_auth) > 100 then raise exception 'bad request' using errcode = '22023'; end if;
  insert into public.push_subs (endpoint, user_id, p256dh, auth) values (p_endpoint, w.uid, p_p256dh, p_auth)
    on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;
create function public.push_off(p_endpoint text) returns void language sql security definer set search_path = '' as $$
  delete from public.push_subs where endpoint = p_endpoint and user_id = auth.uid() $$;

revoke all on all functions in schema private from public, anon, authenticated;
revoke all on function public.doc_put(text,text,jsonb), public.pull(bigint,date), public.older(date,date), public.me(), public.push_on(text,text,text), public.push_off(text) from public, anon;
grant execute on function public.doc_put(text,text,jsonb), public.pull(bigint,date), public.older(date,date), public.me(), public.push_on(text,text,text), public.push_off(text) to authenticated;
