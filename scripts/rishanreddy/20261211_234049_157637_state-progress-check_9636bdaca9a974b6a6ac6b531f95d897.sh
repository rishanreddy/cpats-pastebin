#!/usr/bin/env bash
# READ-ONLY. Confirm the in-progress upgrade (terminal A) is actively advancing.
set -u
export LC_ALL=C
printf '===== APT-GET PROCESS STATE =====\n'
ps -eo pid,etimes,stat,comm | awk '$4=="apt-get" || $4=="dpkg"'
printf 'dpkg lock held: '
fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 && echo yes || echo no
printf '\n===== LOG PROGRESS =====\n'
d=$(ls -dt /root/afa-state-apt-upgrade.* 2>/dev/null | head -n 1)
if [[ -n $d && -f "$d/apt-upgrade.log" ]]; then
    printf 'log: %s size=%s mtime=%s\n' "$d/apt-upgrade.log" "$(stat -c %s "$d/apt-upgrade.log")" "$(stat -c %y "$d/apt-upgrade.log")"
    printf 'last line: %s\n' "$(tail -n 1 "$d/apt-upgrade.log")"
fi
printf 'dpkg status counts: '
dpkg-query -W -f='${db:Status-Abbrev}\n' 2>/dev/null | sort | uniq -c | tr '\n' ' '; echo
printf '\n===== REQUIRED SERVICES =====\n'
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    printf '%s=%s ' "$s" "$(systemctl is-active "$s" 2>/dev/null)"
done
echo
