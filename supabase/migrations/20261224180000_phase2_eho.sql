-- Phase 2: UK EHO / SFBB records, mandatory corrective action, allergen dishes,
-- supplier/pest/glass logs, training expiry, and optional kitchen PINs.
-- Applied migrations are left unchanged.

create table if not exists public.staff_pins (
  team_id text primary key,
  salt text not null,
  hash text not null,
  fails int not null default 0,
  locked_until timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.staff_pins enable row level security;
revoke all on public.staff_pins from public, anon, authenticated;
grant select, insert, update, delete on public.staff_pins to service_role;

create or replace function private.pin_digest(p_salt text, p_pin text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_salt || ':' || p_pin, 'UTF8')), 'hex') $$;

create or replace function private.team_id_for_name(n text) returns text
language sql stable security definer set search_path = '' as $$
  select id from public.docs
  where col = 'team' and coalesce(data->>'out','') <> 'true'
    and lower(trim(data->>'n')) = lower(trim(n))
  limit 1 $$;

create or replace function private.patch_by(p jsonb, depth int default 0) returns text
language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb; found text;
begin
  if p is null or depth > 8 then return null; end if;
  if jsonb_typeof(p) = 'array' then
    for v in select * from jsonb_array_elements(p) loop
      found := private.patch_by(v, depth + 1); if found is not null then return found; end if;
    end loop;
    return null;
  end if;
  if jsonb_typeof(p) <> 'object' then return null; end if;
  if p ? 'by' and jsonb_typeof(p->'by') = 'string' then return p->>'by'; end if;
  for k, v in select * from jsonb_each(p) loop
    found := private.patch_by(v, depth + 1); if found is not null then return found; end if;
  end loop;
  return null;
end $$;

create or replace function private.need_pin(nm text, p_pin text) returns void
language plpgsql security definer set search_path = '' as $$
declare tid text; rec public.staff_pins%rowtype;
begin
  if nm is null or trim(nm) = '' then return; end if;
  tid := private.team_id_for_name(nm);
  if tid is null then return; end if;
  select * into rec from public.staff_pins where team_id = tid;
  if rec.team_id is null then return; end if;
  if rec.locked_until is not null and rec.locked_until > now() then
    raise exception 'PIN locked, try later' using errcode = '42501'; end if;
  if p_pin is null or p_pin !~ '^\d{4}$' or rec.hash is distinct from private.pin_digest(rec.salt, p_pin) then
    update public.staff_pins set fails = fails + 1,
      locked_until = case when fails + 1 >= 8 then now() + interval '5 minutes' else locked_until end
      where team_id = tid;
    raise exception 'need PIN' using errcode = '42501';
  end if;
  update public.staff_pins set fails = 0, locked_until = null where team_id = tid;
end $$;

create or replace function private.unit_out(k text, v jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select v is not null and v <> 'null'::jsonb and jsonb_typeof(v) = 'object' and (
    v->>'s' = 'bad'
    or (v ? 't' and jsonb_typeof(v->'t') = 'number' and (
      (k ~ '^f' and (v->>'t')::numeric > 8) or (k ~ '^z' and (v->>'t')::numeric > -18)
    ))
  ) $$;

create or replace function private.has_fix(p_day text, p_k text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.docs
    where col = 'problems'
      and data->>'k' = p_k
      and coalesce(data->>'day', '') = p_day
  ) $$;

create or replace function private.probe_fail(k text, v jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select v is not null and v <> 'null'::jsonb and v ? 't' and jsonb_typeof(v->'t') = 'number' and (
    (k = 'ice' and ((v->>'t')::numeric < -1 or (v->>'t')::numeric > 1))
    or (k = 'boil' and ((v->>'t')::numeric < 99 or (v->>'t')::numeric > 101))
  ) $$;

create function public.pin_who() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(team_id order by team_id), '[]'::jsonb) from public.staff_pins);
end $$;

