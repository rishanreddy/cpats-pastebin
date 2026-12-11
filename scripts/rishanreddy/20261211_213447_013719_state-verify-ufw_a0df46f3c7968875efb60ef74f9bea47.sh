#!/usr/bin/env bash
# Read-only firewall verification and targeted Chromium upgrade simulation.
set -uo pipefail
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== FIREWALL VERIFICATION =====\n'
if systemctl is-enabled --quiet ufw.service &&
    grep -Fx 'ENABLED=yes' /etc/ufw/ufw.conf >/dev/null; then
    pass 'UFW is enabled at boot.'
else
    fail 'UFW is not enabled at boot.'
fi
lan=$(ip -o -4 route show table main scope link |
    awk '$1 ~ /^[0-9.]+\/24$/ && / proto kernel / && !/ linkdown([[:space:]]|$)/ {print $1}')
if [[ "$lan" =~ ^(10\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]+\.[0-9]+/24$ ]] &&
    ufw status verbose | awk -v subnet="$lan" '
        /^Status: active$/ { active=1 }
        /^Default: deny \(incoming\), allow \(outgoing\)/ { defaults=1 }
        /[[:space:]]ALLOW IN[[:space:]]/ {
            if ($1=="22/tcp" && $2=="ALLOW" && $4=="Anywhere") ssh4++
            else if ($1=="22/tcp" && $2=="(v6)" && $5=="Anywhere" && $6=="(v6)") ssh6++
            else if ($1=="25/tcp" && $2=="ALLOW" && $4==subnet) mail++
            else extras++
        }
        END { exit !(active && defaults && ssh4==1 && ssh6==1 && mail==1 && !extras) }
    '; then
    pass 'UFW is active with the approved defaults and only the expected inbound SSH and SMTP allow rules.'
else
    fail 'UFW status or allowed inbound rules differ from the approved configuration.'
fi
for service in postfix@-.service ssh.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is inactive."; fi
done
for port in 22 25; do
    if listening=$(ss -H -ltn "sport = :$port") && [[ -n "$listening" ]]; then
        pass "TCP $port is listening."
    else
        fail "TCP $port is not listening."
    fi
done
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then pass 'Package database audit is clean.'
else fail 'Package database needs review.'; fi
printf 'Firewall verification failures: %s\n' "$failures"

printf '\n===== CHROMIUM UPGRADE PREFLIGHT =====\n'
apt-cache policy chromium chromium-common chromium-sandbox |
    awk '/^chromium(-common|-sandbox)?:$/ || /^[[:space:]]*(Installed|Candidate):[[:space:]]+[a-zA-Z0-9:.+~()_-]+$/'
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 --no-install-recommends \
    --only-upgrade install chromium chromium-common chromium-sandbox 2>/dev/null); then
    awk '/^Inst [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {
             if ($3 ~ /^\[/) print "Would upgrade:", $2
             else print "Would install:", $2
         }
         /^(Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Would remove:", $2 }' <<< "$plan"
else
    printf 'Chromium upgrade simulation did not complete successfully.\n'
fi
ps -eo comm= | awk '$1 ~ /^chromium(-browser)?$/ { n++ } END { printf "Chromium processes: %d\n", n+0 }'
(( failures == 0 ))
