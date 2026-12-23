-- The text of a signed problem ('d', what we did) could be changed without a new signature. Now it can't.
create or replace function private.merge(o jsonb, p jsonb) returns jsonb language plpgsql immutable set search_path = '' as $$
declare k text; v jsonb; r jsonb := o;
begin
  if o ? 'by' and not p ? 'by' and exists (select 1 from jsonb_object_keys(p) x where x not in ('void','done','ok','off','p')) then
    raise exception 'signed entry' using errcode = '42501'; end if;
  for k, v in select * from jsonb_each(p) loop
    if jsonb_typeof(v) = 'object' and jsonb_typeof(o->k) = 'object' then r := jsonb_set(r, array[k], private.merge(o->k, v));
    else r := r || jsonb_build_object(k, v); end if;
  end loop;
  return r;
end $$;
