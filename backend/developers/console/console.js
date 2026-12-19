'use strict';
const $ = id => document.getElementById(id);
const esc = x => String(x ?? '').replace(/[&<>"']/g, c => ({ '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;' })[c]);
const date = x => x ? new Date(x).toLocaleString() : 'Never';
const fmt = n => Number(n).toLocaleString();
const modal = $('modal');
let session, selected, tab = 'overview', version = 0, busy = false;
function token() {
  try { return localStorage.getItem('wc_access'); } catch { return null; }
}
function reset(message) {
  version++;
  session = selected = null;
  tab = 'overview';
  modal.close();
  $('dialogBody').replaceChildren();
  $('content').replaceChildren();
  $('bots').replaceChildren();
  $('welcome').hidden = false;
  $('desk').hidden = true;
  $('session').textContent = message;
}
async function request(path, body, key, method) {
  const current = session;
  if (!current || token() !== current) throw Error('Session changed. Reopen the console.');
  const r = await fetch('/api/' + path, {
    method: method || (body ? 'POST' : 'GET'),
    headers: { ...(key ? { 'X-Bot-Key': key } : { Authorization: 'Bearer ' + current }), 'Content-Type':'application/json' },
    body: body && JSON.stringify(body), cache:'no-store', redirect:'error', signal:AbortSignal.timeout(20000),
  });
  if (current !== session || token() !== current) throw Error('Session changed.');
  if (r.status === 401 && !key) reset('Open Hushavia Web to renew your session, then return here.');
  const result = await r.json();
  if (!r.ok) throw Error(result.error?.message || result.message || 'Request failed. Try again.');
  return result;
}
function notice(text, error = false) {
  $('notice').className = error ? 'error' : '';
  $('notice').textContent = text;
}
function dialog(html) {
  $('dialogBody').innerHTML = html;
  if (!modal.open) modal.showModal();
  $('cancel').onclick = () => modal.close();
}
modal.onclose = () => { if (!modal.open) $('dialogBody').replaceChildren(); };
modal.oncancel = e => { if (busy) e.preventDefault(); };
const cancel = '<button id="cancel" type="button">Cancel</button>';
function form(title, fields, action, save) {
  dialog(`<form id="edit"><h2 id="dialogTitle">${title}</h2>${fields}<p id="problem" role="alert" class="error"></p>
    <div class="actions">${cancel}<button id="commit" class="primary">${action}</button></div></form>`);
  $('edit').onsubmit = async e => {
    e.preventDefault();
    if (busy) return;
    busy = true;
    const controls = [$('commit'), $('cancel')];
    controls.forEach(el => { el.disabled = true; });
    try { await save(); }
    catch (err) { if ($('problem')) $('problem').textContent = err.message; }
    finally { controls.forEach(el => { el.disabled = false; }); busy = false; }
  };
}
function showKeys(r) {
  dialog(`<h2 id="dialogTitle">Save your credentials</h2><p>These two formats share one secret. Store it privately now. You cannot reveal it again.</p>
    <label class="field">Hushavia v2 key<input type="password" readonly autocomplete="off" id="v2"></label>
    <label class="field">Classic token<input type="password" readonly autocomplete="off" id="classic"></label>
    <label class="check"><input type="checkbox" id="reveal">Show credentials</label>
    <div class="actions"><button class="primary" id="cancel">Done</button></div>`);
  $('v2').value = r.token;
  $('classic').value = r.classic_token;
  $('reveal').onchange = () => {
    for (const id of ['v2','classic']) $(id).type = $('reveal').checked ? 'text' : 'password';
  };
}
$('create').onclick = () => form('Create a bot', `<label class="field">Display name<input id="newName" required maxlength="64" placeholder="Studio Assistant"></label>
  <label class="field">Username<input id="username" required maxlength="32" placeholder="studio_assistant_bot"></label>
  <small>Start with a letter and end with bot. Use letters, numbers and underscores.</small>`, 'Create bot', async () => {
    const result = await request('bots', {name:$('newName').value.trim(), username:$('username').value.trim()});
    showKeys(result);
    tab = 'overview';
    await start(result.bot.id);
  });
function rotate() {
  const bot = selected;
  form('Rotate credentials?', `<p>Both keys for @${esc(bot.username)} will stop working immediately. Update any running services with the new key.</p>
    <label class="check"><input type="checkbox" id="disconnect">Also disconnect webhook</label>
    <label class="field">Type @${esc(bot.username)} to confirm<input required id="confirm" autocomplete="off"></label>`, 'Rotate keys', async () => {
    if ($('confirm').value.trim() !== '@' + bot.username) throw Error('Enter the exact username including @.');
    showKeys(await request('bots/' + bot.id + '/token', {disconnect_webhook:$('disconnect').checked}));
    await start(bot.id);
  });
}
async function start(id) {
  if (!token()) return reset('Sign in to Hushavia Web in this browser, then return here.');
  if (session && session !== token()) reset('Checking your new session…');
  session = token();
  const stamp = ++version;
  try {
    const bots = await request('bots');
    if (stamp !== version) return;
    $('welcome').hidden = true;
    $('desk').hidden = false;
    $('empty').hidden = !!bots.length;
    $('workspace').hidden = !bots.length;
    $('bots').replaceChildren(...bots.map(b => new Option(b.name + '  ·  @' + b.username, b.id)));
    const pick = () => {
      selected = bots.find(b => String(b.id) === $('bots').value);
      $('status').className = selected.status === 'active' ? 'badge' : 'badge off';
      $('status').textContent = selected.status === 'active' ? '● Active' : selected.status;
      render();
    };
    $('bots').onchange = pick;
    if (bots.some(b => b.id === id)) $('bots').value = id;
    if (bots.length) pick();
    else { selected = null; $('content').replaceChildren(); }
  } catch (e) {
    if (stamp !== version) return;
    if ($('desk').hidden) $('session').textContent = e.message;
    else notice(e.message, true);
  }
}
const row = (label, value) => `<div class="row"><span class="muted">${esc(label)}</span><b>${esc(value)}</b></div>`;
const card = (label, n) => `<div class="panel"><small>${label}</small><b>${fmt(n)}</b></div>`;
function dashboard(s, stamp) {
  const b = selected;
  const path = 'bots/' + b.id;
  const percent = Number(s.issued) ? Math.round(100 * s.paid / s.issued) + '%' : '—';
  $('content').innerHTML = `<div class="stats">${card('Messages sent',s.sent)}${card('Chats reached',s.reached)}${card('Mini App launches',s.launches)}${card('Data submissions',s.submissions)}</div>
    <div class="split"><form class="panel" id="mini"><h2>Mini App</h2><p>Set the page that opens from your bot’s menu. Clear the URL to remove it.</p>
    <label class="field">App URL<input type="url" id="appUrl" maxlength="500" placeholder="https://example.com/app" value="${esc(b.menu_url)}"></label>
    <div class="actions"><button class="primary">Save menu</button><a href="/developers/#sdk">Login guide ↗</a></div></form>
    <section class="panel"><h2>Coin invoices</h2>${row('Issued',fmt(s.issued))}${row('Paid',fmt(s.paid))}${row('Payment rate',percent)}${row('Coins earned',fmt(s.earned))}
    <a href="/developers/#invoices">Integration guide ↗</a></section></div>
    <div class="split"><section class="panel"><h2>Verification &amp; distribution</h2>
    ${s.is_verified ? `<span class="badge">✓ Verified</span><form id="listing"><label class="field">Bot Store category<select id="category"><option value="">Unlisted</option>
      ${s.categories.map(x=>`<option ${s.store_category===x?'selected':''}>${esc(x)}</option>`).join('')}</select></label>
      <label class="check"><input type="checkbox" id="payments" ${s.accept_coins?'checked':''}>Accept Hushavia Coins from customers</label>
      <p>Payments go to your account. Turning this off blocks unpaid invoices.</p><button>Save preferences</button></form>`
      : s.review==='open' ? '<p>In review. Check HushaviaVerifyBot for follow-up questions.</p>' :
      `<p>Verification is required for public listings and coin invoices. Your account must meet the verification requirements.</p>
      <form id="review"><label class="field">Describe the bot and include public evidence of ownership<textarea id="details" required minlength="20" maxlength="1000"></textarea></label>
      <p>Do not include credentials or private documents.</p><button>Request verification</button></form>`}
    </section><form class="panel" id="gifts"><h2>Coin gifts</h2><p>Your bot can give coins to people it chats with. They come from your balance, up to this much each month. 0 turns gifts off.</p>
    <label class="field">Monthly budget (coins)<input type="number" id="giftBudget" min="0" max="1000000" step="1" value="${Number(s.gift_budget_month)||0}"></label>
    ${row('Given this month',fmt(s.gifts_month))}<div class="actions"><button class="primary">Save budget</button><a href="/developers/#gifts">Gift guide ↗</a></div></form></div>
    <div class="split"><section class="panel"><h2>Resources</h2><p><a href="/developers/store/">Explore the Bot Store →</a></p><a href="/developers/#academy">Developer Academy →</a></section></div>`;
  function bind(id, action) {
    if (!$(id)) return;
    $(id).onsubmit = async e => {
      e.preventDefault();
      const button = e.target.querySelector('button');
      button.disabled = true;
      try {
        const message = await action();
        if (stamp === version) notice(message);
      } catch (err) { if (stamp === version) notice(err.message,true); }
      finally { button.disabled = false; }
    };
  }
  bind('mini', async () => {
    const url = $('appUrl').value.trim();
    if (url && new URL(url).protocol !== 'https:') throw Error('Use an HTTPS address.');
    const updated = await request(path,{menu_url:url || null},null,'PATCH');
    if (stamp === version) Object.assign(b,updated);
    return 'Mini App menu saved.';
  });
  bind('listing', async () => {
    await request(path+'/publish',{category:$('category').value || null,payments:$('payments').checked});
    return 'Preferences saved.';
  });
  bind('gifts', async () => {
    const coins = Number($('giftBudget').value);
    if (!Number.isInteger(coins) || coins < 0) throw Error('Use a whole number of coins.');
    await request(path+'/gift-budget',{coins},null,'PUT');
    return coins ? 'Gift budget saved.' : 'Gifts turned off.';
  });
  bind('review', async () => {
    const result = await request(path+'/review',{details:$('details').value});
    if (stamp === version) $('review').textContent = 'In review · ' + result.code;
    return 'Request sent.';
  });
}

function overview(s) {
  const total = s.daily.reduce((n,d) => n + d.sent, 0);
  const max = Math.max(...s.daily.map(d => d.sent),1);
  const bars = s.daily.map(d => {
    const h = Math.max(1, Math.round(d.sent * 160 / max));
    const day = new Date(d.day + 'T00:00:00Z').toLocaleDateString('en',{weekday:'short', timeZone:'UTC'});
    return `<div class="day" title="${esc(d.day)} · ${fmt(d.sent)}"><strong>${fmt(d.sent)}</strong>
      <svg height="${h}" aria-hidden="true"><rect width="100%" height="100%" rx="5"/></svg><small>${day}</small></div>`;
  }).join('');
  $('content').innerHTML = `<div class="stats">${card('Sent · 7 days',total)}${card('Private chats',s.audience.direct)}${card('Groups',s.audience.groups)}${card('Channels',s.audience.channels)}</div>
    <div class="split"><section class="panel"><h2>Messages sent</h2><small>${s.daily[0].day} – ${s.daily[6].day} · UTC</small><div class="chart">${bars}</div></section>
    <section class="panel"><h2>Event delivery</h2>${row('Mode', s.webhook ? 'Webhook' : 'Polling')}${row('Waiting',fmt(s.delivery.pending))}${row('Failed',fmt(s.delivery.failed))}${row('Last API use',date(s.last_used_at))}
    <button id="inspect">Review delivery →</button></section></div>`;
  $('inspect').onclick = () => switchTab('events');
}
function delivery(s) {
  $('content').innerHTML = `<div class="split"><section class="panel"><h2>Failed events (${fmt(s.delivery.failed)})</h2>
    <p>Latest 100 archived events. Message contents stay private.</p>
    ${s.failures.map(f => `<div class="row"><div><b>#${esc(f.id)} · ${esc(f.reason.replaceAll('_',' '))}</b><br><small>${fmt(f.attempts)} attempts · ${esc(date(f.failed_at))}</small></div><button data-event="${esc(f.id)}">Retry</button></div>`).join('') || '<div class="row">No failed events on record.</div>'}</section>
    <section class="panel"><h2>${s.webhook ? 'Webhook' : 'Long polling'}</h2>${row('Waiting',fmt(s.delivery.pending))}
    ${s.webhook && s.delivery.retry_at ? row('Next retry',date(s.delivery.retry_at)) : ''}
    ${s.error ? row('Last error',s.error) + row('Recorded',date(s.error_at)) : '<p>No webhook errors reported.</p>'}
    <a href="/developers/">Read the delivery guide ↗</a></section></div>`;
  document.querySelectorAll('[data-event]').forEach(button => {
    button.onclick = () => {
      const id = button.dataset.event;
      form('Retry event #' + id + '?', '<p>This returns the event to the current delivery queue with a new ID. Check that your bot can handle a repeat delivery.</p>', 'Queue again', async () => {
        const r = await request('bots/' + selected.id + '/failed/' + id + '/retry', {});
        modal.close();
        await render();
        notice('Queued again as event #' + r.update_id);
      });
    };
  });
}
function settings() {
  const b = selected;
  $('content').innerHTML = `<div class="split"><form id="profile" class="panel"><h2>Bot profile</h2>
    <label class="field">Display name<input id="name" required maxlength="64" value="${esc(b.name)}"></label>
    <label class="field">About<textarea rows="3" id="about" maxlength="512">${esc(b.about)}</textarea></label>
    <label class="check"><input id="private" type="checkbox" ${b.group_privacy ? 'checked' : ''}>Group privacy</label>
    <p>Limit group access to commands, mentions and replies to your bot.</p>
    <label class="field">Login with Hushavia — your websites<textarea rows="3" id="origins" placeholder="https://example.com">${esc((b.login_origins || []).join('\n'))}</textarea></label>
    <p>One address per line (up to 5). Only these sites may sign people in through this bot. <a href="/developers/#login">How it works ↗</a></p>
    <button class="primary">Save changes</button></form>
    <section class="panel"><h2>API credentials</h2><p>Use your native key with the X-Bot-Key header. Use the Classic token with compatible libraries.</p>
    ${row('Created',date(b.created_at))}<button id="limited" class="primary">Create limited key</button> <button id="rotate" class="danger">Rotate keys</button></section></div>`;
  $('rotate').onclick = rotate;
  $('limited').onclick = () => form('Create limited key', `
    <p>For @${esc(b.username)}. Both options allow reading the bot profile and command list. Neither can read conversations or change settings.</p>
    <label class="field">Permission<select id="scope"><option value="inspect">Inspect only</option><option value="send">Inspect and send messages</option></select></label>
    <label class="field">Expires after<select id="duration"><option value="15">15 minutes</option><option value="60">1 hour</option><option value="1440">24 hours</option></select></label>
    <p>Rotating the main key revokes all limited keys together.</p>`, 'Create key', async () => {
      const r = await request('bots/' + b.id + '/limited-key', {scope:$('scope').value, minutes:Number($('duration').value)});
      dialog(`<h2 id="dialogTitle">Limited key</h2><p>Save this key now. It expires ${esc(date(r.expires_at))}.</p>
        <label class="field">API key<input id="limitedKey" type="password" readonly autocomplete="off"></label>
        <label class="check"><input id="showKey" type="checkbox">Show key</label>
        <div class="actions"><button class="primary" id="cancel">Done</button></div>`);
      $('limitedKey').value = r.token;
      $('showKey').onchange = () => { $('limitedKey').type = $('showKey').checked ? 'text' : 'password'; };
    });
  $('profile').onsubmit = async e => {
    e.preventDefault();
    const stamp = version;
    const button = e.target.querySelector('button');
    button.disabled = true;
    try {
      const origins = $('origins').value.split('\n').map(x => x.trim()).filter(Boolean);
      const updated = await request('bots/' + b.id, { name:$('name').value.trim(), about:$('about').value, group_privacy:$('private').checked, login_origins:origins }, null, 'PATCH');
      if (stamp !== version) return;
      Object.assign(b, updated);
      $('bots').selectedOptions[0].textContent = b.name + '  ·  @' + b.username;
      notice('Profile saved.');
    } catch (err) { if (stamp === version) notice(err.message,true); }
    finally { button.disabled = false; }
  };
}
function playground() {
  $('content').innerHTML = `<div class="split"><form id="play" class="panel">
    <h2>API Playground</h2><p>Run read-only calls against your bot. The key is cleared after each request.</p>
    <label class="field">Method<select id="method"><option>profile.get</option><option>commands.get</option><option>hook.failed</option></select></label>
    <label class="field">Native key for @${esc(selected.username)}<input type="password" required id="key" autocomplete="off" placeholder="hsv_…"></label>
    <button class="primary">Run request</button></form><section class="panel"><h2>Response</h2><pre id="response">Waiting for a request</pre></section></div>`;
  $('play').onsubmit = async e => {
    e.preventDefault();
    const key = $('key').value.trim();
    $('key').value = '';
    const output = $('response');
    if (!new RegExp('^(hsv|tlv|hcap)_' + selected.id + '_[A-Za-z0-9_]+$').test(key)) {
      output.textContent = 'Use the native key for the selected bot.';
      return;
    }
    const button = e.target.querySelector('button');
    button.disabled = true;
    output.textContent = 'Running…';
    try {
      const method = $('method').value;
      if (!['profile.get','commands.get','hook.failed'].includes(method)) return;
      output.textContent = JSON.stringify(await request('bots/v2/' + method, {}, key), null, 2);
    } catch (err) { output.textContent = err.message; }
    finally { button.disabled = false; }
  };
}
const apiName = { v2: 'API', classic: 'Classic', v1: 'API v1' };
function logs(d) {
  const calls = d.methods.reduce((n, m) => n + m.calls, 0);
  const errs = d.methods.reduce((n, m) => n + m.errors, 0);
  const slow = d.methods.reduce((n, m) => Math.max(n, m.avg_ms || 0), 0);
  const methods = d.methods.map(m => `<div class="row"><div><b>${esc(m.method)}</b> <small>${esc(apiName[m.api] || m.api)}</small><br>
    <small>${fmt(m.calls)} calls · ${m.errors ? fmt(m.errors) + ' errors · ' : ''}${fmt(m.avg_ms || 0)} ms average</small></div></div>`).join('')
    || '<div class="row">No API calls in the last 24 hours.</div>';
  const week = d.days.map(x => row(new Date(x.day + 'T00:00:00Z').toLocaleDateString('en', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' }),
    fmt(x.calls) + (x.errors ? ' · ' + fmt(x.errors) + ' errors' : ''))).join('') || '<p>Nothing in the last 7 days.</p>';
  const errors = d.errors.map(e => `<div class="row"><div><b>${esc(e.method)} · ${esc(String(e.status))} ${esc(e.code || '')}</b><br>
    <small>${esc(e.message || '')}</small><br><small>${esc(date(e.at))} · ${esc(apiName[e.api] || e.api)} · ${fmt(e.ms || 0)} ms</small></div></div>`).join('')
    || '<div class="row">No errors in the last 7 days.</div>';
  $('content').innerHTML = `<div class="stats">${card('Calls · 24 h', calls)}${card('Errors · 24 h', errs)}${card('Slowest average · ms', slow)}</div>
    <div class="split"><section class="panel"><h2>Methods · last 24 hours</h2><p>Only which method, the result and the time it took. Never what was sent.</p>${methods}</section>
    <section class="panel"><h2>Last 7 days</h2>${week}</section></div>
    <section class="panel"><h2>Recent errors</h2>${errors}</section>`;
}
async function render(quiet = false) {
  if (!selected) return;
  const stamp = ++version;
  if (!quiet) {
    $('content').replaceChildren();
    notice('');
    document.querySelectorAll('[data-tab]').forEach(el => el.setAttribute('aria-current', String(el.dataset.tab === tab)));
  }
  if (tab === 'settings') return settings();
  if (tab === 'api') return playground();
  if (!quiet) notice('Loading activity…');
  try {
    if (tab === 'apps') {
      const data = await request('bots/' + selected.id + '/dashboard');
      if (version !== stamp) return;
      dashboard(data,stamp);
      notice('Last 30 days · Mini App counts use UTC calendar days.');
      return;
    }
    if (tab === 'logs') {
      const data = await request('bots/' + selected.id + '/logs');
      if (version !== stamp) return;
      logs(data);
      notice('Updated ' + new Date().toLocaleTimeString() + ' · Kept 7 days · Times in your time zone');
      return;
    }
    const stats = await request('bots/' + selected.id + '/console');
    if (version !== stamp) return;
    if (tab === 'overview') overview(stats); else delivery(stats);
    notice('Updated ' + new Date().toLocaleTimeString() + ' · Refreshes every minute');
  } catch (e) {
    if (stamp === version) { $('content').replaceChildren(); notice(e.message,true); }
  }
}
function switchTab(name) { tab = name; render(); }
document.querySelectorAll('[data-tab]').forEach(el => { el.onclick = () => switchTab(el.dataset.tab); });
$('refresh').onclick = () => start(selected?.id);
$('check').onclick = () => start();
window.addEventListener('storage', e => {
  if (!e.key || e.key === 'wc_access') { reset('Checking session…'); start(); }
});
window.addEventListener('pagehide', () => reset('Checking session…'));
window.addEventListener('pageshow', e => { if (e.persisted) start(); });
setInterval(() => {
  if (!document.hidden && !modal.open && selected && ['overview','events','logs'].includes(tab)) render(true);
},60000);
start();

