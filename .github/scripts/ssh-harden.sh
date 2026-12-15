#!/usr/bin/env bash
# Runs on the server (as root) once the CI key is known to work on its own: SSH stops accepting
# passwords (root logs in with a key only) and allows 3 tries per connection. The provider's web
# console still logs in with the password. Undone by deleting /etc/ssh/sshd_config.d/00-hushavia.conf.
set -u
conf=/etc/ssh/sshd_config.d/00-hushavia.conf
printf '%s\n' '# Hushavia: key logins only (see .github/scripts/ssh-harden.sh)' \
  'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin prohibit-password' 'MaxAuthTries 3' > "$conf"
chmod 644 "$conf"
if sshd -t 2>/tmp/sshd-test.txt; then
  systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
  echo "ssh: key logins only — $(sshd -T 2>/dev/null | grep -E '^(passwordauthentication|permitrootlogin|maxauthtries) ' | tr '\n' ' ')"
else
  rm -f "$conf"
  echo "ssh: the new settings didn't pass the check, left as they were: $(head -c 300 /tmp/sshd-test.txt)"
fi
