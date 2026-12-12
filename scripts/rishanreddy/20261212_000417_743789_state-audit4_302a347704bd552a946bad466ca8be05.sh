#!/usr/bin/env bash
# READ-ONLY. AppArmor, /etc/hosts content, DNS, screensaver/lock settings.
set -u
export LC_ALL=C

printf '===== APPARMOR =====\n'
systemctl is-active apparmor.service 2>/dev/null
command -v aa-status >/dev/null && aa-status 2>&1 | head -n 20 || echo "aa-status not available"

printf '\n===== /etc/hosts CONTENT (full, no secrets here) =====\n'
cat /etc/hosts

printf '\n===== DNS RESOLVER =====\n'
cat /etc/resolv.conf 2>/dev/null
printf 'systemd-resolved status: '
systemctl is-active systemd-resolved 2>/dev/null
resolvectl status 2>/dev/null | grep -E 'DNS Servers|Current DNS' | head -n 10

printf '\n===== HOSTS.ALLOW / HOSTS.DENY =====\n'
for f in /etc/hosts.allow /etc/hosts.deny; do
    [[ -f $f ]] && { echo "--- $f ---"; grep -vE '^[[:space:]]*(#|$)' "$f"; }
done

printf '\n===== SCREENSAVER / LOCK SCREEN (MATE dconf, system defaults) =====\n'
for key in /org/mate/screensaver/lock-enabled /org/mate/screensaver/idle-activation-enabled /org/mate/screensaver/idle-delay /org/gnome/desktop/screensaver/lock-enabled /org/gnome/desktop/session/idle-delay; do
    val=$(dconf read "$key" 2>/dev/null)
    printf '%s = %s\n' "$key" "${val:-<unset>}"
done
printf 'dconf system-db defaults mentioning screensaver/lock:\n'
grep -rl screensaver /etc/dconf/db/*.d/ /etc/dconf/profile 2>/dev/null
for f in /etc/dconf/db/*.d/*; do
    [[ -f $f ]] || continue
    grep -qiE 'screensaver|lock-enabled|idle-activation' "$f" && { echo "--- $f ---"; grep -vE '^[[:space:]]*(#|$)' "$f"; }
done

printf '\n===== REQUIRED SERVICES =====\n'
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" && echo "$s active" || echo "$s NOT active"
done
echo done
