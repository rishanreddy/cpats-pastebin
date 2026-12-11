#!/usr/bin/env bash
# READ-ONLY verification of the seven approved changes plus core health.
set -uo pipefail
export LC_ALL=C
fails=0
ok()   { printf 'PASS: %s\n' "$*"; }
bad()  { printf 'FAIL: %s\n' "$*"; fails=$((fails + 1)); }
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)

[[ ! -e /root/.ssh/authorized_keys ]] && ok 'Root has no authorized_keys file.' || bad 'Root authorized_keys still exists.'

awk '/^\[/ {s=$0} s=="[security]" && /^[[:space:]]*AllowRoot[[:space:]]*=[[:space:]]*false/ {a++} END {exit !(a==1)}' /etc/gdm3/daemon.conf &&
    ok 'GDM AllowRoot=false.' || bad 'GDM AllowRoot is not false.'
awk '/^[[:space:]]*AutomaticLoginEnable[[:space:]]*=[[:space:]]*true/ {a++} /^[[:space:]]*AutomaticLogin[[:space:]]*=[[:space:]]*pparker/ {b++} END {exit !(a==1 && b==1)}' /etc/gdm3/daemon.conf &&
    ok 'pparker automatic login is unchanged.' || bad 'Automatic login settings differ.'

state=$(dpkg-query -W -f='${db:Status-Status}' manaplus 2>/dev/null) || state=absent
case $state in absent|not-installed|config-files) ok 'ManaPlus is not installed.';; *) bad "ManaPlus status: $state";; esac

[[ "$(postconf -h smtpd_helo_required)" == yes ]] && ok 'Postfix requires HELO.' || bad 'Postfix does not require HELO.'
[[ "$(postconf -h smtpd_relay_restrictions)" == 'permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination' &&
   "$(postconf -h disable_vrfy_command)" == yes ]] && ok 'Relay restrictions and VRFY setting preserved.' || bad 'Postfix relay settings differ.'
printf 'mynetworks: %s\n' "$(postconf -h mynetworks)"

for u in slang elensherr; do
    g=" $(id -nG "$u") "
    [[ $g != *' adm '* && $g != *' lpadmin '* && $g != *' sudo '* ]] && ok "$u is outside adm, lpadmin and sudo." || bad "$u still has a privileged group."
done
expected=$(printf '%s\n' "${admins[@]}" | sort | paste -sd, -)
actual=$(getent group sudo | awk -F: '{print $4}' | tr ',' '\n' | sort | paste -sd, -)
[[ $expected == "$actual" ]] && ok 'The sudo group is exactly the seven authorized administrators.' || bad 'The sudo group differs.'

awk '$1=="LOG_UNKFAIL_ENAB" {c++; if ($2=="yes") y++} END {exit !(c==1 && y==1)}' /etc/login.defs && ok 'LOG_UNKFAIL_ENAB is yes.' || bad 'LOG_UNKFAIL_ENAB is not yes.'

for u in avahi-daemon.service avahi-daemon.socket cups-browsed.service; do
    if systemctl is-active --quiet "$u" || [[ "$(systemctl is-enabled "$u" 2>/dev/null)" == enabled ]]; then bad "$u is active or enabled."; else ok "$u is stopped and disabled."; fi
done

for s in gdm.service postfix@-.service ccsclient.service ssh.service cups.service; do
    systemctl is-active --quiet "$s" && ok "$s is active." || bad "$s is not active."
done
for p in 22 25; do l=$(ss -H -ltn "sport = :$p"); [[ -n $l ]] && ok "TCP $p is listening." || bad "TCP $p is not listening."; done
ufw status | grep -Fx 'Status: active' >/dev/null && ok 'UFW is active.' || bad 'UFW is inactive.'
[[ -z "$(dpkg --audit 2>&1)" ]] && ok 'Package database is clean.' || bad 'Package database needs review.'
for u in "${admins[@]}" bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang; do
    getent passwd "$u" >/dev/null || bad "Authorized account missing: $u"
done
printf 'Verification failures: %d\n' "$fails"

printf '\n===== TLS KEY ACCESS FOR POSTFIX (state only) =====\n'
key=$(postconf -hx smtpd_tls_key_file); cert=$(postconf -hx smtpd_tls_cert_file)
printf 'Key: %s\n' "$(stat -Lc '%U:%G %a' -- "$key" 2>/dev/null)"
printf 'Certificate: %s\n' "$(stat -Lc '%U:%G %a' -- "$cert" 2>/dev/null)"
printf 'postfix groups: %s\n' "$(id -nG postfix)"
printf 'ssl-cert group members: %s\n' "$(getent group ssl-cert | awk -F: '{print ($4==""?"none":$4)}')"
exit $(( fails > 0 ))
