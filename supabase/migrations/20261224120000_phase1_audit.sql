-- Phase 1 audit: immutable sign-offs, void rules, kitchen-day writes, privacy, and export completeness.
-- Applied migrations are left unchanged; every rule below replaces the live function in place.

create or replace function private.is_crew_name(n text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.docs
    where col = 'team' and coalesce(data->>'out','') <> 'true'
      and coalesce(data->>'b','') <> 'true' and coalesce(data->>'g','') <> 'Management'
      and lower(trim(data->>'n')) = lower(trim(n))) $$;

create or replace function private.sign(p jsonb, is_kitchen boolean, nm text, depth int default 0) returns jsonb
language plpgsql stable set search_path = '' as $$
declare k text; v jsonb; r jsonb := p; canon text;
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
      select data->>'n' into canon from public.docs
        where col = 'team' and coalesce(data->>'out','') <> 'true'
          and coalesce(data->>'b','') <> 'true' and coalesce(data->>'g','') <> 'Management'
          and lower(trim(data->>'n')) = lower(trim(p->>'by'));
      if canon is null then raise exception 'who are you' using errcode = '22023'; end if;
      r := r || jsonb_build_object('by', canon);
    else r := r || jsonb_build_object('by', nm); end if;
    r := r || jsonb_build_object('at', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
  elsif p ? 'at' then raise exception 'unsigned time' using errcode = '22023';
  end if;
  return r;
end $$;

-- A signed object can gain void/done/ok/off/p. Rewriting it needs a collection-level check, because
-- stamps such as rota.ed and recipe.ed are replaced on every save.
create or replace function private.merge(o jsonb, p jsonb) returns jsonb language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb; r jsonb := o;
begin
  if o ? 'by' and not p ? 'by' and exists (select 1 from jsonb_object_keys(p) x where x not in ('void','done','ok','off','p','h')) then
    raise exception 'signed entry' using errcode = '42501'; end if;
  for k, v in select * from jsonb_each(p) loop
    if jsonb_typeof(v) = 'object' and jsonb_typeof(o->k) = 'object' then r := jsonb_set(r, array[k], private.merge(o->k, v));
    else r := r || jsonb_build_object(k, v); end if;
  end loop;
  return r;
end $$;

create or replace function private.need_signed(v jsonb, what text) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if v is null or v = 'null'::jsonb then return; end if;
  if jsonb_typeof(v) <> 'object' or not v ? 'by' then raise exception '% must be signed', what using errcode = '22023'; end if;
end $$;

create or replace function private.check_nums(p jsonb, depth int default 0) returns void
language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb;
begin
  if depth > 8 or p is null then return; end if;
  if jsonb_typeof(p) = 'array' then
    for v in select * from jsonb_array_elements(p) loop perform private.check_nums(v, depth + 1); end loop;
    return;
  end if;
  if jsonb_typeof(p) <> 'object' then return; end if;
  for k, v in select * from jsonb_each(p) loop
    if k in ('t','m') and v <> 'null'::jsonb and jsonb_typeof(v) <> 'number' then
      raise exception 'bad number' using errcode = '22023'; end if;
    if jsonb_typeof(v) in ('object','array') then perform private.check_nums(v, depth + 1); end if;
  end loop;
end $$;

create or replace function private.signed_flag(v jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select v is not null and v <> 'null'::jsonb and jsonb_typeof(v) = 'object' and v ? 'by' $$;

drop function if exists public.doc_put(text, text, jsonb);

create function public.doc_put(p_col text, p_id text, p_patch jsonb, p_rev bigint default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w record; o jsonb; n jsonb; p jsonb; t date := private.today(); is_new boolean; new_rev bigint; k text; cur_rev bigint;
  locked boolean; reopen boolean; ch jsonb := '{}'; hk text; stamp text; oldv jsonb; newv jsonb;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if jsonb_typeof(p_patch) is distinct from 'object' or p_id !~ '^[A-Za-z0-9_-]{1,60}$' then raise exception 'bad request' using errcode = '22023'; end if;
  if p_col not in ('days','weeks','months','logs','rota','problems','holidays','team','recipes','allergens','plan') then raise exception 'bad collection' using errcode = '22023'; end if;
  if p_col in ('days','logs','weeks','rota') and p_id !~ '^\d{4}-\d\d-\d\d$' or p_col = 'months' and p_id !~ '^\d{4}-\d\d$' then raise exception 'bad date' using errcode = '22023'; end if;
  if p_col in ('weeks','rota') and extract(isodow from p_id::date) <> 1 then raise exception 'weeks start on Monday' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(724001);
  select data, rev into o, cur_rev from public.docs where col = p_col and id = p_id for update;
  is_new := o is null; o := coalesce(o, '{}');
  if p_rev is not null and not is_new and cur_rev is distinct from p_rev then raise exception 'someone else changed this' using errcode = '40001'; end if;
  p := private.sign(p_patch, w.kind = 'kitchen', w.name);
  if p_col in ('days','logs','weeks','rota','months') then p := p || jsonb_build_object('d', p_id); end if;
  if p_col in ('days','logs','months') then perform private.check_nums(p); end if;

  if p ? 'h' and (jsonb_typeof(p->'h') <> 'object' or exists (select 1 from jsonb_object_keys(p->'h') x where coalesce(o->'h','{}') ? x)) then raise exception 'history is history' using errcode = '42501'; end if;

  if p ? 'void' then perform private.need_signed(p->'void', 'void'); end if;
  if p ? 'done' then perform private.need_signed(p->'done', 'done'); end if;
  if p ? 'ok' then perform private.need_signed(p->'ok', 'ok'); end if;
  if p ? 'off' then perform private.need_signed(p->'off', 'off'); end if;

  if p_col = 'logs' then
    if jsonb_typeof(p->'e') is distinct from 'object' or exists (select 1 from jsonb_each(p->'e') x where jsonb_typeof(x.value) <> 'object' or (coalesce(o->'e','{}') ? x.key and (x.value - 'void') <> '{}') or (not coalesce(o->'e','{}') ? x.key and not x.value ? 'by')) then
      raise exception 'strike it out instead' using errcode = '42501'; end if;
    for k, newv in select * from jsonb_each(p->'e') loop
      oldv := o->'e'->k;
      if newv ? 'void' then
        perform private.need_signed(newv->'void', 'void');
        if newv->'void' = 'null'::jsonb then raise exception 'struck out stays struck out' using errcode = '42501'; end if;
        if oldv is not null and private.signed_flag(oldv->'void') then raise exception 'struck out stays struck out' using errcode = '42501'; end if;
      end if;
    end loop;
  end if;

  -- signed-off sheets stay locked for everyone until they are explicitly reopened
  locked := (p_col = 'days' and (private.signed_flag(o->'lead') or private.signed_flag(o->'shut')))
         or (p_col in ('weeks','months') and private.signed_flag(o->'rev'));
  reopen := locked and (
    (p_col = 'days' and ((p ? 'lead' and p->'lead' = 'null'::jsonb) or (p ? 'shut' and p->'shut' = 'null'::jsonb)))
    or (p_col in ('weeks','months') and p ? 'rev' and p->'rev' = 'null'::jsonb));
  if locked then
    if not w.mgr then raise exception 'already signed off' using errcode = '42501'; end if;
    if not reopen then raise exception 'already signed off' using errcode = '42501'; end if;
    if exists (select 1 from jsonb_object_keys(p) x where x not in ('d','h','lead','shut','rev')) then raise exception 'already signed off' using errcode = '42501'; end if;
    if p ? 'lead' and p->'lead' <> 'null'::jsonb or p ? 'shut' and p->'shut' <> 'null'::jsonb or p ? 'rev' and p->'rev' <> 'null'::jsonb then
      raise exception 'already signed off' using errcode = '42501'; end if;
  end if;

  if not w.mgr then
    if p_col in ('rota','team','recipes','allergens') or p_col = 'plan' and p_id not in ('nye','board') or p_col = 'plan' and p_id = 'nye' and p ? 'p' then
      raise exception 'management only' using errcode = '42501'; end if;
    if p_col in ('days','logs') and p_id::date <> t then raise exception 'that day is closed' using errcode = '42501'; end if;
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
    for k, newv in select * from jsonb_each(p) loop
      if k not in ('d','h') and private.signed_flag(o->k) and jsonb_typeof(newv) = 'object' and newv ? 'by' then
        raise exception 'signed entry' using errcode = '42501'; end if;
    end loop;
  end if;
  if p_col in ('problems','holidays') and not is_new and private.signed_flag(o) and p ? 'by' then
    raise exception 'signed entry' using errcode = '42501'; end if;

  -- server-side Changes log whenever an existing signed key is overwritten or nulled
  stamp := to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
  if p_col in ('days','weeks','months') then
    for k, newv in select * from jsonb_each(p) loop
      if k in ('d','h') then continue; end if;
      oldv := o->k;
      if private.signed_flag(oldv) and (newv = 'null'::jsonb or newv is distinct from oldv) then
        hk := 's' || replace(gen_random_uuid()::text, '-', '');
        ch := ch || jsonb_build_object(hk, jsonb_build_object('by', coalesce(w.name, w.kind), 'at', stamp, 'k', k,
          'w', case when newv = 'null'::jsonb then 'Cleared ' || k else 'Changed ' || k end));
      end if;
    end loop;
  elsif p_col = 'logs' and p ? 'e' then
    for k, newv in select * from jsonb_each(p->'e') loop
      oldv := o->'e'->k;
      if private.signed_flag(oldv) and newv ? 'void' then
        hk := 's' || replace(gen_random_uuid()::text, '-', '');
        ch := ch || jsonb_build_object(hk, jsonb_build_object('by', coalesce(w.name, w.kind), 'at', stamp, 'k', k, 'w', 'Struck out a log entry'));
      end if;
    end loop;
  elsif p_col in ('problems','holidays') and not is_new then
    if private.signed_flag(o) and p ? 'by' then raise exception 'signed entry' using errcode = '42501'; end if;
    if p ? 'done' and p->'done' = 'null'::jsonb and private.signed_flag(o->'done')
       or p ? 'ok' and p->'ok' = 'null'::jsonb and private.signed_flag(o->'ok')
       or p ? 'off' and private.signed_flag(o) then
      hk := 's' || replace(gen_random_uuid()::text, '-', '');
      ch := ch || jsonb_build_object(hk, jsonb_build_object('by', coalesce(w.name, w.kind), 'at', stamp, 'w', 'Changed a signed record'));
    end if;
  end if;
  if ch <> '{}' then p := p || jsonb_build_object('h', coalesce(p->'h','{}') || ch); end if;

  n := private.merge(o, p);
  if p_col = 'team' then
    if coalesce(trim(n->>'n'),'') = '' then raise exception 'needs a name' using errcode = '22023'; end if;
    if exists (select 1 from public.docs d where d.col = 'team' and d.id <> p_id and coalesce(d.data->>'out','') <> 'true' and coalesce(n->>'out','') <> 'true' and lower(trim(d.data->>'n')) = lower(trim(n->>'n'))) then raise exception 'name taken' using errcode = '23505'; end if;
  end if;
  if pg_column_size(n) > 262144 then raise exception 'too big' using errcode = '22023'; end if;
  new_rev := nextval('private.rev');
  insert into public.docs (col, id, data, rev) values (p_col, p_id, n, new_rev)
    on conflict (col, id) do update set data = excluded.data, rev = excluded.rev, updated_at = now();
  if p_col = 'team' and not exists (select 1 from public.members m join public.docs d on d.col = 'team' and d.id = m.team_id
      where coalesce(d.data->>'out','') <> 'true' and (coalesce(d.data->>'b','') = 'true' or d.data->>'g' = 'Management')) then raise exception 'that would lock everyone out' using errcode = '42501'; end if;
  insert into public.audit (user_id, name, col, id, patch) values (w.uid, coalesce(w.name, w.kind), p_col, p_id, p);
  return jsonb_build_object('data', n, 'rev', new_rev);
end $$;

create or replace function public.pull(p_after bigint default 0, p_from date default null) returns jsonb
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
      and (d.col <> 'holidays' or w.mgr or (w.kind = 'person' and d.data->>'t' = w.team_id)));
end $$;

create or replace function public.older(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null or w.must_change or not w.mgr then raise exception 'management only' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_array(d.col, d.id, d.data, d.rev)), '[]') from public.docs d
    where (d.col in ('days','logs','weeks','rota') and d.id between p_from::text and p_to::text)
       or (d.col = 'months' and d.id between left(p_from::text, 7) and left(p_to::text, 7))
       or (d.col = 'problems' and (((d.data->>'at')::timestamptz at time zone 'Europe/London') - interval '4 hours')::date between p_from and p_to)
       or (d.col = 'holidays' and d.data->>'a' <= p_to::text and d.data->>'b' >= p_from::text)
       or (d.col = 'plan' and d.id = 'lists'));
