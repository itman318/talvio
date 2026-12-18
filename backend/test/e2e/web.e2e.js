/* Web client against a running server, in a real browser (Playwright/Chromium):
 * QR login approved from "the phone" (API) → chat list → send → live message from the other user.
 *   BASE=http://localhost:4000 OUT=../ci-backend node test/e2e/web.e2e.js
 */
const { chromium } = require('playwright');

const BASE = process.env.BASE || 'http://localhost:4000';
const OUT = process.env.OUT || '.';

/** Polls a check in the page with page.evaluate: waitForFunction needs eval, which the pages' CSP refuses. */
async function waitUntil(page, fn, timeout = 15000) {
  const end = Date.now() + timeout;
  for (;;) {
    if (await page.evaluate(fn).catch(() => false)) return;
    if (Date.now() > end) throw new Error(`timed out after ${timeout} ms waiting for ${fn.toString().slice(0, 80)}`);
    await new Promise((r) => setTimeout(r, 200));
  }
}

async function call(method, path, body, token) {
  const res = await fetch(BASE + '/api' + path, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error(`${method} ${path} → ${res.status} ${JSON.stringify(data)}`);
  return data;
}

async function login(phone, first) {
  const r = await call('POST', '/auth/otp/request', { phone });
  const t = await call('POST', '/auth/otp/verify', { phone, code: r.dev_code, device: { name: 'web-e2e' } });
  await call('PATCH', '/me', { first_name: first }, t.access_token);
  const me = await call('GET', '/me', null, t.access_token);
  return { token: t.access_token, id: me.id };
}

(async () => {
  const me = await login('+923007770001', 'Web');
  const friend = await login('+923007770002', 'Hina');
  await call('POST', `/contacts/${friend.id}`, {}, me.token);
  const chat = await call('POST', '/chats/private', { user_id: me.id }, friend.token);
  await call('POST', `/chats/${chat.id}/messages`, { text: 'Web pe aa gaye?' }, friend.token);

  const browser = await chromium.launch();
  const webContext = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  const page = await webContext.newPage();
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push(m.text());
  });
  let qrToken;
  page.on('response', async (r) => {
    if (r.url().endsWith('/api/auth/qr') && r.request().method() === 'POST') qrToken = (await r.json().catch(() => ({}))).token;
  });

  await page.goto(BASE + '/web/');
  await waitUntil(page, () => !!document.querySelector('.qr-status')?.textContent.includes('Scan'), 20000);
  await page.screenshot({ path: `${OUT}/web-1-login.png` });
  if (!qrToken) throw new Error('QR token not captured');
  await call('POST', '/auth/qr/scan', { token: qrToken }, me.token);
  await call('POST', '/auth/qr/approve', { token: qrToken }, me.token);

  await page.waitForSelector('.tile:has-text("Hina")', { timeout: 30000 });
  await page.click('.tile:has-text("Hina")');
  await page.waitForSelector('.bubble:has-text("Web pe aa gaye?")', { timeout: 15000 });
  await page.fill('textarea', 'Haan, web se likh raha hoon');
  await page.keyboard.press('Enter');
  await page.waitForSelector('.row.mine .bubble:has-text("Haan, web se likh raha hoon")', { timeout: 15000 });

  // live delivery over the real Socket.IO connection
  await call('POST', `/chats/${chat.id}/messages`, { text: 'Live message 🔴' }, friend.token);
  await page.waitForSelector('.bubble:has-text("Live message")', { timeout: 15000 });
  // new message types: sticker, contact card, live location, disappearing-messages notice
  const packs = await call('GET', '/stickers/packs', null, friend.token);
  const freePack = packs.find((p) => !p.is_premium);
  const sticker = freePack && freePack.stickers[0];
  if (!sticker) throw new Error('no official sticker pack');
  await call('POST', `/chats/${chat.id}/messages`, { type: 'sticker', sticker_id: sticker.id }, friend.token);
  await call('POST', `/chats/${chat.id}/messages`, { type: 'contact', contact: { name: 'Ali Raza', phone: '+923001234567' } }, friend.token);
  await call('POST', `/chats/${chat.id}/messages`, { type: 'location', location: { lat: 30.4697, lng: 70.9669, live_minutes: 15 } }, friend.token);
  await call('POST', `/chats/${chat.id}/messages`, { text: 'Fox time \uE901' }, friend.token);
  await call('PUT', `/chats/${chat.id}/disappearing`, { seconds: 86400 }, friend.token);
  await page.waitForSelector('.bubble.bare img.sticker', { timeout: 15000 });
  await page.waitForSelector('.contact:has-text("Ali Raza")', { timeout: 15000 });
  await page.waitForSelector('.bubble img.tali[title="love"]', { timeout: 15000 });
  await page.waitForSelector('.loc:has-text("Live location")', { timeout: 15000 });
  await page.waitForSelector('.sys:has-text("disappearing messages (24 hours)")', { timeout: 15000 });
  await waitUntil(page, () => { const i = document.querySelector('img.sticker'); return !!(i && i.complete && i.naturalWidth > 0); }, 15000);
  await page.screenshot({ path: `${OUT}/web-2-chat.png` });

  // a stranger's message waits in "Message requests"
  const stranger = await login('+923007770003', 'Stranger');
  const sc = await call('POST', '/chats/private', { user_id: me.id }, stranger.token);
  await call('POST', `/chats/${sc.id}/messages`, { text: 'Hello from a stranger' }, stranger.token);
  await page.waitForSelector('.requests-row:has-text("Message requests")', { timeout: 15000 });
  if (await page.$('.tile:has-text("Stranger")')) throw new Error('request shown in the main chat list');
  await page.click('.requests-row');
  await page.click('.tile:has-text("Stranger")');
  await page.waitForSelector('.request-bar button:has-text("Accept")', { timeout: 15000 });
  await page.click('.request-bar button:has-text("Accept")');
  await page.waitForSelector('textarea', { timeout: 15000 });

  const r = await call('GET', `/chats/${chat.id}/messages`, null, friend.token);
  const list = Array.isArray(r) ? r : r.messages || [];
  if (!list.some((m) => m.text === 'Haan, web se likh raha hoon')) throw new Error('message sent from web did not reach the other user');

  // Use the web session in a second tab. Never put credentials in the test
  // output, screenshots or URLs.
  const consoleTab = await webContext.newPage();
  consoleTab.on('pageerror', e => errors.push(e.message));
  consoleTab.setDefaultTimeout(12000);
  await consoleTab.setViewportSize({ width: 380, height: 820 });
  await consoleTab.goto(BASE + '/developers/console/');
  await consoleTab.click('#create');
  await consoleTab.fill('#newName', 'Example Assistant');
  await consoleTab.fill('#username', 'web_console_check_bot');
  await consoleTab.click('#commit');
  const nativeKey = await consoleTab.inputValue('#v2');
  await consoleTab.click('#cancel');
  await consoleTab.waitForSelector('.chart .day');
  if (await consoleTab.locator('.day').count() !== 7) throw Error('Incomplete console history');
  if (await consoleTab.evaluate(() => document.documentElement.scrollWidth > innerWidth)) throw Error('Console overflow');
  await consoleTab.screenshot({ path: `${OUT}/web-console-mobile.png`, fullPage: true });
  await consoleTab.click('[data-tab=api]');
  await consoleTab.fill('#key', nativeKey);
  await consoleTab.click('#play button');
  await consoleTab.locator('#response').filter({ hasText: 'web_console_check_bot' }).waitFor();
  if (await consoleTab.inputValue('#key')) throw Error('Playground retained the API key');
  await consoleTab.click('[data-tab=settings]');
  await consoleTab.click('#limited');
  await consoleTab.click('#commit');
  const limited = await consoleTab.inputValue('#limitedKey');
  await consoleTab.click('#cancel');
  await consoleTab.click('[data-tab=api]');
  const launch = await call('POST', '/bots/' + nativeKey.split('_')[1] + '/web-app', {}, me.token);
  await require('./sdk_drive.cjs')({ base: BASE, key: nativeKey, limited, raw: launch.init_data, user: me.id });
  await consoleTab.fill('#key', limited);
  await consoleTab.click('#play button');
  await consoleTab.locator('#response').filter({ hasText: 'web_console_check_bot' }).waitFor();
  await consoleTab.click('[data-tab=settings]');
  await consoleTab.fill('#about', 'Console integration check');
  await consoleTab.click('#profile button');
  await consoleTab.waitForSelector('#notice:has-text("Profile saved")');
  await consoleTab.setViewportSize({ width: 1280, height: 820 });
  await consoleTab.click('[data-tab=overview]');
  await consoleTab.waitForSelector('.chart');
  await consoleTab.screenshot({ path: `${OUT}/web-console-desktop.png` });
  await consoleTab.click('#inspect');
  await consoleTab.waitForSelector('text=No failed events on record.');
  await consoleTab.setViewportSize({ width: 380, height: 820 });
  await consoleTab.click('[data-tab=apps]');
  await consoleTab.fill('#appUrl', 'https://example.com/launch');
  await consoleTab.click('#mini button');
  await consoleTab.waitForSelector('#notice:has-text("Mini App menu saved")');
  await consoleTab.screenshot({ path: OUT + '/web-apps.png', fullPage:true });
  await consoleTab.goto(BASE + '/developers/store/');
  await consoleTab.fill('#query','phase3_store_test');
  await consoleTab.click('#search button');
  await consoleTab.waitForSelector('#note:has-text("No verified bots found")');
  if (await consoleTab.evaluate(() => document.documentElement.scrollWidth > innerWidth)) throw Error('Store overflow');
  await consoleTab.screenshot({ path: OUT + '/web-store.png', fullPage:true });
  const demoBill = {id:'00000000-0000-4000-8000-000000000001',status:'pending',bot:'example_bot',recipient:'demo',
    reference:'Workshop-01',amount:20,title:'Example workshop',expires_at:new Date(Date.now()+1800000).toISOString()};
  let payments = 0;
  await consoleTab.route('**/api/bots/invoices/**', async route => {
    if (route.request().method() === 'POST') {
      payments++;
      if (route.request().postDataJSON().amount !== 20) throw Error('Wrong confirmation amount');
      demoBill.status = 'paid';
      demoBill.paid_at = new Date().toISOString();
    }
    await route.fulfill({json:demoBill});
  });
  await consoleTab.goto(BASE + '/developers/store/#pay=' + demoBill.id);
  await consoleTab.click('#review');
  await consoleTab.click('#cancel');
  if (payments) throw Error('Payment before confirmation');
  await consoleTab.click('#review');
  await consoleTab.screenshot({ path: OUT + '/web-checkout-demo.png' });
  await consoleTab.click('#pay');
  await consoleTab.waitForSelector('#note:has-text("Payment complete")');
  if (payments !== 1) throw Error('Wrong payment count');
  await consoleTab.goto(BASE + '/developers/#academy');
  await consoleTab.waitForSelector('#academy');
  console.log('PASS Mini App menu, mobile store search and Academy');
  await consoleTab.close();
  console.log('PASS developer console: web session, create, analytics, v2 profile, settings and delivery');

  // second browser: log in with an email code
  const ctx2 = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  const p2 = await ctx2.newPage();
  p2.on('pageerror', (e) => errors.push(e.message));
  await p2.goto(BASE + '/web/');
  await p2.click('.tabs button:has-text("Email")');
  await p2.fill('input[type=email]', 'web.mail@hushavia.test');
  await p2.click('button:visible:has-text("Send code")');
  await waitUntil(p2, () => /code: \d{6}/.test(document.body.innerText), 15000);
  const devCode = (await p2.evaluate(() => document.body.innerText.match(/code: (\d{6})/)[1]));
  await p2.fill('input[inputmode=numeric]:visible', devCode);
  await p2.click('button:visible:has-text("Log in")');
  await p2.waitForSelector('input[placeholder="First name"]', { timeout: 15000 });
  await p2.fill('input[placeholder="First name"]', 'Mail');
  await p2.click('button:has-text("Continue")');
  // an email account is asked for its phone number (kept unverified while SMS isn't available)
  await p2.waitForSelector('h1:has-text("Your phone number")', { timeout: 15000 });
  await p2.fill('input[type=tel]', '0300 7770099');
  p2.once('dialog', (d) => d.accept());
  await p2.click('button:has-text("Continue")');
  await p2.waitForSelector('.chat-list', { timeout: 15000 });
  await p2.screenshot({ path: `${OUT}/web-3-email-login.png` });

  // An expired access token and a temporary refresh outage must retain the
  // browser session so that a reload can recover without a new login.
  const savedRefresh = await page.evaluate(() => {
    localStorage.setItem('wc_access', 'expired-access-token');
    return localStorage.getItem('wc_refresh');
  });
  if (!savedRefresh) throw new Error('expected a saved browser session');
  let failedRefreshes = 0;
  await page.route('**/api/auth/refresh', (route) => {
    failedRefreshes++;
    return route.fulfill({ status: 503, json: { error: { code: 'unavailable', message: 'Try again' } } });
  });
  // Expected 503 and 401 responses are logged by Chromium during this scenario.
  const unexpectedBeforeOutage = errors.slice();
  await page.reload();
  await page.waitForSelector('.chat-list', { timeout: 15000 });
  if (!failedRefreshes || await page.evaluate(() => localStorage.getItem('wc_refresh')) !== savedRefresh) {
    throw new Error('temporary refresh failure discarded the browser session');
  }
  await page.unroute('**/api/auth/refresh');
  await page.reload();
  await page.waitForSelector('.tile:has-text("Hina")', { timeout: 15000 });
  errors.splice(0, errors.length, ...unexpectedBeforeOutage, ...errors.slice(unexpectedBeforeOutage.length)
    .filter((e) => !/status of (401|503)/.test(e)));

  const usingSocket = await page.evaluate(() => !!(window.io && document.querySelector('script[src*="socket.io"]')));
  await browser.close();
  const bad = errors.filter((e) => !/favicon|ERR_ABORTED/.test(e));
  console.log(`PASS web client: QR login, open chat, send, live receive (socket.io: ${usingSocket}), sticker/contact/live location/disappearing, message requests, email-code login + profile, recovery after refresh outage`);
  if (bad.length) {
    console.log('Browser errors:\n' + bad.join('\n'));
    process.exit(1);
  }
})().catch((e) => {
  console.log('FAIL web client:', e.message);
  process.exit(1);
});
