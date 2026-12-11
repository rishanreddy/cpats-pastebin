#!/usr/bin/env bash
# Read-only: confirm the hhogan reset result and summarize account aging.
set -uo pipefail
export LC_ALL=C

status=$(passwd -S hhogan) || exit 1
[[ "$status" == 'hhogan P '* ]] || { printf 'Unexpected hhogan password state.\n'; exit 1; }
if chage -l hhogan | awk '
    /^Last password change[[:space:]]*:[[:space:]]*password must be changed$/ { found=1 }
    END { exit !found }
'; then
    printf 'hhogan has a password and must change it at next login.\n'
else
    printf 'No pending password change for hhogan was reported.\n'
    exit 1
fi
sudo -n -l -U hhogan -- /usr/bin/true >/dev/null 2>&1 || exit 1
printf 'hhogan retains administrator policy.\n'

authorized=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
            slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
statuses=$(
    for name in "${authorized[@]}"; do passwd -S "$name" || exit 1; done
) || exit 1
awk '$2=="P" { ready++; ages[$4 "/" $5 "/" $6]++ }
     END {
         printf "Authorized accounts with passwords: %d\n",ready
         for (values in ages) printf "Account aging min/max/warn %s: %d account(s)\n",values,ages[values]
         exit !(ready==20)
     }' <<< "$statuses" || exit 1
awk '$1 ~ /^PASS_(MIN_DAYS|MAX_DAYS|WARN_AGE)$/ && $2 ~ /^[0-9]+$/ { print "Default:",$1,$2 }' /etc/login.defs
for service in postfix@-.service gdm.service ccsclient.service; do
    systemctl is-active --quiet "$service" || { printf '%s is not active.\n' "$service"; exit 1; }
done
printf 'Postfix, GDM, and CCS Client remain active.\n'
