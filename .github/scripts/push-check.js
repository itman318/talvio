// Checks every active push token with Google without delivering anything (dry run).
// Run on the server: node push-check.js  (as the hushavia user, from /opt/hushavia/app)
const { execSync } = require('child_process');
const { initializeApp, cert } = require('/opt/hushavia/app/node_modules/firebase-admin/lib/app');
const { getMessaging } = require('/opt/hushavia/app/node_modules/firebase-admin/lib/messaging');

const rows = execSync("sudo -u postgres psql -d hushavia -tAc \"SELECT id||' '||user_id||' '||fcm_token FROM sessions WHERE fcm_token IS NOT NULL AND revoked_at IS NULL AND expires_at > now()\"")
  .toString().trim().split('\n').filter(Boolean);
const m = getMessaging(initializeApp({ credential: cert(require('/etc/hushavia/firebase.json')) }));
(async () => {
  for (const line of rows) {
    const [id, user, token] = line.split(' ');
    try {
      await m.send({ token, data: { type: 'ping' }, android: { priority: 'high' } }, true);
      console.log(`token of session ${id} (user ${user}): OK`);
    } catch (e) {
      console.log(`token of session ${id} (user ${user}): BAD ${e.code}`);
    }
  }
})();
