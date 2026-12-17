#!/usr/bin/env bash
# Runs ON THE SERVER (Ubuntu 22.04/24.04) as root. Safe to run again and again:
# first run installs everything, later runs just update the app.
#   Node 22 · PostgreSQL · nginx (port 80 → app) · coturn (calls) · firewall · systemd service
# Secrets are generated once on the server and stay in /etc/hushavia/hushavia.env (never printed).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

APP_DIR=/opt/hushavia/app
DATA_DIR=/var/lib/hushavia
ENV_FILE=/etc/hushavia/hushavia.env
TARBALL=/root/hushavia-backend.tgz
PUBLIC_IP=$(curl -4 -fsS https://api.ipify.org || hostname -I | awk '{print $1}')

log() { echo "==> $*"; }
rand() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-40}"; }

# ------------------------------------------------------------------ packages (first run)
if ! command -v node >/dev/null || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 20 ]; then
  log "Installing Node.js 22"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl gnupg >/dev/null
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null
  apt-get install -y -qq nodejs >/dev/null
fi
for pkg in postgresql nginx coturn ufw ffmpeg fail2ban unattended-upgrades fonts-dejavu-core; do # fonts: letters on notification avatars · ffmpeg: video posters · fail2ban: blocks password guessing · unattended-upgrades: security patches
  if ! dpkg -s "$pkg" >/dev/null 2>&1; then
    log "Installing $pkg"
    apt-get update -qq
    apt-get install -y -qq "$pkg" >/dev/null
  fi
done
systemctl enable --now postgresql >/dev/null 2>&1 || true

# swap: small servers survive npm installs and peaks
if [ ! -f /swapfile ] && [ "$(free -m | awk '/Swap/ {print $2}')" -lt 512 ]; then
  log "Adding 2 GB swap"
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# ------------------------------------------------------------------ user, folders, secrets
id hushavia >/dev/null 2>&1 || useradd --system --home /opt/hushavia --shell /usr/sbin/nologin hushavia
mkdir -p /opt/hushavia "$DATA_DIR/uploads" /etc/hushavia
chown -R hushavia:hushavia "$DATA_DIR"

if [ ! -f "$ENV_FILE" ]; then
  log "Creating secrets (first run)"
  DB_PASS=$(rand 32)
  cat > "$ENV_FILE" <<EOF
NODE_ENV=production
PORT=4000
TRUST_PROXY=true
DATABASE_URL=postgres://hushavia:${DB_PASS}@127.0.0.1:5432/hushavia
JWT_SECRET=$(rand 48)
ADMIN_JWT_SECRET=$(rand 48)
OTP_SECRET=$(rand 48)
UPLOAD_DIR=${DATA_DIR}/uploads
PUBLIC_URL=http://${PUBLIC_IP}
TURN_SECRET=$(rand 40)
TURN_URLS=turn:${PUBLIC_IP}:3478?transport=udp,turn:${PUBLIC_IP}:3478?transport=tcp
# Until an SMS / email provider is set up, login codes are shown in the app (testing only).
OTP_DEV_MODE=true
EOF
  chmod 600 "$ENV_FILE"
