#!/usr/bin/env bash
# Read-only verification and Postfix/UFW preflight. No mail is sent.
set -u
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== SOURCES, PACKAGES, AND SERVICES =====\n'
for suite in bookworm bookworm-updates bookworm-security; do
    if apt-cache policy | awk -v suite="$suite" '
        $2 ~ /^https?:\/\/(deb|security)\.debian\.org\/debian(-security)?$/ && $3 == (suite "/main") {
            found=1
        }
        END { exit !found }
    '; then
        pass "Official $suite/main index is loaded."
    else
        fail "Official $suite/main index is not loaded."
    fi
done
for package in ncat netcat-traditional; do
    state=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || state=absent
    case "$state" in
        absent|not-installed|config-files) pass "$package is no longer installed." ;;
        *) fail "$package status: $state" ;;
    esac
done
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then pass 'Package database audit is clean.'
else fail 'Package database needs review.'; fi
for service in gdm.service postfix@-.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is inactive."; fi
done
if smtp=$(ss -H -ltn 'sport = :25') && [[ -n "$smtp" ]]; then pass 'SMTP is listening on TCP 25.'
else fail 'SMTP is not listening on TCP 25.'; fi

printf '\n===== POSTFIX AND FIREWALL PREFLIGHT =====\n'
for setting in inet_interfaces inet_protocols mynetworks_style disable_vrfy_command smtpd_helo_required smtpd_tls_security_level; do
    value=$(postconf -h "$setting" 2>/dev/null) || continue
    case "$value" in
        all|ipv4|ipv6|loopback-only|host|subnet|class|yes|no|none|may|encrypt|'')
            printf '%s: %s\n' "$setting" "${value:-unset}" ;;
        *) printf '%s: custom setting present\n' "$setting" ;;
    esac
done
postconf -hx mynetworks 2>/dev/null | awk '
    {
        for (i=1; i<=NF; i++) {
            network=$i
            gsub(/,/, "", network)
            if (network == "") continue
            if (network ~ /^0\.0\.0\.0\/0$/ || network ~ /^\[?::\]?\/0$/) universal++
            else if (network ~ /^127\./ || network ~ /^\[?::1\]?([\/]|$)/ || network ~ /^\[?::ffff:127\./) loopback++
            else scoped++
        }
    }
    END {
        printf "Postfix trusted networks: any-address=%d, loopback=%d, other entries=%d\n",
            universal+0, loopback+0, scoped+0
    }
'
for setting in smtpd_relay_restrictions smtpd_recipient_restrictions; do
    postconf -h "$setting" 2>/dev/null | awk -v setting="$setting" '
        {
            for (i=1; i<=NF; i++) {
                gsub(/,/, "", $i)
                if ($i ~ /^(permit_mynetworks|permit_sasl_authenticated|reject_unauth_destination|defer_unauth_destination|permit|reject|defer)$/) {
                    safe=safe " " $i
                } else if ($i != "") {
                    other++
                }
            }
        }
        END { printf "%s:%s (other tokens: %d)\n", setting, safe, other+0 }
    '
done
if firewall=$(dpkg-query -W -f='${db:Status-Status}' ufw 2>/dev/null); then
    printf 'UFW package: %s\n' "$firewall"
else
    printf 'UFW package: not installed.\n'
fi
if systemctl is-active --quiet ssh.service; then printf 'SSH is active.\n'
else printf 'SSH is inactive.\n'; fi
apt-cache policy chromium sudo postfix ufw |
    awk '/^[a-z][a-z0-9+.-]*:$/ || /^[[:space:]]*(Installed|Candidate):[[:space:]]+[a-zA-Z0-9:.+~()_-]+$/'

printf '\nVerification failures: %s\n' "$failures"
(( failures == 0 ))
