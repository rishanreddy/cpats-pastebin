#!/usr/bin/env bash
# Read-only: independently check Postfix package, listener and relay config.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
version=$(dpkg-query -W -f='${Version}' postfix 2>/dev/null)
candidate=$(apt-cache policy postfix | awk '$1=="Candidate:" {print $2}')
if [[ "$version" == "$candidate" && -n "$version" ]]; then
    printf 'Postfix matches the Debian candidate: %s.\n' "$version"
else fail 'Postfix does not match its indexed candidate.'; fi
if [[ ! -e /usr/sbin/policy-rc.d && ! -L /usr/sbin/policy-rc.d ]]; then
    printf 'The temporary service-action guard was removed.\n'
else fail 'A service-action guard still exists; review it.'; fi
for service in postfix@-.service ssh.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is inactive."; fi
done
if smtp=$(ss -H -ltn 'sport = :25') && [[ -n "$smtp" ]]; then
    printf 'SMTP is listening on TCP 25.\n'
else fail 'SMTP is not listening on TCP 25.'; fi
if [[ "$(postconf -h smtpd_relay_restrictions)" == 'permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination' &&
      "$(postconf -h disable_vrfy_command)" == yes ]]; then
    printf 'The approved relay and VRFY settings are preserved.\n'
else fail 'The approved relay or VRFY settings changed.'; fi
master=$(ss -H -ltnp 'sport = :25' | awk '
    match($0, /"master",pid=[0-9]+/) {
        owner=substr($0,RSTART,RLENGTH); sub(/^.*pid=/,"",owner); print owner; exit
    }
')
if [[ "$master" =~ ^[1-9][0-9]*$ ]]; then
    if [[ "$(readlink "/proc/$master/exe")" == *' (deleted)' ]]; then
        printf 'The running master still uses its pre-upgrade executable; a maintenance restart is needed for that process.\n'
    else
        printf 'The running master executable was not marked as replaced.\n'
    fi
fi
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then printf 'Package database audit is clean.\n'
else fail 'Package database needs review.'; fi
printf 'Verification failures: %d\n' "$failures"
(( failures == 0 ))
