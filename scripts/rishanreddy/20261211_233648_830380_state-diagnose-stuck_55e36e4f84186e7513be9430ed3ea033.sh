#!/usr/bin/env bash
# READ-ONLY. Diagnose the state after an unexplained apt-upgrade guard conflict.
# Does not kill processes, remove files, or touch dpkg/apt. Prints state only.
set -u
export LC_ALL=C

printf '===== GUARD FILE =====\n'
guard=/usr/sbin/policy-rc.d
if [[ -e $guard || -L $guard ]]; then
    stat -c 'mode=%a owner=%U:%G size=%s mtime=%y' -- "$guard"
    printf 'First 3 content lines (safe; no secrets in this file):\n'
    head -n 3 -- "$guard" | sed 's/^/  /'
    printf 'Self-expiry epoch embedded in guard: %s (now: %s)\n' \
        "$(awk -F'-ge ' '/date -u \+%s/ {print $2+0; exit}' "$guard")" "$(date -u +%s)"
else
    printf 'No guard file present.\n'
fi

printf '\n===== APT/DPKG PROCESS STATE =====\n'
ps -eo pid,ppid,etimes,stat,comm | awk 'NR==1 || $5 ~ /^(apt|apt-get|dpkg|dpkg-deb|unattended-upgr|man-db|mandb)$/'
printf 'dpkg lock held: '
if fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then echo yes; else echo no; fi
printf 'dpkg --audit:\n'
dpkg --audit 2>&1 | sed 's/^/  /'
printf '(empty above = clean)\n'

printf '\n===== PACKAGE COUNTS =====\n'
dpkg-query -W -f='${db:Status-Abbrev}\n' 2>/dev/null | sort | uniq -c
printf 'Packages not fully configured (half-configured, unpacked, etc.):\n'
dpkg-query -W -f='${Package} ${db:Status-Status}\n' 2>/dev/null | awk '$2!="installed" {print "  " $0}' | head -n 20

printf '\n===== REQUIRED SERVICES =====\n'
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    printf '%s: active=%s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null)"
done
ss -H -ltn 'sport = :22 or sport = :25' | awk '{print "  listening:", $4}'
ufw status | grep -E '^Status:'

printf '\n===== MOST RECENT BACKUP DIRECTORIES =====\n'
ls -dt /root/afa-state-apt-upgrade.* 2>/dev/null | head -n 3 | while read -r d; do
    printf '%s\n' "$d"
    [[ -f "$d/plan.txt" ]] && printf '  planned upgrade count: %s\n' "$(grep -c '^Inst ' "$d/plan.txt" 2>/dev/null)"
    [[ -f "$d/apt-upgrade.log" ]] && printf '  apt-upgrade.log size=%s mtime=%s last-line=%s\n' \
        "$(stat -c %s "$d/apt-upgrade.log")" "$(stat -c %y "$d/apt-upgrade.log")" "$(tail -c 200 "$d/apt-upgrade.log" | tr -d '\000' | tail -n 1)"
    [[ -f "$d/guard-probe.log" ]] && printf '  guard-probe.log present\n'
done

printf '\n===== RUNNER PROCESS (name only, no arguments) =====\n'
ps -eo pid,ppid,etimes,comm | awk '$4 ~ /^(bash|runner.sh)$/ {print}'
printf '\nDiagnostic complete. Nothing was changed, killed, or removed.\n'