fi
# optional settings from GitHub secrets (email provider, test mode); empty = keep what's there
set_env() {
  local key=$1 val=$2
  [ -n "$val" ] || return 0
  grep -v "^${key}=" "$ENV_FILE" > "$ENV_FILE.tmp" || true
  val=${val//\\/\\\\}; val=${val//\"/\\\"}
  printf '%s="%s"\n' "$key" "$val" >> "$ENV_FILE.tmp"  # quoted: works for systemd and for bash
  mv "$ENV_FILE.tmp" "$ENV_FILE" && chmod 600 "$ENV_FILE"
  echo "setting: $key updated"
}
set_env MAIL_PROVIDER "${MAIL_PROVIDER:-}"
set_env MAIL_FROM "${MAIL_FROM:-}"
set_env BREVO_API_KEY "${BREVO_API_KEY:-}"
set_env OTP_DEV_MODE "${OTP_DEV_MODE:-}"
set_env ADMIN_PATH "${ADMIN_PATH:-}"
set_env STRIPE_SECRET_KEY "${STRIPE_SECRET_KEY:-}"
set_env STRIPE_WEBHOOK_SECRET "${STRIPE_WEBHOOK_SECRET:-}"
# push notifications (Firebase service account from the FIREBASE_SERVICE_ACCOUNT secret)
if [ -n "${FIREBASE_SA_B64:-}" ]; then
  if echo "$FIREBASE_SA_B64" | base64 -d > /etc/hushavia/firebase.json.tmp 2>/dev/null && grep -q '"private_key"' /etc/hushavia/firebase.json.tmp; then
    mv /etc/hushavia/firebase.json.tmp /etc/hushavia/firebase.json
    chown hushavia:hushavia /etc/hushavia/firebase.json 2>/dev/null || true
    chmod 600 /etc/hushavia/firebase.json
    set_env FIREBASE_SERVICE_ACCOUNT_PATH /etc/hushavia/firebase.json
    echo "push notifications: Firebase key installed"
  else
    rm -f /etc/hushavia/firebase.json.tmp
    echo "push notifications: FIREBASE_SERVICE_ACCOUNT is not a valid service-account JSON"
  fi
fi

# keep the address current if the server IP changed
sed -i "s#^PUBLIC_URL=http://[0-9.]*\$#PUBLIC_URL=http://${PUBLIC_IP}#" "$ENV_FILE"

set -a; . "$ENV_FILE"; set +a
DB_PASS=$(echo "$DATABASE_URL" | sed -E 's#^postgres://hushavia:([^@]+)@.*#\1#')

# ------------------------------------------------------------------ database
if ! sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='hushavia'" | grep -q 1; then
  log "Creating database"
  sudo -u postgres psql -qc "CREATE ROLE hushavia LOGIN PASSWORD '${DB_PASS}'"
fi
if ! sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='hushavia'" | grep -q 1; then
  sudo -u postgres psql -qc "CREATE DATABASE hushavia OWNER hushavia"
fi

# ------------------------------------------------------------------ database speed
# PostgreSQL ships with settings for a tiny machine (128 MB of memory). Give it a fair share of this
# server, and keep a list of the slowest queries (pg_stat_statements) so they can be found later.
# Runs once: PostgreSQL restarts only when these settings change, and goes back to the old ones if it won't start.
PG_CONF_DIR=$(ls -d /etc/postgresql/*/main/conf.d 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$PG_CONF_DIR" ]; then
  MEM_MB=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
  SB=$((MEM_MB / 5)); [ "$SB" -lt 128 ] && SB=128; [ "$SB" -gt 2048 ] && SB=2048
  PRELOAD="# pg_stat_statements is not installed"
  if ls /usr/lib/postgresql/*/lib/pg_stat_statements.so >/dev/null 2>&1; then PRELOAD="shared_preload_libraries = 'pg_stat_statements'"; fi
  cat > /tmp/hushavia-pg.conf <<EOF
# written by the Hushavia deploy (server-setup.sh)
shared_buffers = ${SB}MB
effective_cache_size = $((MEM_MB / 2))MB
work_mem = 8MB
maintenance_work_mem = 128MB
random_page_cost = 1.1
effective_io_concurrency = 200
checkpoint_completion_target = 0.9
max_wal_size = 1GB
wal_compression = on
log_min_duration_statement = 500
${PRELOAD}
EOF
  if ! cmp -s /tmp/hushavia-pg.conf "$PG_CONF_DIR/hushavia.conf"; then
    log "Tuning PostgreSQL (shared_buffers ${SB} MB)"
    rm -f /tmp/hushavia-pg.prev
    if [ -f "$PG_CONF_DIR/hushavia.conf" ]; then cp "$PG_CONF_DIR/hushavia.conf" /tmp/hushavia-pg.prev; fi
    cp /tmp/hushavia-pg.conf "$PG_CONF_DIR/hushavia.conf"
    chmod 644 "$PG_CONF_DIR/hushavia.conf"
    systemctl restart postgresql || true
    PG_OK=0
    for _ in $(seq 1 30); do
      if sudo -u postgres psql -tAc 'SELECT 1' >/dev/null 2>&1; then PG_OK=1; break; fi
      sleep 1
    done
    if [ "$PG_OK" != 1 ]; then
      echo "postgres: did not start with the new settings — going back to the old ones"
      rm -f "$PG_CONF_DIR/hushavia.conf"
      if [ -f /tmp/hushavia-pg.prev ]; then cp /tmp/hushavia-pg.prev "$PG_CONF_DIR/hushavia.conf"; fi
      systemctl restart postgresql || true
      for _ in $(seq 1 30); do
        if sudo -u postgres psql -tAc 'SELECT 1' >/dev/null 2>&1; then break; fi
        sleep 1
      done
    fi
  fi
  sudo -u postgres psql -d hushavia -qc "CREATE EXTENSION IF NOT EXISTS pg_stat_statements" >/dev/null 2>&1 || true
  echo "postgres: shared_buffers $(sudo -u postgres psql -tAc 'SHOW shared_buffers' 2>/dev/null || echo '?')"
fi

# ------------------------------------------------------------------ app code
log "Updating the app"
rm -rf /opt/hushavia/new && mkdir -p /opt/hushavia/new
tar -xzf "$TARBALL" -C /opt/hushavia/new
(cd /opt/hushavia/new && npm install --omit=dev --no-audit --no-fund --loglevel=warn >/tmp/npm-install.log 2>&1) || { tail -20 /tmp/npm-install.log; exit 1; }
# optional parts (push notifications, photo resizing, IP country) are skipped silently by npm when
# they fail to install: check them, retry once loudly, and say so in the deploy log
for mod in firebase-admin/app sharp geoip-lite; do
  if ! (cd /opt/hushavia/new && node -e "require('$mod')" >/dev/null 2>&1); then
    pkg="${mod%%/*}"
    echo "module $mod missing after install: $( (cd /opt/hushavia/new && node -e "require('$mod')" 2>&1) | grep -m1 -E 'Error|error' | head -c 300)"
    grep -iE "$pkg|ERR|warn" /tmp/npm-install.log | head -8
    ver=$(cd /opt/hushavia/new && node -p "(require('./package.json').optionalDependencies||{})['$pkg']||'latest'")
    echo "retrying $pkg@$ver with a clean download (a broken copy in npm's cache makes it fail every time)"
    npm cache clean --force >/dev/null 2>&1 || true
    (cd /opt/hushavia/new && npm install "$pkg@$ver" --no-save --no-audit --no-fund --include=optional --prefer-online --foreground-scripts --loglevel=verbose 2>&1 | grep -iE "$pkg|ERR|warn|fetch.*(4[0-9][0-9]|5[0-9][0-9])|ETIMEDOUT|ECONN|EBADENGINE|EINTEGRITY" | tail -25)
    (cd /opt/hushavia/new && node -e "require('$mod')" >/dev/null 2>&1) && echo "module $mod: ok after retry" || echo "module $mod: STILL MISSING: $( (cd /opt/hushavia/new && node -e "require('$mod')" 2>&1) | grep -m1 -E 'Error|error' | head -c 300)"
  else
    echo "module $mod: ok"
  fi
done
rm -rf /opt/hushavia/old
[ -d "$APP_DIR" ] && mv "$APP_DIR" /opt/hushavia/old
mv /opt/hushavia/new "$APP_DIR"
chown -R hushavia:hushavia /opt/hushavia

# (the settings from the env file are already exported in this shell)
log "Database backup"
mkdir -p /var/backups/hushavia && chmod 700 /var/backups/hushavia
sudo -u postgres pg_dump hushavia 2>/dev/null | gzip > "/var/backups/hushavia/before-deploy-$(date +%Y%m%d-%H%M%S).sql.gz" && echo "backup: saved" || echo "backup: skipped"
ls -1t /var/backups/hushavia/before-deploy-*.sql.gz 2>/dev/null | tail -n +11 | xargs -r rm -f   # keep the last 10
# and every night at 03:15 (server time): a full database copy, the last 14 days kept
cat > /etc/cron.d/hushavia-backup <<'CRON'
15 3 * * * root mkdir -p /var/backups/hushavia && sudo -u postgres pg_dump hushavia | gzip > /var/backups/hushavia/daily-$(date +\%Y\%m\%d).sql.gz && ls -1t /var/backups/hushavia/daily-*.sql.gz | tail -n +15 | xargs -r rm -f
CRON
chmod 644 /etc/cron.d/hushavia-backup

# ------------------------------------------------------------------ offsite backup (Backblaze B2)
# every night after the local backup: the newest database dump + all uploads go to B2, encrypted on
# this server first (rclone crypt). The password is made once and emailed to the admins.
if [ -n "${B2_KEY_ID:-}" ] && [ -n "${B2_APP_KEY:-}" ] && [ -n "${B2_BUCKET:-}" ]; then
  log "Offsite backup"
  command -v rclone >/dev/null || apt-get install -y -qq rclone >/dev/null || echo "offsite: rclone could not be installed"
  if command -v rclone >/dev/null; then
    new_pass=0
    if [ ! -s /etc/hushavia/backup.pass ]; then
      (umask 077; openssl rand -base64 30 | tr -d '/+=\n' | head -c 32 > /etc/hushavia/backup.pass); new_pass=1
    fi
    chmod 600 /etc/hushavia/backup.pass
    (umask 077; cat > /etc/hushavia/rclone.conf <<RC
[b2raw]
type = b2
account = ${B2_KEY_ID}
key = ${B2_APP_KEY}
hard_delete = true

[offsite]
type = crypt
remote = b2raw:${B2_BUCKET}/hushavia
password = $(rclone obscure "$(cat /etc/hushavia/backup.pass)")
filename_encryption = standard
directory_name_encryption = true
RC
)
    cat > /usr/local/sbin/hushavia-offsite <<'SH'
#!/bin/bash
# nightly: newest database dump + uploads → Backblaze B2 (encrypted). Result in /var/backups/hushavia/offsite.last
export RCLONE_CONFIG=/etc/hushavia/rclone.conf
R=/var/backups/hushavia/offsite.last
latest=$(ls -1t /var/backups/hushavia/daily-*.sql.gz /var/backups/hushavia/before-deploy-*.sql.gz 2>/dev/null | head -1)
[ -n "$latest" ] || { echo "$(date -Is) FAILED no local backup" > $R; exit 1; }
# uploads are mirrored; a file deleted here moves to uploads-deleted/<date> and is gone for good after 30 days
# (what the privacy policy promises)
if rclone copy "$latest" offsite:db/ -q \
   && rclone sync /var/lib/hushavia/uploads offsite:uploads/ --backup-dir "offsite:uploads-deleted/$(date +%F)" --transfers 4 --bwlimit 30M -q \
   && rclone delete offsite:db/ --min-age 30d -q; then
  cutoff=$(date -d '-30 days' +%F)
  for d in $(rclone lsf --dirs-only offsite:uploads-deleted/ 2>/dev/null | tr -d /); do
    [[ "$d" < "$cutoff" ]] && rclone purge "offsite:uploads-deleted/$d" -q
  done
  echo "$(date -Is) ok db=$(basename "$latest")" > $R
else
  echo "$(date -Is) FAILED" > $R; exit 1
fi
SH
    chmod 700 /usr/local/sbin/hushavia-offsite
    echo '45 3 * * * root /usr/local/sbin/hushavia-offsite >/dev/null 2>&1' > /etc/cron.d/hushavia-offsite
    chmod 644 /etc/cron.d/hushavia-offsite
    if RCLONE_CONFIG=/etc/hushavia/rclone.conf rclone lsd b2raw:"${B2_BUCKET}" >/dev/null 2>/tmp/b2.err || RCLONE_CONFIG=/etc/hushavia/rclone.conf rclone mkdir offsite:db 2>>/tmp/b2.err; then
      echo "offsite: B2 login ok"
      if [ "$new_pass" = 1 ] || [ ! -f /etc/hushavia/backup.pass.sent ]; then
        (cd "$APP_DIR" && node scripts/backup-key-email.js /etc/hushavia/backup.pass) && touch /etc/hushavia/backup.pass.sent
      fi
      # first copy now in the background (uploads can take a while); later ones every night at 03:45
      [ -f /var/backups/hushavia/offsite.last ] || (setsid nohup /usr/local/sbin/hushavia-offsite >/dev/null 2>&1 &)
    else
      echo "offsite: B2 login FAILED: $(grep -oiE 'unauthorized|bad_auth_token|not.?found|no such bucket|bucket[^ ]* not found|invalid[^:]*' /tmp/b2.err | head -2 | tr '\n' ' ')"
    fi
    rm -f /tmp/b2.err
  fi
fi

log "Database migration"
(cd "$APP_DIR" && node scripts/migrate.js)

if [ -n "${ADMIN_EMAIL:-}" ] && [ -n "${ADMIN_PASSWORD:-}" ]; then
  log "Admin account"
  (cd "$APP_DIR" && node scripts/create-admin.js "$ADMIN_EMAIL" "$ADMIN_PASSWORD" "Admin" >/dev/null && echo "admin: ready") || echo "admin: could not be created (password needs 10+ characters)"
fi

# ------------------------------------------------------------------ service
cat > /etc/systemd/system/hushavia.service <<EOF
[Unit]
Description=Hushavia server
After=network.target postgresql.service

[Service]
User=hushavia
WorkingDirectory=${APP_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=/usr/bin/node src/server.js
Restart=always
RestartSec=3
LimitNOFILE=65536
# the app can't gain new rights, sees its own /tmp, and can't write to the system or to home folders
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable hushavia >/dev/null 2>&1
systemctl restart hushavia

# ------------------------------------------------------------------ nginx (port 80 → app, websockets, big uploads)
cat > /etc/nginx/conf.d/hushavia-limits.conf <<'EOF'
# login / code requests: a burst is fine, a flood from one address is not (many people can share one mobile IP)
limit_req_zone $binary_remote_addr zone=hv_auth:10m rate=5r/s;
limit_req_status 429;
server_tokens off;
# nginx keeps a few connections to the app open and reuses them (no new connection for every request)
upstream hushavia_app {
    server 127.0.0.1:4000;
    keepalive 64;
}
# websockets ask for "Upgrade"; ordinary requests must not, or the connection can't be reused
map $http_upgrade $hv_connection {
    default upgrade;
    ''      '';
}
EOF
cat > /etc/nginx/sites-available/hushavia <<'EOF'
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _ hushavia.com www.hushavia.com api.hushavia.com;
    client_max_body_size 2100m;
    keepalive_timeout 30s;

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/hushavia-acme;
        try_files $uri =404;
    }

    # hidden files (.env, .git ...) are never served, whatever the app does
    location ~ /\.(?!well-known) { return 404; }

    location ~ ^/api/(auth/(otp|email|password|passkey|refresh)|admin/login) {
        limit_req zone=hv_auth burst=40 nodelay;
        proxy_pass http://hushavia_app;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 60s;
    }

    # smaller responses = faster on mobile data
    gzip on;
    gzip_comp_level 5;
    gzip_min_length 512;
    gzip_proxied any;
    gzip_types application/json application/javascript text/css text/plain image/svg+xml;

    gzip_vary on;

    location / {
        proxy_pass http://hushavia_app;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $hv_connection;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_request_buffering off;
    }
}
EOF
# developers.hushavia.com → hushavia.com/developers (same site, so the console keeps the web sign-in)
DEV_HOST=developers.hushavia.com
write_dev_block() { # $1 = with https (the certificate covers it)
  {
    echo 'server {'
    echo '    listen 80;'
    echo '    listen [::]:80;'
    if [ "${1:-}" = tls ]; then
      echo '    listen 443 ssl http2;'
      echo '    listen [::]:443 ssl http2;'
      echo '    ssl_certificate /etc/letsencrypt/live/hushavia.com/fullchain.pem;'
      echo '    ssl_certificate_key /etc/letsencrypt/live/hushavia.com/privkey.pem;'
      echo '    ssl_protocols TLSv1.2 TLSv1.3;'
    fi
    echo "    server_name $DEV_HOST;"
    echo '    server_tokens off;'
    echo '    location ^~ /.well-known/acme-challenge/ { root /var/www/hushavia-acme; try_files $uri =404; }'
    echo '    location / { return 301 https://hushavia.com/developers$request_uri; }'
    echo '}'
  } > /etc/nginx/sites-available/hushavia-developers
  ln -sf /etc/nginx/sites-available/hushavia-developers /etc/nginx/sites-enabled/hushavia-developers
}
cert_has_dev() { [ -s "$TLS_CERT" ] && openssl x509 -in "$TLS_CERT" -noout -text 2>/dev/null | grep -q "DNS:$DEV_HOST"; }
install -d -m 755 /var/www/hushavia-acme/.well-known/acme-challenge
TLS_CERT=/etc/letsencrypt/live/hushavia.com/fullchain.pem
TLS_KEY=/etc/letsencrypt/live/hushavia.com/privkey.pem
# Keep HTTPS configured during every later deployment, including certificate renewal.
# HTTP/2: many photos load at once over one connection; session cache: returning apps skip most of the TLS handshake.
enable_domain_tls() {
  sed -i '/listen \[::\]:80 default_server;/a\    listen 443 ssl http2;\n    listen [::]:443 ssl http2;\n    ssl_certificate /etc/letsencrypt/live/hushavia.com/fullchain.pem;\n    ssl_certificate_key /etc/letsencrypt/live/hushavia.com/privkey.pem;\n    ssl_protocols TLSv1.2 TLSv1.3;\n    ssl_session_cache shared:HushTLS:10m;\n    ssl_session_timeout 1d;\n    ssl_session_tickets off;' /etc/nginx/sites-available/hushavia
}
if [ -s "$TLS_CERT" ] && [ -s "$TLS_KEY" ]; then
  enable_domain_tls
fi
ln -sf /etc/nginx/sites-available/hushavia /etc/nginx/sites-enabled/hushavia
if cert_has_dev; then write_dev_block tls; else write_dev_block; fi
rm -f /etc/nginx/sites-enabled/default
if nginx -t >/dev/null 2>&1; then
  systemctl reload nginx
else
  echo "nginx: the new config has a problem — keeping the running one"; nginx -t 2>&1 | tail -3
fi

# Issue the certificate only after all website/API DNS records point to this server.
# The existing HTTP/IP endpoint remains available for installed app versions.
domain_ready=true
for host in hushavia.com www.hushavia.com api.hushavia.com; do
  resolved=$(getent ahostsv4 "$host" | awk '{print $1}' | sort -u || true)
  if [ "$resolved" != "$PUBLIC_IP" ]; then
    domain_ready=false
    echo "domain: $host DNS not ready; keeping existing connection"
  fi
done
if [ "$domain_ready" = true ] && [ ! -s "$TLS_CERT" ]; then
  if ! command -v certbot >/dev/null; then
    apt-get update -qq && apt-get install -y -qq certbot >/dev/null || echo "domain: certbot installation failed"
  fi
  if command -v certbot >/dev/null; then
    contact=(--register-unsafely-without-email)
    if [ -n "${ADMIN_EMAIL:-}" ]; then contact=(--email "$ADMIN_EMAIL"); fi
    if certbot certonly --webroot -w /var/www/hushavia-acme --non-interactive --agree-tos "${contact[@]}" --cert-name hushavia.com -d hushavia.com -d www.hushavia.com -d api.hushavia.com; then
      cp /etc/nginx/sites-available/hushavia /etc/nginx/sites-available/hushavia.pre-tls
      enable_domain_tls
      if nginx -t && systemctl reload nginx; then
        echo "domain: HTTPS enabled"
      else
        mv /etc/nginx/sites-available/hushavia.pre-tls /etc/nginx/sites-available/hushavia
        nginx -t && systemctl reload nginx
        echo "domain: HTTPS configuration failed; keeping HTTP available"
      fi
    else
      echo "domain: certificate issuance failed; keeping existing connection"
    fi
  fi
fi
# the developers subdomain joins the certificate once its DNS points here
if [ -s "$TLS_CERT" ] && ! cert_has_dev && command -v certbot >/dev/null; then
  if [ "$(getent ahostsv4 "$DEV_HOST" | awk '{print $1}' | sort -u)" = "$PUBLIC_IP" ]; then
    contact=(--register-unsafely-without-email)
    if [ -n "${ADMIN_EMAIL:-}" ]; then contact=(--email "$ADMIN_EMAIL"); fi
    if certbot certonly --webroot -w /var/www/hushavia-acme --non-interactive --agree-tos "${contact[@]}" --cert-name hushavia.com --expand \
        -d hushavia.com -d www.hushavia.com -d api.hushavia.com -d "$DEV_HOST" >/tmp/certbot-dev.log 2>&1; then
      write_dev_block tls
      if nginx -t >/dev/null 2>&1 && systemctl reload nginx; then echo "domain: $DEV_HOST on https"; else write_dev_block; nginx -t && systemctl reload nginx; echo "domain: $DEV_HOST https config failed"; fi
    else
      echo "domain: $DEV_HOST certificate failed: $(grep -m1 -iE 'error|detail' /tmp/certbot-dev.log | head -c 200)"
    fi
  else
    echo "domain: $DEV_HOST DNS not pointing here yet"
  fi
fi
if [ -s "$TLS_CERT" ] && [ -s "$TLS_KEY" ]; then
  install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
  printf '#!/bin/sh\nnginx -t && systemctl reload nginx\n' > /etc/letsencrypt/renewal-hooks/deploy/hushavia-nginx
  chmod 755 /etc/letsencrypt/renewal-hooks/deploy/hushavia-nginx
  systemctl enable --now certbot.timer >/dev/null 2>&1 || true
  if curl -fsS --max-time 15 --resolve hushavia.com:443:127.0.0.1 https://hushavia.com/health >/dev/null; then
    if [ "${PUBLIC_URL:-}" != 'https://hushavia.com' ]; then
      old_public_url=${PUBLIC_URL:-http://${PUBLIC_IP}}
      set_env PUBLIC_URL 'https://hushavia.com'
      healthy=false
      if systemctl restart hushavia; then
        for attempt in 1 2 3 4 5; do
          if curl -fsS --max-time 5 http://127.0.0.1/health >/dev/null; then healthy=true; break; fi
          sleep 2
        done
      fi
      if [ "$healthy" != true ]; then
        set_env PUBLIC_URL "$old_public_url"
        systemctl restart hushavia
        echo "domain: reverted PUBLIC_URL after failed restart"
      fi
    fi
  fi
fi

# ------------------------------------------------------------------ password guessing & security patches
cat > /etc/fail2ban/jail.d/hushavia.conf <<'EOF'
[sshd]
enabled = true
maxretry = 6
findtime = 10m
bantime = 1h

# guessing the admin password: 8 failed logins in an hour -> that address is blocked for a day
[hushavia-admin]
enabled = true
port = http,https
filter = hushavia-admin
logpath = /var/log/nginx/access.log
maxretry = 8
findtime = 1h
bantime = 1d
EOF
cat > /etc/fail2ban/filter.d/hushavia-admin.conf <<'EOF'
[Definition]
failregex = ^<HOST> \S+ \S+ .*"POST /api/admin/login[^"]*" (?:401|429) 
ignoreregex =
EOF
systemctl enable fail2ban >/dev/null 2>&1 || true
systemctl restart fail2ban >/dev/null 2>&1 || echo "fail2ban: could not start"
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
# Security updates can restart the database (about a minute of "Connecting..." for everyone). By default
# they run around 06:00-07:00 UTC = late morning in Pakistan; move them to 21:30 UTC (02:30 PKT).
mkdir -p /etc/systemd/system/apt-daily-upgrade.timer.d
cat > /etc/systemd/system/apt-daily-upgrade.timer.d/hushavia-night.conf <<'EOF'
[Timer]
OnCalendar=
OnCalendar=*-*-* 21:30
RandomizedDelaySec=15m
EOF
systemctl daemon-reload
systemctl restart apt-daily-upgrade.timer >/dev/null 2>&1 || true

# ------------------------------------------------------------------ coturn (voice / video calls through firewalls)
cat > /etc/turnserver.conf <<EOF
listening-port=3478
fingerprint
use-auth-secret
static-auth-secret=${TURN_SECRET}
realm=hushavia
external-ip=${PUBLIC_IP}
min-port=49160
max-port=49400
no-cli
no-tlsv1
no-tlsv1_1
no-multicast-peers
denied-peer-ip=0.0.0.0-0.255.255.255
denied-peer-ip=10.0.0.0-10.255.255.255
denied-peer-ip=100.64.0.0-100.127.255.255
denied-peer-ip=127.0.0.0-127.255.255.255
denied-peer-ip=169.254.0.0-169.254.255.255
denied-peer-ip=172.16.0.0-172.31.255.255
denied-peer-ip=192.168.0.0-192.168.255.255
denied-peer-ip=::1
denied-peer-ip=fc00::-fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff
denied-peer-ip=fe80::-febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff
EOF
chmod 640 /etc/turnserver.conf
chgrp turnserver /etc/turnserver.conf 2>/dev/null || true
[ -f /etc/default/coturn ] && sed -i 's/^#\?TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
systemctl enable coturn >/dev/null 2>&1
systemctl restart coturn

# ------------------------------------------------------------------ firewall
ufw allow 22/tcp >/dev/null
ufw allow 80/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw allow 3478 >/dev/null
ufw allow 49160:49400/udp >/dev/null
ufw --force enable >/dev/null

# ------------------------------------------------------------------ check
sleep 4
for i in 1 2 3 4 5 6 7 8 9 10; do
  if curl -fsS http://127.0.0.1/health >/dev/null; then break; fi
  sleep 3
done
echo "health: $(curl -fsS http://127.0.0.1/health || echo FAILED)"
echo "service: $(systemctl is-active hushavia) · nginx: $(systemctl is-active nginx) · coturn: $(systemctl is-active coturn) · postgres: $(systemctl is-active postgresql)"
echo "node: $(node -v) · public address: http://${PUBLIC_IP}"
if [ "$(systemctl is-active hushavia)" != active ]; then
  echo "--- last server log lines ---"
  journalctl -u hushavia -n 30 --no-pager | sed -E 's/(SECRET|PASSWORD|postgres:\/\/)[^ ]*/\1***/g'
  exit 1
fi
rm -f "$TARBALL"
