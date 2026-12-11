#!/usr/bin/env bash
# Prepare a private backup for the approved local hhogan password reset.
set -Eeuo pipefail
export LC_ALL=C
umask 077

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ "$(id -u hhogan)" == 1017 ]] || fail 'hhogan account UID differs from the observed VM.'
getent passwd hhogan | awk -F: '$6=="/home/hhogan" {found=1} END {exit !found}' ||
    fail 'hhogan account home differs from the observed VM.'
sudo -n -l -U hhogan -- /usr/bin/true >/dev/null 2>&1 || fail 'Expected hhogan sudo policy is missing.'
[[ "$(passwd -S hhogan)" == 'hhogan P '* ]] || fail 'Unexpected hhogan password status.'
[[ -f /etc/security/opasswd && ! -L /etc/security/opasswd &&
   "$(stat -c '%a:%u:%g' /etc/security/opasswd)" == 600:0:0 ]] ||
   fail 'Password history file is not private and root-owned.'

backup=$(mktemp -d /root/afa-state-hhogan.XXXXXXXX)
cp -a -- /etc/shadow /etc/security/opasswd "$backup/"
passwd -S hhogan > "$backup/hhogan-status.before"
chage -l hhogan > "$backup/hhogan-aging.before"
printf 'Restoration backup ready: %s\n' "$backup"
printf 'hhogan remains an authorized administrator. No password or aging field was changed.\n'
printf 'Next: enter the temporary hhogan password locally using the VM terminal.\n'
