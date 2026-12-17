'use strict';
// Login with Hushavia — the person's yes for a website. The website comes from the bot's own list
// (checked by the server); the code goes only to that website's page.
const $ = id => document.getElementById(id);
const token = () => { try { return localStorage.getItem('wc_access'); } catch (e) { return null; } };
const q = new URLSearchParams(location.search);
const req = { bot: q.get('bot') || '', redirect_uri: q.get('redirect_uri') || '', state: q.get('state') || '' };
let busy = false;

async function api(path, body) {
  const key = token();
  if (!key) { show('login'); throw Error('Sign in first'); }
  const r = await fetch('/api/login/' + path, {
    method: body ? 'POST' : 'GET',
    headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: body && JSON.stringify(body), cache: 'no-store', redirect: 'error', signal: AbortSignal.timeout(20000),
  });
  const out = await r.json().catch(() => ({}));
  if (r.status === 401) { show('login'); throw Error('Sign in first'); }
  if (!r.ok) throw Error(out.error?.message || out.message || 'Something went wrong');
  return out;
}
function show(which) {
  $('ask').hidden = which !== 'ask';
  $('login').hidden = which !== 'login';
  $('note').hidden = which === 'ask' || which === 'login';
}
async function load() {
  show('note');
  $('note').textContent = 'Loading…';
  try {
    const r = await api('check?' + new URLSearchParams({ bot: req.bot, redirect_uri: req.redirect_uri }));
    $('site').textContent = r.site.replace(/^https?:\/\//, '');
    $('bot').textContent = r.bot.name + ' · @' + r.bot.username;
    $('verified').hidden = !r.bot.verified;
    $('you').textContent = r.you.name + (r.you.username ? ' · @' + r.you.username : '');
    show('ask');
  } catch (e) {
    if ($('login').hidden) { show('note'); $('note').textContent = e.message; }
  }
}
$('yes').onclick = async () => {
  if (busy) return;
  busy = true; $('yes').disabled = true;
  try {
    const r = await api('authorize', req);
    location.replace(r.redirect);
  } catch (e) {
    show('note'); $('note').textContent = e.message;
  } finally { busy = false; $('yes').disabled = false; }
};
// "Cancel" only goes back to a page the server has already accepted for this bot
$('no').onclick = () => {
  try {
    const back = new URL(req.redirect_uri);
    back.searchParams.set('error', 'access_denied');
    if (req.state) back.searchParams.set('state', req.state);
    location.replace(back.href);
  } catch (e) { history.back(); }
};
$('again').onclick = load;
load();
