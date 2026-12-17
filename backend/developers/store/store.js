'use strict';
const $ = id => document.getElementById(id);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const auth = () => localStorage.getItem('wc_access');
let version = 0, next, paying = false;
function clear() {
  version++;
  $('items').replaceChildren();
  $('confirm').close();
  $('summary').textContent = $('note').textContent = '';
  $('pay').onclick = null;
  $('next').hidden = $('login').hidden = true;
  next = null;
}
async function api(path, key, body) {
  if (!key || auth() !== key) throw Error('Your session changed.');
  const r = await fetch('/api/bots/' + path, {
    headers:{Authorization:'Bearer ' + key,'Content-Type':'application/json'},
    method:body ? 'POST':'GET',body:body && JSON.stringify(body),
    cache:'no-store',redirect:'error',signal:AbortSignal.timeout(20000),
  });
  const result = await r.json();
  if (key !== auth()) throw Error('Your session changed.');
  if (!r.ok) {
    if (r.status === 401) $('login').hidden = false;
    throw Error(result.error?.message || result.message || 'Request failed');
  }
  return result;
}
function draw(r, key, stamp) {
  const row = (name,value) => `<div class="row"><span>${name}</span><b>${esc(value)}</b></div>`;
  const pending = r.status === 'pending';
  const seller = r.recipient ? '@'+r.recipient : 'Account '+r.owner;
  $('items').innerHTML = `<section id="invoice" class="panel"><span class="tag">HUSHAVIA COINS · ${esc(r.status.toUpperCase())}</span>
    <h1>${esc(r.title)}</h1>${row('Bot','@'+r.bot)}${row('Recipient',seller)}${row('Reference',r.reference)}
    ${row('Total',r.amount.toLocaleString()+' coins')}${row(r.paid_at ? 'Paid':'Expires',new Date(r.paid_at || r.expires_at).toLocaleString())}
    ${pending ? '<p>Check the seller and order before paying. Coins go directly to the bot owner.</p><button class="primary" id="review">Review payment</button>' : ''}
    </section>`;
  if (!pending) return;
  $('review').onclick = () => {
    $('summary').textContent = 'Send ' + r.amount.toLocaleString() + ' coins to '+seller+' for '+r.title+'?';
    $('confirm').showModal();
  };
  $('pay').onclick = async () => {
    if (paying || version !== stamp) return;
    paying = true;
    $('confirm').close();
    $('review').disabled = true;
    $('note').textContent = 'Processing payment…';
    try {
      const paid = await api('invoices/'+r.id+'/pay',key,{confirm:true,amount:r.amount});
      if (stamp === version) { draw(paid,key,stamp); $('note').textContent = 'Payment complete.'; }
    } catch (err) {
      if (stamp === version) {
        $('note').textContent = err.message + ' Refresh to check payment status.';
        $('review').disabled = false;
      }
    } finally { paying = false; }
  };
}
async function load(more=false) {
  if (!more) clear();
  const stamp = ++version;
  const invoice = location.hash.startsWith('#pay=');
  $('browse').hidden = invoice;
  $('next').hidden = true;
  try {
    const key = auth();
    if (!key) { $('login').hidden=false; return; }
    $('note').textContent = 'Loading…';
    if (invoice) {
      const id = location.hash.slice(5);
      if (!/^[a-f0-9-]{36}$/.test(id)) throw Error('Invalid invoice link');
      const r = await api('invoices/'+id,key);
      if (version === stamp) { $('note').textContent=''; draw(r,key,stamp); }
      return;
    }
    const params = more ? next : new URLSearchParams({q:$('query').value,category:$('category').value});
    const result = await api('store?'+params,key);
    if (version !== stamp) return;
    if ($('category').length === 1) result.categories.forEach(c=>$('category').add(new Option(c,c)));
    for (const b of result.items) {
      const card = document.createElement('article');
      card.className = 'panel';
      card.innerHTML = `<span class="badge">✓ Verified · ${esc(b.category)}</span><h2>${esc(b.name)}</h2>
        <small>@${esc(b.username)}${b.mini?' · Mini App':''}</small><p>${esc(b.about)}</p>
        <a href="/@${encodeURIComponent(b.username)}">Open bot →</a>`;
      $('items').append(card);
    }
    $('note').textContent = $('items').childElementCount ? 'Verified bots · '+$('items').childElementCount+' shown' : 'No verified bots found.';
    if (result.next) { next=params; next.set('after',result.next); $('next').hidden=false; }
  } catch (e) { if (version===stamp) $('note').textContent=e.message; }
}
$('cancel').onclick=()=>$('confirm').close();
$('search').onsubmit=e=>{ e.preventDefault(); load(); };
$('category').onchange=$('again').onclick=()=>load();
$('next').onclick=()=>load(true);
window.addEventListener('storage',e=>{ if (!e.key || e.key==='wc_access') load(); });
window.addEventListener('hashchange',()=>load());
window.addEventListener('pagehide',clear);
window.addEventListener('pageshow',e=>{ if(e.persisted) load(); });
load();
