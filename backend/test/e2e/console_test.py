from playwright.sync_api import sync_playwright
from pathlib import Path
import json
with sync_playwright() as p:
 b=p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--no-sandbox'])
 for width in [380,1180]:
  page=b.new_page(viewport={'width':width,'height':850})
  errors=[]
  page.on('pageerror',lambda err:errors.append(str(err)))
  page.on('console',lambda msg: errors.append(msg.text) if 'violates' in msg.text else None)
  bots=[dict(name='Studio assistant',id=7,username='studio_bot',about='A helper',group_privacy=True,status='active',created_at='2026-12-11'),dict(name='Weather',username='weather_bot',id=9,status='active')]
  fail=[dict(id=778,attempts=20,reason='delivery_failed',failed_at='2026-12-17')]
  def serve(route):
   req=route.request
   path=req.url.split('.test/')[1]
   if path.startswith(('developers/','web/')):
    if path.endswith('/'): path+='index.html'
    f=Path(path.replace('web/','web-client/'))
    if f.exists():return route.fulfill(path=f,headers={'Content-Security-Policy':"default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; frame-ancestors 'none'; base-uri 'none'"})
    return route.fulfill(status=404,body='')
   if not path.startswith('api/'):return route.fulfill(status=404)
   if path=='api/bots/v2/profile.get':
    assert req.headers['x-bot-key']=='hsv_7_dummy' and 'authorization' not in req.headers
    data=dict(ok=True,data={'name':'Studio'})
   else:
    assert req.headers.get('authorization')=='Bearer fake'
    if path=='api/bots' and req.method=='GET':data=bots
    elif path.endswith('/console'):
     data=dict(audience=dict(direct=1040,groups=32,channels=3),daily=[dict(sent=n,day='2026-12-'+str(11+i)) for i,n in enumerate([23,37,21,52,43,68,61])],delivery=dict(pending=4,failed=len(fail)),failures=fail,webhook=True,last_used_at='2026-12-17')
    elif path.endswith('/retry'):fail.clear();data=dict(update_id=789)
    elif path.endswith('/token'):data=dict(token='dummy',classic_token='classic')
    elif path=='api/bots/7' and req.method=='PATCH':
     bots[0].update(req.post_data_json);data=bots[0]
    elif path=='api/bots' and req.method=='POST':
     bots.append(dict(id=10,status='active',**req.post_data_json));data=dict(bot=bots[-1],token='dummy',classic_token='classic')
    else: raise ValueError(path)
   route.fulfill(json=data)
  page.route('**/*',serve)
  page.set_default_timeout(2500)
  page.goto('https://local.test/developers/console/')
  page.screenshot(path=f'/tmp/w{width}.png')
  assert page.locator('#welcome').is_visible()
  page.evaluate("localStorage.setItem('wc_access','fake')")
  page.click('#check');page.wait_for_selector('.chart')
  page.screenshot(path=f'/tmp/d{width}.png')
  def fits():assert page.evaluate('document.body.scrollWidth <= innerWidth')
  fits()
  page.select_option('#bots','9');page.select_option('#bots','7')
  page.click('#inspect');page.click('[data-event]');page.click('#commit');page.wait_for_selector('text=No failed events on record.');fits()
  page.click('[data-tab=api]');page.fill('#key','hsv_7_dummy');page.click('#play button');page.wait_for_selector('text=/.*"Studio".*/');assert not page.input_value('#key');fits()
  page.click('[data-tab=settings]');page.fill('#name','Updated');page.click('#profile button');page.wait_for_selector('text=Profile saved.');fits()
  page.click('#rotate');page.fill('#confirm','@studio_bot');page.click('#commit');page.wait_for_selector('#v2');page.click('#cancel')
  page.click('#create');page.fill('#newName','Fresh');page.fill('#username','freshbot');page.click('#commit');page.wait_for_selector('#v2');page.click('#cancel');page.wait_for_selector('.chart')
  assert page.input_value('#bots')=='10'
  page.evaluate("localStorage.clear();dispatchEvent(new StorageEvent('storage'))")
  assert page.locator('#welcome').is_visible() and not page.locator('#content').inner_text()
  assert not errors,errors
  print(width,'PASS')
