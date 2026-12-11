#!/usr/bin/env bash
# Read-only verification and UFW planning. No mail is sent.
set -uo pipefail
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== POSTFIX VERIFICATION =====\n'
lan=$(ip -o -4 route show table main scope link |
    awk '$1 ~ /^[0-9.]+\/24$/ && / proto kernel / && !/ linkdown([[:space:]]|$)/ {print $1}')
if [[ "$lan" =~ ^(10\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]+\.[0-9]+/24$ ]] &&
    postconf -hx mynetworks | awk -v lan="$lan" '
        {
            gsub(/,/, " ")
            for (i=1; i<=NF; i++) {
                if ($i == lan) local_lan++
                else if ($i == "127.0.0.0/8" || $i == "[::1]/128" || $i == "[::ffff:127.0.0.0]/104") loopback++
                else extra++
            }
        }
        END { exit !(local_lan == 1 && loopback == 3 && !extra) }
    '; then
    pass 'Postfix trusts only loopback and the directly connected private /24.'
else
    fail 'Postfix trusted networks differ from the approved list.'
fi
if postconf -h smtpd_relay_restrictions | awk '
    { gsub(/,/, " "); $1=$1; ok=($0=="permit_mynetworks permit_sasl_authenticated reject_unauth_destination") }
    END { exit !ok }
'; then
    pass 'The effective policy rejects unauthorized relay destinations.'
else
    fail 'The effective SMTP relay policy differs from the approved list.'
fi
if [[ "$(postconf -h disable_vrfy_command)" == yes ]]; then pass 'SMTP VRFY is disabled.'
else fail 'SMTP VRFY is enabled.'; fi
for service in postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is not active."; fi
done
if smtp=$(ss -H -ltn 'sport = :25') && [[ -n "$smtp" ]]; then pass 'SMTP is listening on TCP 25.'
else fail 'SMTP is not listening on TCP 25.'; fi

printf '\n===== UFW PREFLIGHT =====\n'
ss -H -ltnp | awk '/"sshd"/ && $4 ~ /:[0-9]+$/ { port=$4; sub(/^.*:/,"",port); if (!seen[port]++) print "SSH TCP port:",port }'
for service in nftables.service firewalld.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"; fi
done
if command -v nft >/dev/null && tables=$(nft list tables 2>/dev/null); then
    printf 'Existing nftables tables: %s\n' "$(awk '/^table / { n++ } END { print n+0 }' <<< "$tables")"
fi
for tool in iptables-save ip6tables-save; do
    if command -v "$tool" >/dev/null && rules=$("$tool" 2>/dev/null); then
        printf '%s existing rules: %s\n' "$tool" "$(awk '/^-A / { n++ } END { print n+0 }' <<< "$rules")"
    fi
done
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 --no-install-recommends install ufw 2>/dev/null); then
    awk '/^(Inst|Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {
        if ($1 != "Inst") print "Would remove:", $2
        else if ($3 ~ /^\[/) print "Would upgrade:", $2
        else print "Would install:", $2
    }' <<< "$plan"
else
    printf 'UFW installation simulation did not complete successfully.\n'
fi

printf '\nVerification failures: %s\n' "$failures"
(( failures == 0 ))