end $$;

create or replace function public.me() returns jsonb language plpgsql security definer set search_path = '' as $$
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
  return jsonb_build_object('kind', w.kind, 'team_id', w.team_id, 'name', w.name, 'mgr', w.mgr, 'must_change', w.must_change, 'today', private.today());
end $$;

create or replace function public.push_on(p_endpoint text, p_p256dh text, p_auth text) returns void language plpgsql security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null or w.kind <> 'person' then raise exception 'personal logins only' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if p_endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com|notify\.windows\.com)/' or length(p_endpoint) > 1000 or length(p_p256dh) > 200 or length(p_auth) > 100 then raise exception 'bad request' using errcode = '22023'; end if;
  insert into public.push_subs (endpoint, user_id, p256dh, auth) values (p_endpoint, w.uid, p_p256dh, p_auth)
    on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

create function public.revoke_user_sessions(p_uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if to_regclass('auth.sessions') is not null then
    execute 'delete from auth.sessions where user_id = $1' using p_uid;
  end if;
  if to_regclass('auth.refresh_tokens') is not null then
    execute 'delete from auth.refresh_tokens where user_id = $1' using p_uid;
  end if;
end $$;

revoke all on function private.is_crew_name(text), private.need_signed(jsonb, text), private.check_nums(jsonb, int), private.signed_flag(jsonb) from public, anon, authenticated;
revoke all on function public.doc_put(text, text, jsonb, bigint), public.revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.doc_put(text, text, jsonb, bigint) to authenticated;
grant execute on function public.revoke_user_sessions(uuid) to service_role;
