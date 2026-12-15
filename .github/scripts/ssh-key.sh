#!/usr/bin/env bash
# The server's SSH key for GitHub Actions, made from the SERVER_PASSWORD secret (in $SSHPASS) — the
# same key every time, stored nowhere, so no extra secret is needed. With it the server can refuse
# password logins (no more password guessing over SSH); ssh picks it up as the default identity, so
# the existing "sshpass -e ssh …" commands keep working unchanged. Never printed.
set -euo pipefail
set +x
[ -n "${SSHPASS:-}" ] || { echo "ssh-key: no SSHPASS"; exit 0; }
mkdir -p ~/.ssh && chmod 700 ~/.ssh
python3 -c 'import cryptography' 2>/dev/null || pip3 install -q --break-system-packages cryptography >/dev/null 2>&1 || pip3 install -q cryptography >/dev/null 2>&1
python3 - <<'PY'
import hashlib, os
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization
seed = hashlib.sha256(b'hushavia-ssh-v1:' + os.environ['SSHPASS'].encode()).digest()
k = Ed25519PrivateKey.from_private_bytes(seed)
home = os.path.expanduser('~/.ssh/')
with open(home + 'id_ed25519', 'wb') as f:
    f.write(k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH, serialization.NoEncryption()))
os.chmod(home + 'id_ed25519', 0o600)
with open(home + 'id_ed25519.pub', 'wb') as f:
    f.write(k.public_key().public_bytes(serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH) + b' hushavia-ci\n')
PY
echo "ssh-key: ready"
