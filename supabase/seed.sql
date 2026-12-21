-- Starting team. Run once on a new project. The owner's email is set separately and never kept in this repo:
--   insert into public.app_secrets values ('owner', '{"email":"...","team_id":"tom"}');
insert into public.docs (col, id, data, rev)
select 'team', lower(n), jsonb_build_object('n', n, 'g', g) || case when n = 'Tom' then '{"b":true}'::jsonb else '{}' end, nextval('private.rev')
from (values ('Tom','Kitchen'),('Jordan','Kitchen'),('Joanne','Kitchen'),('David','Kitchen'),('Aurelia','Wash-up'),('Amelia','Wash-up'),('Scarlet','Wash-up'),('Olivia','Wash-up'),('Daisy','Wash-up')) v(n, g)
on conflict do nothing;
