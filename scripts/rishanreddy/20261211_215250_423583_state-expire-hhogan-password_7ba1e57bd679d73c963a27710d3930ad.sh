#!/usr/bin/env bash
# Finish the approved hhogan reset. Confirm the credential changed privately,
# then require a password change at next login without changing other fields.
set -Eeuo pipefail
export LC_ALL=C
umask 077

backup=/root/afa-state-hhogan.vIADuhnL
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

(( EUID == 0 )) || fail 'Run through the root runner.'
[[ "$(id -u hhogan)" == 1017 ]] || fail 'hhogan UID differs from the verified account.'
[[ -d "$backup" && ! -L "$backup" && "$(stat -c '%a:%u:%g' "$backup")" == 700:0:0 &&
   -f "$backup/shadow" && ! -L "$backup/shadow" ]] || fail 'Could not verify the private pre-reset backup.'
[[ "$(passwd -S hhogan)" == 'hhogan P '* ]] || fail 'hhogan does not have the expected password status.'
sudo -n -l -U hhogan -- /usr/bin/true >/dev/null 2>&1 || fail 'Expected hhogan sudo policy is missing.'

awk -F: '
    FNR==NR { if ($1=="hhogan") before=$2; next }
    $1=="hhogan" && length($2)>0 && $2!=before { changed=1 }
    END { exit !(length(before)>0 && changed) }
' "$backup/shadow" /etc/shadow || fail 'No credential change was detected compared with the private backup.'

previous=$(awk -F: '$1=="hhogan" { print $3 }' /etc/shadow)
today=$(( $(date -u +%s) / 86400 ))
[[ "$previous" == "$today" || "$previous" == 0 ]] ||
    fail 'The password-change date does not match the current reset.'

snapshot=$(mktemp "$backup/hhogan.after-local-reset.XXXXXXXX")
awk -F: '$1=="hhogan" { print; found++ } END { exit (found != 1) }' /etc/shadow > "$snapshot"
if [[ "$previous" != 0 ]]; then chage -d 0 hhogan; fi

awk -F: '
    FNR==NR { for (i=1;i<=NF;i++) saved[i]=$i; fields=NF; next }
    $1=="hhogan" {
        unchanged=($3=="0" && NF==fields)
        for (i=1;i<=NF;i++) if (i!=3 && saved[i]!=$i) unchanged=0
        found++
    }
    END { exit !(found==1 && unchanged) }
' "$snapshot" /etc/shadow || fail 'Could not verify the expiration flag and preserved account fields.'
[[ "$(passwd -S hhogan)" == 'hhogan P '* ]] || fail 'Unexpected password state after setting expiration.'
sudo -n -l -U hhogan -- /usr/bin/true >/dev/null 2>&1 || fail 'Expected sudo policy is missing after expiration.'

printf 'Confirmed that hhogan’s password was changed locally. The temporary password must be changed at next login.\n'
printf 'The password and all other hhogan aging fields were preserved. No other account was targeted.\n'
