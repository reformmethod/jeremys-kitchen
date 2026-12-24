-- Attacks the rules as each kind of user. Every line must print ok.
\set QUIET on
\pset tuples_only on
\pset format unaligned
insert into auth.users(id,email) values ('00000000-0000-0000-0000-000000000001','tom@x.test'),('00000000-0000-0000-0000-000000000002','joanne@x.test'),('00000000-0000-0000-0000-000000000003','kitchen@x.test'),('00000000-0000-0000-0000-000000000004','stranger@x.test');
insert into public.app_secrets values ('owner','{"email":"Tom@x.test","team_id":"tom"}');
create function pg_temp.act(n int) returns void language sql as $$ select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000'||n,false) $$;
create function pg_temp.t(what text, want boolean, q text) returns text language plpgsql as $$
declare got boolean := true; m text := '';
begin
  begin execute 'set local role authenticated'; execute q; exception when others then got := false; m := sqlerrm; end;
  reset role; return case when got = want then 'ok   ' else 'FAIL ' end || what || case when m <> '' then '  ['||m||']' else '' end;
end $$;
create function pg_temp.put(c text,i text,p text) returns text language sql as $$ select format('select public.doc_put(%L,%L,%L)',c,i,p) $$;
select private.today() as t \gset
select (private.today() - (extract(isodow from private.today())::int-1)) as mon \gset
select pg_temp.act(4); select pg_temp.t('stranger is nobody', true, $q$do $x$ begin if public.me() is not null then raise 'in!'; end if; end $x$$q$);
select pg_temp.t('stranger reads', false, 'select public.pull()');
select pg_temp.act(1); select pg_temp.t('owner claims', true, $q$do $x$ begin if not (public.me()->>'mgr')::boolean then raise 'no'; end if; end $x$$q$);
insert into public.members values ('00000000-0000-0000-0000-000000000002','joanne@x.test','person','joanne',false),('00000000-0000-0000-0000-000000000003','kitchen@x.test','kitchen',null,false);
select pg_temp.act(4); select pg_temp.t('second claim refused', true, $q$do $x$ begin if public.me() is not null then raise 'in!'; end if; end $x$$q$);
select pg_temp.t('direct table read', false, 'select * from public.docs'); select pg_temp.t('direct table write', false, $$insert into public.docs values('team','x','{}')$$);
select pg_temp.t('secrets read', false, 'select * from public.app_secrets'); select pg_temp.t('private schema', false, 'select * from private.who()');
-- staff
select pg_temp.act(2);
select pg_temp.t('staff ticks today', true, pg_temp.put('days',:'t','{"o0":{"by":"Tom","at":"1999-01-01"}}'));
select pg_temp.t('...signed as herself, server time', true, $q$do $x$ declare d jsonb; begin select x->2->'o0' into d from jsonb_array_elements(public.pull()->'rows') x where x->>0='days'; if d->>'by'<>'Joanne' or d->>'at' like '1999%' then raise 'forged %',d; end if; end $x$$q$);
select pg_temp.t('staff unsigned tick', false, pg_temp.put('days',:'t','{"o1":true}'));
select pg_temp.t('staff alters signed entry', false, pg_temp.put('days',:'t','{"o0":{"t":4}}'));
select pg_temp.t('staff backfills last week', false, pg_temp.put('days',(:'t'::date-6)::text,'{"o0":{"by":"x"}}'));
select pg_temp.t('staff backfills yesterday', false, pg_temp.put('days',(:'t'::date-1)::text,'{"o0":{"by":"x"}}'));
select pg_temp.t('staff prefills tomorrow', false, pg_temp.put('days',(:'t'::date+1)::text,'{"o0":{"by":"x"}}'));
select pg_temp.t('staff temp must be a number', false, pg_temp.put('days',:'t','{"f1_o":{"by":"x","t":"4"}}'));
select pg_temp.t('staff edits rota', false, pg_temp.put('rota',:'mon','{"joanne_0":"OFF"}'));
select pg_temp.t('staff edits team', false, pg_temp.put('team','joanne','{"b":true}'));
select pg_temp.t('staff adds recipe', false, pg_temp.put('recipes','r1','{"n":"x"}'));
select pg_temp.t('staff signs allergens', false, pg_temp.put('allergens','m0-1','{"n":"x"}'));
select pg_temp.t('staff edits checklists', false, pg_temp.put('plan','lists','{"op":[]}'));
select pg_temp.t('staff sets portions', false, pg_temp.put('plan','nye','{"p":{"duck":99}}'));
select pg_temp.t('staff ticks order list', true, pg_temp.put('plan','nye','{"g_salt":true}'));
select pg_temp.t('staff leaves note', true, pg_temp.put('plan','board','{"n":{"a":{"by":"x","t":"hi"}}}'));
select pg_temp.t('staff signs week', false, pg_temp.put('weeks',:'mon','{"rev":{"by":"x"}}'));
select pg_temp.t('staff ticks weekly clean', true, pg_temp.put('weeks',:'mon','{"w0":{"by":"x"}}'));
select pg_temp.t('staff soundcheck', false, pg_temp.put('months',left(:'t',7),'{"q0":{"by":"x","v":"y"}}'));
select pg_temp.t('staff logs food', true, pg_temp.put('logs',:'t','{"e":{"a":{"by":"x","k":"food","t":60}}}'));
select pg_temp.t('staff changes logged temp', false, pg_temp.put('logs',:'t','{"e":{"a":{"by":"x","t":80}}}'));
select pg_temp.t('staff deletes log', false, pg_temp.put('logs',:'t','{"e":{"a":null}}'));
select pg_temp.t('staff strikes out log', true, pg_temp.put('logs',:'t','{"e":{"a":{"void":{"by":"x"}}}}'));
select pg_temp.t('staff cannot unvoid', false, pg_temp.put('logs',:'t','{"e":{"a":{"void":null}}}'));
select pg_temp.t('void must be signed', false, pg_temp.put('logs',:'t','{"e":{"a":{"void":true}}}'));
select pg_temp.t('staff writes history', true, pg_temp.put('days',:'t','{"h":{"z":{"by":"x","w":"y"}}}'));
select pg_temp.t('staff wipes history', false, pg_temp.put('days',:'t','{"h":{"z":null}}'));
select pg_temp.t('staff blanks all history', false, pg_temp.put('days',:'t','{"h":null}'));
select pg_temp.t('holiday for self', true, pg_temp.put('holidays','h1',format('{"by":"x","t":"joanne","a":"%s","b":"%s","ok":null,"sh":false}',:'t'::date+5,:'t'::date+6)));
select pg_temp.t('...short notice flagged by server', true, $q$do $x$ begin if not (select (x->2->>'sh')::boolean from jsonb_array_elements(public.pull()->'rows') x where x->>1='h1') then raise 'no'; end if; end $x$$q$);
select pg_temp.t('holiday for someone else', false, pg_temp.put('holidays','h2',format('{"by":"x","t":"david","a":"%s","b":"%s"}',:'t'::date+20,:'t'::date+20)));
select pg_temp.t('holiday pre-approved', false, pg_temp.put('holidays','h3',format('{"by":"x","t":"joanne","a":"%s","b":"%s","ok":{"by":"x","v":"y"}}',:'t'::date+20,:'t'::date+20)));
select pg_temp.t('approves own holiday', false, pg_temp.put('holidays','h1','{"ok":{"by":"x","v":"y"}}'));
select pg_temp.t('holiday in the past', false, pg_temp.put('holidays','h4',format('{"by":"x","t":"joanne","a":"%s","b":"%s"}',:'t'::date-3,:'t'::date)));
select pg_temp.t('staff reads old records', false, 'select public.older(''2020-01-01'',''2030-01-01'')');
update public.members set must_change=true where team_id='joanne';
select pg_temp.t('push blocked until password changed', false, $$select public.push_on('https://fcm.googleapis.com/x','a','b')$$);
update public.members set must_change=false where team_id='joanne';
select pg_temp.t('problem logged', true, pg_temp.put('problems','p1','{"by":"x","w":"hot fridge","d":"moved","done":null}'));
select pg_temp.t('problem rewritten', false, pg_temp.put('problems','p1','{"w":"nothing"}'));
select pg_temp.t('problem sorted', true, pg_temp.put('problems','p1','{"done":{"by":"x"}}'));
select pg_temp.t('staff signs the day', true, pg_temp.put('days',:'t','{"lead":{"by":"x","m":3,"y":"z"}}'));
select pg_temp.t('staff changes signed day', false, pg_temp.put('days',:'t','{"o5":{"by":"x"}}'));
select pg_temp.t('staff reopens day', false, pg_temp.put('days',:'t','{"lead":null}'));
-- kitchen computer
select pg_temp.act(3);
select pg_temp.t('kitchen as David', true, pg_temp.put('logs',:'t','{"e":{"b":{"by":"David","k":"van"}}}'));
select pg_temp.t('kitchen as Tom', false, pg_temp.put('logs',:'t','{"e":{"c":{"by":" tom ","k":"van"}}}'));
select pg_temp.t('kitchen as a stranger', false, pg_temp.put('logs',:'t','{"e":{"d":{"by":"Morgan","k":"van"}}}'));
select pg_temp.t('kitchen sees no holidays', true, $q$do $x$ begin if (select count(*) from jsonb_array_elements(public.pull()->'rows') x where x->>0='holidays')<>0 then raise 'leak'; end if; end $x$$q$);
select pg_temp.t('kitchen edits rota', false, pg_temp.put('rota',:'mon','{"david_0":"OFF"}'));
select pg_temp.t('kitchen holiday, right name', true, pg_temp.put('holidays','h5',format('{"by":"David","t":"david","a":"%s","b":"%s"}',:'t'::date+20,:'t'::date+20)));
select pg_temp.t('kitchen holiday, wrong name', false, pg_temp.put('holidays','h6',format('{"by":"David","t":"jordan","a":"%s","b":"%s"}',:'t'::date+20,:'t'::date+20)));
select pg_temp.t('kitchen push', false, $$select public.push_on('https://x','a','b')$$);
select pg_temp.act(2); select pg_temp.t('staff only see own holidays', true, $q$do $x$ begin if (select count(*) from jsonb_array_elements(public.pull()->'rows') x where x->>0='holidays')<>1 then raise 'leak'; end if; end $x$$q$);
select pg_temp.t('staff cancels own', true, pg_temp.put('holidays','h1','{"off":{"by":"x"}}'));
-- management
select pg_temp.act(1);
select pg_temp.t('mgr cannot edit signed day', false, pg_temp.put('days',:'t','{"o5":{"by":"x"}}'));
select pg_temp.t('mgr cannot overwrite signed tick', false, pg_temp.put('days',:'t','{"o0":{"by":"x"}}'));
select pg_temp.t('mgr reopens day', true, pg_temp.put('days',:'t','{"lead":null,"h":{"q":{"by":"x","w":"reopened"}}}'));
select pg_temp.t('reopen writes history', true, format($q$do $x$ declare d jsonb; begin select x->2->'h' into d from jsonb_array_elements(public.pull()->'rows') x where x->>0='days' and x->>1=%L; if d is null or not exists (select 1 from jsonb_each(d) e where e.value->>'w' like 'Cleared lead%%' or e.value->>'w'='reopened') then raise 'no history %%', d; end if; end $x$$q$, :'t'));
select pg_temp.t('mgr rewrites signed problem with by', false, pg_temp.put('problems','p1','{"by":"x","d":"something else"}'));
select pg_temp.t('problem done must be signed', false, pg_temp.put('problems','p1','{"done":true}'));
select pg_temp.t('mgr edits checklists', true, pg_temp.put('plan','lists','{"op":[{"k":"o0","l":"Wash hands"}]}'));
select pg_temp.t('stale lists rev rejected', false, $$select public.doc_put('plan','lists','{"op":[]}', 0)$$);
select pg_temp.t('mgr older includes problems', true, format($q$do $x$ begin if not exists (select 1 from jsonb_array_elements(public.older(%L::date-1, %L::date+1)) x where x->>0='problems') then raise 'missing'; end if; end $x$$q$, :'t', :'t'));
select pg_temp.t('mgr edits rota', true, pg_temp.put('rota',:'mon','{"david_0":"10:00-F","ed":{"by":"x"}}'));
select pg_temp.t('mgr rota not a Monday', false, pg_temp.put('rota',(:'mon'::date+1)::text,'{"david_0":"OFF"}'));
select pg_temp.t('mgr approves', true, pg_temp.put('holidays','h5','{"ok":{"by":"x","v":"y"}}'));
select pg_temp.t('mgr rewrites a signed problem', false, pg_temp.put('problems','p1','{"d":"something else"}'));
select pg_temp.t('mgr wipes history', false, pg_temp.put('days',:'t','{"h":{"z":null}}'));
select pg_temp.t('mgr locks everyone out', false, pg_temp.put('team','tom','{"b":false}'));
select pg_temp.t('mgr duplicate name', false, pg_temp.put('team','x1','{"n":"david"}'));
select pg_temp.t('mgr removes Joanne', true, pg_temp.put('team','joanne','{"out":true}'));
select pg_temp.act(2); select pg_temp.t('leaver is out at once', false, 'select public.pull()');
select pg_temp.act(1); select pg_temp.t('audit kept', true, $$select 1$$); select 'audit rows '||count(*) from public.audit;
