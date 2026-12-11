#!/usr/bin/env bash
# Approved: set /etc/postfix/main.cf to root:root 0644. Do not reload Postfix.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/postfix/main.cf
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
listeners() {
    ss -H -ltn 'sport = :25' |
        awk '$1=="LISTEN" {print $4} $2=="LISTEN" {print $5}' | sort -u
}

(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$config" && ! -L "$config" ]] || fail 'Unexpected main.cf path.'
[[ "$(stat -c '%u:%g' "$config")" == 0:0 ]] || fail 'Unexpected Postfix configuration owner.'
mode=$(stat -c '%a' "$config")
case "$mode" in 666|644) ;; *) fail 'Unexpected current Postfix configuration permissions.';; esac
systemctl is-active --quiet postfix@-.service || fail 'Postfix is not active.'
before=$(listeners)
[[ -n "$before" ]] || fail 'SMTP is not listening on TCP 25.'
postconf -h mynetworks >/dev/null 2>&1 || fail 'Postfix could not parse its configuration.'

backup=$(mktemp -d /root/afa-state-postfix-permissions.XXXXXXXX)
cp -a -- "$config" "$backup/main.cf.before"
printf 'Private backup: %s\n' "$backup"
cmp -s "$config" "$backup/main.cf.before" || fail 'Postfix main.cf changed during backup.'
chmod 0644 -- "$config"
[[ "$(stat -c '%a:%u:%g' "$config")" == 644:0:0 ]] ||
    fail 'Postfix configuration permissions failed verification.'
cmp -s "$config" "$backup/main.cf.before" || fail 'Postfix content changed concurrently. Review the private backup.'
postconf -h mynetworks >/dev/null 2>&1 || fail 'Postfix configuration did not parse after the permission change.'
systemctl is-active --quiet postfix@-.service || fail 'Postfix is no longer active.'
[[ "$(listeners)" == "$before" ]] || fail 'SMTP listener addresses changed.'
printf 'Postfix main.cf is root:root 0644. Its contents and TCP 25 listeners are unchanged.\n'
printf 'Postfix stayed active and was not reloaded or restarted.\n'
