import json,subprocess,time,datetime as dt,os,urllib.request
from playwright.sync_api import sync_playwright
os.makedirs('tests/out',exist_ok=True)
def sql(q): return subprocess.run(['psql','-h','/tmp','-p','5499','-U','postgres','-qtA','-v','ON_ERROR_STOP=1'],input=q,text=True,capture_output=True,check=True).stdout.strip()
subprocess.run(['bash','tests/db.sh'],check=True); sql("insert into auth.users(email,pw) values('tom@x.test','tompass99'),('nobody@x.test','nobody123'); insert into public.app_secrets values('owner','{\"email\":\"tom@x.test\",\"team_id\":\"tom\"}')")
sql("""insert into docs(col,id,data,rev) select 'days',(private.today()-n)::text,jsonb_build_object('d',(private.today()-n)::text,'o0',jsonb_build_object('by','Jordan','at',(private.today()-n)||'T09:00:00.000Z'),'f1_o',jsonb_build_object('by','Jordan','at',(private.today()-n)||'T09:00:00.000Z','t',4)),nextval('private.rev') from generate_series(1,150) n;
insert into docs(col,id,data,rev) values('days','2026-08-03','{"d":"2026-08-03","o0":{"by":"Jordan","at":"2026-08-03T23:30:00.000Z"}}',nextval('private.rev')) on conflict(col,id) do update set data=excluded.data;""")
srv=subprocess.Popen(['node','tests/server.mjs'],stdout=subprocess.PIPE); srv.stdout.readline(); U='http://localhost:8787/'; get=lambda p:json.load(urllib.request.urlopen(U+p))
T=dt.date.fromisoformat(sql('select private.today()')); er=[]; bad=[]
def ck(n,ok,x=''): print(('ok   ' if ok else 'FAIL ')+n,x if not ok or x else ''); ok or bad.append(n)
try:
  with sync_playwright() as p:
    b=p.chromium.launch()
    def mk(w=390,h=844,ua=None):
        g=b.new_context(viewport=dict(width=w,height=h),timezone_id='Europe/London').new_page(); g.on('pageerror',lambda e:er.append(str(e))); g.on('console',lambda m:er.append(m.text) if m.type=='error' and 'Failed to load' not in m.text and 'fonts.' not in m.text else None); g.goto(U); g.wait_for_selector('#gf'); return g
    def login(g,e,pw): g.fill('#ge',e); g.fill('#gp',pw); g.click('#gf button')
    nav=lambda g,k:(g.click(f'#nav [data-k={k}]'),g.wait_for_timeout(120)); sub='#df button.b:not([type])'; who=lambda g:g.inner_text('#who')
    t=mk(); t.screenshot(path='tests/out/1.png'); login(t,'tom@x.test','wrong'); t.wait_for_timeout(300); ck('wrong password',t.inner_text('#gx')=='Wrong email or password.')
    login(t,'nobody@x.test','nobody123'); t.wait_for_timeout(500); ck('real login, not on team',"on the team" in t.inner_text('#gx'),t.inner_text('#gx'))
    login(t,'tom@x.test','tompass99'); t.wait_for_selector('.pr'); ck('owner in',who(t)=='Tom (mgmt)')
    nav(t,'office'); t.click('.seg [data-k=team]'); t.wait_for_timeout(400); t.click('[data-a=mate][data-i=joanne]'); t.fill('#ml','Joanne@x.test'); t.click('[data-a=lnew]'); t.wait_for_selector('text=Write this down'); jp=t.inner_text('#df .bx span'); t.screenshot(path='tests/out/2.png'); t.click('#df .b:not([type])')
    t.click('[data-a=klog]'); t.fill('#ml','kitchen@x.test'); t.click('[data-a=lnew]'); t.wait_for_selector('text=Write this down'); kp=t.inner_text('#df .bx span'); t.click(sub); t.wait_for_timeout(300)
    ck('no-login flags',t.locator('text=no login').count()==7,t.locator('text=no login').count())
    j=mk(); login(j,'joanne@x.test',jp); j.wait_for_selector('text=Pick your own password'); j.keyboard.press('Escape'); ck('cannot skip password',j.evaluate('dlg.open')); j.fill('#p1','short'); j.fill('#p2','short'); j.click(sub); ck('short refused','8 characters' in j.inner_text('#pe')); j.fill('#p1','joanne-own-1'); j.fill('#p2','joanne-own-1'); j.click(sub); j.wait_for_selector('.pr',timeout=8000); ck('Joanne in',who(j)=='Joanne')
    j.click('[data-k=o0].tk'); j.wait_for_timeout(400); ck('tick saved as her',"Joanne" in sql(f"select data->'o0' from docs where col='days' and id='{T}'")); t.click('#nav [data-k=today]'); t.wait_for_timeout(5600); ck('shows on Tom\'s phone',t.locator('.dn').count()==1)
    ck('no Office for staff',j.locator('#nav [data-k=office]').count()==0); j.evaluate("document.querySelector('#main').insertAdjacentHTML('beforeend','<button data-a=nav data-k=office id=zz>x</button>');zz.click()"); j.wait_for_timeout(100); ck('forcing it lands on Today',j.locator('.pr').count()==1)
    nav(j,'rota'); ck('rota view only',j.locator('button[data-a=rc]').count()==0 and j.locator('.pal').count()==0)
    a=T+dt.timedelta(3); j.click('[data-a=hol]'); j.click(sub); j.wait_for_timeout(100); ck('messages show above forms',j.evaluate("(()=>{const r=toast.getBoundingClientRect(),e=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);return toast.matches(':popover-open')&&getComputedStyle(toast).display!='none'&&r.width>50&&r.bottom<=innerHeight})()")); j.fill('#ha',str(a)); j.fill('#hb',str(a+dt.timedelta(1))); j.dispatch_event('#hb','input'); ck('2 week prompt','Please inform management' in j.inner_text('#hv')); j.check('#hc')
    sql("insert into push_subs select 'https://fcm.googleapis.com/tom',user_id,'a','b' from members where team_id='tom'; insert into push_subs select 'https://fcm.googleapis.com/dead',user_id,'a','b' from members where team_id='tom'; insert into push_subs select 'https://fcm.googleapis.com/jo',user_id,'a','b' from members where team_id='joanne'")
    j.click(sub); j.wait_for_timeout(800); S=get('_sent'); ck('management alerted',len(S)==2 and S[0][1]['title']=='Joanne wants time off' and '2 weeks' in S[0][1]['body'],S); ck('dead phone tidied',sql("select count(*) from push_subs")=='2')
    t.wait_for_timeout(5600); ck('badge',t.locator('.bdg').count()==1); nav(t,'office'); t.click('.seg [data-k=hols]'); t.click('[data-a=hyes]'); t.wait_for_timeout(1200); S=get('_sent'); ck('Joanne alerted',S[-1][0].endswith('/jo') and S[-1][1]['title']=='Time off approved',S[-1]); ck('on rota','HOL' in sql(f"select string_agg(data::text,'') from docs where col='rota'"))
    j.wait_for_timeout(5600); ck('Joanne sees yes','Approved' in j.inner_text('.en'))
    r=j.evaluate("(async()=>{const o=[];for(const [p,d] of [['rota/2026-12-21',{joanne_0:'OFF'}],['team/joanne',{b:true}],['plan/lists',{op:[]}]]){try{const x=await claude.use('db');await x.put(p,d);o.push('GOT IN')}catch(e){o.push(e.message)}}try{o.push((await JK.fn('list')).logins?'GOT IN':'')}catch(e){o.push(e.message)}return o})()"); ck('bypassing the screen fails','GOT IN' not in r,r)
    nav(t,'rota'); t.click('[data-a=br][data-k="10:00-F"]'); [t.click(f'[data-a=rc][data-i={x}]') for x in('david','jordan')]; t.wait_for_timeout(1200); ck('rota edit','10:00-F' in sql("select string_agg(data::text,'') from docs where col='rota'"))
    n0=len(get('_sent')); t.click('[data-a=rpub]'); t.wait_for_timeout(900); S=get('_sent'); ck('rota alert to team, not Tom',len(S)==n0+1 and S[-1][0].endswith('/jo') and "rota's up" in S[-1][1]['title'],S[n0:]); nav(j,'rota'); j.wait_for_timeout(5600); ck('Joanne sees her shifts','Your shifts' in j.inner_text('.in')); j.screenshot(path='tests/out/3.png')
    # kitchen computer
    k=mk(1366,768); login(k,'kitchen@x.test',kp); k.wait_for_selector('.pr'); k.click('[data-k=o1].tk'); k.wait_for_timeout(100); ck('names, no managers','Tom' not in k.inner_text('.nm')); ck('kitchen name not stored',k.evaluate("JSON.parse(localStorage.jk_ui||'{}').who||''")==''); k.click('.nm [data-n=David]'); k.wait_for_timeout(400); ck('ticked as David','David' in sql(f"select data->'o1' from docs where col='days' and id='{T}'")); ck('kitchen cannot change password',k.evaluate("JK.fn('password',{password:'abcdefgh'}).then(()=>false,()=>true)")); nav(k,'log'); k.click('[data-a=food]'); k.wait_for_selector('#ft'); ck('food temp has +/-',k.locator('#fg').count()==1); k.click('[data-a=shut]')
    nav(k,'office'); k.screenshot(path='tests/out/4.png'); k.click('[data-a=mgo]'); k.fill('#me','joanne@x.test'); k.fill('#p1','joanne-own-1'); k.click(sub); k.wait_for_timeout(600); ck('staff cannot elevate',"isn't management" in k.inner_text('#pe')); k.fill('#me','tom@x.test'); k.fill('#p1','tompass99'); k.click(sub); k.wait_for_timeout(1000); ck('Tom on kitchen pc',who(k)=='Tom (mgmt)' and 'Office' in k.inner_text('h1')); k.wait_for_timeout(300); k.screenshot(path='tests/out/5.png')
    k.reload(); k.wait_for_selector('.pr,.in'); k.wait_for_timeout(500); ck('refresh drops Tom, keeps kitchen',who(k)=='Who are you?',who(k)); nav(k,'office'); k.click('[data-a=mgo]'); k.fill('#me','tom@x.test'); k.fill('#p1','tompass99'); k.click(sub); k.wait_for_timeout(900)
    k.evaluate('Date.__n=Date.now;Date.now=()=>Date.__n()+400000'); k.wait_for_timeout(16500); ck('idle logout','Management only' in k.inner_text('h1') and who(k)=='Who are you?',who(k)); k.evaluate('Date.now=Date.__n')
    # every tab, excel
    nav(t,'office'); t.click('.seg [data-k=now]'); t.wait_for_timeout(600); t.screenshot(path='tests/out/7.png')
    with t.expect_download() as d: t.click('[data-a=xl][data-p=eho]')
    d.value.save_as('tests/out/eho.xlsx')
    with t.expect_download() as d: nav(t,'office'); t.click('.seg [data-k=days]'); t.wait_for_timeout(300); t.click('[data-a=xl][data-p=all]')
    d.value.save_as('tests/out/all.xlsx'); import openpyxl; w=openpyxl.load_workbook('tests/out/all.xlsx'); D=[x[0] for x in w['Summary'].iter_rows(min_row=5,values_only=True) if isinstance(x[0],dt.datetime)]; ck('Excel has all 151 days',len(D)==151,len(D)); w=openpyxl.load_workbook('tests/out/eho.xlsx'); D=[x[0] for x in w['Summary'].iter_rows(min_row=5,values_only=True) if isinstance(x[0],dt.datetime)]; menus=[r[1] for r in w['Allergens'].iter_rows(min_row=2,values_only=True)]; train_hd=[c.value for c in w['Training'][1]]; months=len({r[0] for r in w['Soundcheck'].iter_rows(min_row=2,values_only=True) if r[0]}); ck('inspection file: 92 days, allergens, training',len(D)==92 and w['Allergens'].max_row>=114 and w['Training'].max_row>8,(len(D),w.sheetnames)); ck('allergen menu titles filled',menus and all(menus),menus[:3]); ck('training has Active/Left', 'Status' in train_hd, train_hd); ck('soundcheck covers 12 months', months>=12, months); ck('backup noted',sql("select count(*) from docs where col='plan' and id='backup'")=='1')
    for g,w,h in [(t,320,568),(t,390,844),(t,820,1180),(t,1920,1080),(j,360,740)]:
        g.set_viewport_size(dict(width=w,height=h)); o=[]
        for v in ['today','cook','clean','log','rota']+(['office'] if g is t else []):
            nav(g,v)
            for s in g.eval_on_selector_all('.seg button','e=>e.map(x=>x.dataset.k)') or [None]:
                if s: g.click(f'.seg [data-k={s}]'); g.wait_for_timeout(30)
                if g.evaluate('document.documentElement.scrollWidth-innerWidth')>0: o.append((v,s))
        ck(f'fits {w}x{h}',not o,o or '')
    # a change of name and powers takes hold without logging out
    nav(t,'office'); t.click('.seg [data-k=team]'); t.wait_for_timeout(400); t.click('[data-a=mate][data-i=joanne]'); t.wait_for_timeout(200); ck('login box filled','joanne@x.test' in t.inner_text('#lb')); t.fill('#mn','Jo'); t.check('#mb'); t.click(sub); j.wait_for_timeout(6500); ck('promoted live',who(j)=='Jo (mgmt)' and j.locator('#nav [data-k=office]').count()==1,who(j)); t.click('[data-a=mate][data-i=joanne]'); t.fill('#mn','Joanne'); t.uncheck('#mb'); t.click(sub); j.wait_for_timeout(6500); ck('and back',who(j)=='Joanne',who(j))
    # signal
    nav(j,'log'); j.click('[data-a=prob]'); j.fill('#pw','Oven sulking'); j.fill('#pd','Switched to the other one'); get('_down?1'); j.click('#df button.b:not([type])'); j.wait_for_timeout(700); ck('failed save keeps the form',j.evaluate('dlg.open') and 'Oven sulking' in j.input_value('#pw')); get('_down?0'); j.click('#df button.b:not([type])'); j.wait_for_timeout(800); ck('retry saves the problem',not j.evaluate('dlg.open'))
    nav(j,'today'); get('_down?1'); j.click('[data-k=o3].tk'); j.wait_for_timeout(700); ck('offline tick owns up','NOT SAVED' in j.inner_text('#toast') and 'dn' not in (j.locator('li:has([data-k=o3])').get_attribute('class') or '')); j.wait_for_timeout(10500); ck('no signal banner','No signal' in j.inner_text('#net')); j.reload(); j.wait_for_timeout(1500); ck('offline open waits, not logged out','No signal' in j.inner_text('#net') and j.locator('#gf').count()==0); get('_down?0'); j.wait_for_selector('.pr',timeout=9000); ck('comes back by itself',who(j)=='Joanne')
    # leaver
    nav(t,'office'); t.click('.seg [data-k=team]'); t.wait_for_timeout(300); t.click('[data-a=mate][data-i=joanne]'); t.check('#mo'); t.click(sub); j.wait_for_timeout(6500); ck('leaver is out',j.locator('#gf').count()==1 and 'logged out' in j.inner_text('#gx'))
    t.click('#who'); t.wait_for_timeout(200); t.screenshot(path='tests/out/6.png'); t.click('[data-a=out]'); t.wait_for_selector('#gf'); ck('log out',t.evaluate("localStorage.jk_sess")==None)
    ck('no page errors',not er,er)
finally: srv.kill()
print('FAILED',bad) if bad else print('ALL GOOD')