create function public.pin_check(p_team_id text, p_pin text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare w record; nm text;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if w.kind <> 'kitchen' then raise exception 'kitchen computer only' using errcode = '42501'; end if;
  select data->>'n' into nm from public.docs where col = 'team' and id = p_team_id and coalesce(data->>'out','') <> 'true';
  if nm is null then raise exception 'who are you' using errcode = '22023'; end if;
  perform private.need_pin(nm, p_pin);
  return true;
end $$;

create function public.pin_set(p_team_id text, p_pin text) returns void
language plpgsql security definer set search_path = '' as $$
declare w record; salt text;
begin
  select * into w from private.who();
  if w.uid is null or not w.mgr then raise exception 'management only' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if p_team_id !~ '^[A-Za-z0-9_-]{1,60}$' then raise exception 'bad request' using errcode = '22023'; end if;
  if not exists (select 1 from public.docs where col = 'team' and id = p_team_id) then raise exception 'not on the team' using errcode = '22023'; end if;
  if p_pin is null or p_pin !~ '^\d{4}$' then raise exception 'PIN must be 4 digits' using errcode = '22023'; end if;
  salt := replace(gen_random_uuid()::text, '-', '');
  insert into public.staff_pins (team_id, salt, hash, fails, locked_until, updated_at)
    values (p_team_id, salt, private.pin_digest(salt, p_pin), 0, null, now())
    on conflict (team_id) do update set salt = excluded.salt, hash = excluded.hash, fails = 0, locked_until = null, updated_at = now();
end $$;

create function public.pin_clear(p_team_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare w record;
begin
  select * into w from private.who();
  if w.uid is null or not w.mgr then raise exception 'management only' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  delete from public.staff_pins where team_id = p_team_id;
end $$;

drop function if exists public.doc_put(text, text, jsonb, bigint);

create function public.doc_put(p_col text, p_id text, p_patch jsonb, p_rev bigint default null, p_pin text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w record; o jsonb; n jsonb; p jsonb; t date := private.today(); is_new boolean; new_rev bigint; k text; cur_rev bigint;
  locked boolean; reopen boolean; ch jsonb := '{}'; hk text; stamp text; oldv jsonb; newv jsonb; signer text;
begin
  select * into w from private.who();
  if w.uid is null then raise exception 'not a member' using errcode = '42501'; end if;
  if w.must_change then raise exception 'change your password first' using errcode = '42501'; end if;
  if jsonb_typeof(p_patch) is distinct from 'object' or p_id !~ '^[A-Za-z0-9_-]{1,60}$' then raise exception 'bad request' using errcode = '22023'; end if;
  if p_col not in ('days','weeks','months','logs','rota','problems','holidays','team','recipes','allergens','plan','sick','suppliers','pests','glass') then raise exception 'bad collection' using errcode = '22023'; end if;
  if p_col in ('days','logs','weeks','rota') and p_id !~ '^\d{4}-\d\d-\d\d$' or p_col = 'months' and p_id !~ '^\d{4}-\d\d$' then raise exception 'bad date' using errcode = '22023'; end if;
  if p_col in ('weeks','rota') and extract(isodow from p_id::date) <> 1 then raise exception 'weeks start on Monday' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(724001);
  select data, rev into o, cur_rev from public.docs where col = p_col and id = p_id for update;
  is_new := o is null; o := coalesce(o, '{}');
  if p_rev is not null and not is_new and cur_rev is distinct from p_rev then raise exception 'someone else changed this' using errcode = '40001'; end if;
  p := private.sign(p_patch, w.kind = 'kitchen', w.name);
  if w.kind = 'kitchen' then
    signer := private.patch_by(p);
    if signer is not null then perform private.need_pin(signer, p_pin); end if;
  end if;
  if p_col in ('days','logs','weeks','rota','months') then p := p || jsonb_build_object('d', p_id); end if;
  if p_col in ('days','logs','months') then perform private.check_nums(p); end if;

  if p ? 'h' and (jsonb_typeof(p->'h') <> 'object' or exists (select 1 from jsonb_object_keys(p->'h') x where coalesce(o->'h','{}') ? x)) then raise exception 'history is history' using errcode = '42501'; end if;

  if p ? 'void' then perform private.need_signed(p->'void', 'void'); end if;
  if p ? 'done' then perform private.need_signed(p->'done', 'done'); end if;
  if p ? 'ok' then perform private.need_signed(p->'ok', 'ok'); end if;
  if p ? 'off' then perform private.need_signed(p->'off', 'off'); end if;
  if p ? 'ret' then perform private.need_signed(p->'ret', 'return'); end if;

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
    if p_col in ('rota','team','recipes','allergens','sick','suppliers') or p_col = 'plan' and p_id not in ('nye','board') or p_col = 'plan' and p_id = 'nye' and p ? 'p' then
      raise exception 'management only' using errcode = '42501'; end if;
    if p_col = 'plan' and p_id = 'chems' then raise exception 'management only' using errcode = '42501'; end if;
    if p_col in ('days','logs') and p_id::date <> t then raise exception 'that day is closed' using errcode = '42501'; end if;
    if p_col = 'weeks' and p_id::date not between t - 7 and t + 1 or p_col = 'months' and p_id not in (to_char(t,'YYYY-MM'), to_char(t - 1,'YYYY-MM'), to_char(t + 1,'YYYY-MM')) then raise exception 'that one is closed' using errcode = '42501'; end if;
    if p_col in ('weeks','months') then
      if p ? 'rev' or o->'rev' is not null and o->'rev' <> 'null' then raise exception 'management only' using errcode = '42501'; end if;
      if p_col = 'months' and exists (select 1 from jsonb_object_keys(p) x where x ~ '^([qn]\d+|ice|boil)$') then raise exception 'management only' using errcode = '42501'; end if;
    end if;
    if p_col = 'problems' and not is_new and exists (select 1 from jsonb_object_keys(p) x where x <> 'done') then raise exception 'not yours to change' using errcode = '42501'; end if;
    if p_col in ('pests','glass') and not is_new then raise exception 'not yours to change' using errcode = '42501'; end if;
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
  if p_col in ('pests','glass') and is_new and not p ? 'by' then raise exception 'unsigned' using errcode = '22023'; end if;
  if p_col = 'sick' then
    if coalesce(trim(coalesce(p->>'n', o->>'n', '')),'') = '' or coalesce(p->>'k', o->>'k', '') not in ('vomit','diarrhoea','skin','other') or coalesce(p->>'a', o->>'a', '') !~ '^\d{4}-\d\d-\d\d$' then
      raise exception 'check the sickness record' using errcode = '22023'; end if;
    if is_new and not (p ? 'ed' or p ? 'by') then raise exception 'unsigned' using errcode = '22023'; end if;
    if p ? 'r' and p->>'r' is not null and p->>'r' <> '' and p->>'r' !~ '^\d{4}-\d\d-\d\d$' then raise exception 'check the dates' using errcode = '22023'; end if;
  end if;
  if p_col = 'suppliers' and coalesce(trim(p->>'n'), o->>'n', '') = '' then raise exception 'needs a name' using errcode = '22023'; end if;
  if p_col in ('days','weeks','months') then
    for k in select x.key from jsonb_each(p) x where x.key not in ('d','h') and x.value <> 'null' and (jsonb_typeof(x.value) <> 'object' or not x.value ? 'by') loop raise exception 'unsigned entry %', k using errcode = '22023'; end loop;
    for k, newv in select * from jsonb_each(p) loop
      if k not in ('d','h') and private.signed_flag(o->k) and jsonb_typeof(newv) = 'object' and newv ? 'by' then
        raise exception 'signed entry' using errcode = '42501'; end if;
    end loop;
  end if;
  if p_col in ('problems','holidays') and not is_new and private.signed_flag(o) and p ? 'by' then
    raise exception 'signed entry' using errcode = '42501'; end if;

  if p_col = 'days' and p ? 'lead' and private.signed_flag(p->'lead') then
    for k, newv in select * from jsonb_each(o) loop
      if k ~ '^[fz].*_[oc]$' and private.unit_out(k, newv) and not private.has_fix(p_id, k) then
        raise exception 'out of limits needs a problem' using errcode = '42501'; end if;
    end loop;
  end if;
  if p_col = 'months' and p ? 'rev' and private.signed_flag(p->'rev') then
    if private.probe_fail('ice', o->'ice') and not private.has_fix(p_id, 'ice') then raise exception 'failed probe needs a problem' using errcode = '42501'; end if;
    if private.probe_fail('boil', o->'boil') and not private.has_fix(p_id, 'boil') then raise exception 'failed probe needs a problem' using errcode = '42501'; end if;
  end if;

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
    if n ? 'pin' or n ? 'hash' or n ? 'salt' then raise exception 'PIN stays off the team sheet' using errcode = '42501'; end if;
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
      and (d.col <> 'holidays' or w.mgr or (w.kind = 'person' and d.data->>'t' = w.team_id))
      and (d.col <> 'sick' or w.mgr));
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
       or (d.col = 'sick' and d.data->>'a' <= p_to::text and coalesce(nullif(d.data->>'r',''), d.data->>'a') >= p_from::text)
       or (d.col in ('pests','glass') and (((d.data->>'at')::timestamptz at time zone 'Europe/London') - interval '4 hours')::date between p_from and p_to)
       or (d.col = 'plan' and d.id in ('lists','chems'))
       or d.col = 'suppliers');
end $$;

revoke all on function private.pin_digest(text, text), private.team_id_for_name(text), private.patch_by(jsonb, int), private.need_pin(text, text), private.unit_out(text, jsonb), private.has_fix(text, text), private.probe_fail(text, jsonb) from public, anon, authenticated;
revoke all on function public.doc_put(text, text, jsonb, bigint, text), public.pin_who(), public.pin_check(text, text), public.pin_set(text, text), public.pin_clear(text) from public, anon, authenticated;
grant execute on function public.doc_put(text, text, jsonb, bigint, text), public.pin_who(), public.pin_check(text, text), public.pin_set(text, text), public.pin_clear(text) to authenticated;
