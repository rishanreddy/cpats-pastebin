#!/usr/bin/env bash
# Read-only: verify password aging and check update, service and kernel candidates.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
users=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
       slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)

printf '===== PASSWORD AGING VERIFICATION =====\n'
if awk '
    $1=="PASS_MAX_DAYS" && $2==90 { max++ }
    $1=="PASS_MIN_DAYS" && $2==10 { min++ }
    $1=="PASS_WARN_AGE" && $2==7 { warn++ }
    END { exit !(max==1 && min==1 && warn==1) }
' /etc/login.defs; then
    printf 'Defaults: 90-day maximum, 10-day minimum, 7-day warning.\n'
else
    fail 'Password aging defaults differ from the approved values.'
fi
for name in "${users[@]}"; do
    if ! passwd -S "$name" | awk '$2=="P" && $4==10 && $5==90 && $6==7 { ok=1 } END { exit !ok }'; then
        fail "Unexpected password or aging state for $name."
    fi
done
if (( failures == 0 )); then printf 'All 20 authorized accounts match the defaults and retain a password.\n'; fi
if chage -l hhogan | grep -E '^Last password change[[:space:]]*:[[:space:]]*password must be changed$' >/dev/null; then
    printf 'hhogan is still required to change the temporary password.\n'
fi
for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
    systemctl is-active --quiet "$service" || fail "$service is not active."
done
printf 'Verification failures: %d\n' "$failures"

printf '\n===== AUTOMATIC SECURITY UPDATE READINESS =====\n'
if state=$(dpkg-query -W -f='${db:Status-Status} ${Version}' unattended-upgrades 2>/dev/null); then
    printf 'unattended-upgrades: %s\n' "$state"
else
    printf 'unattended-upgrades: not installed.\n'
fi
if ! apt-config dump | grep -E '^APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)[[:space:]]+"[0-9]+";'; then
    printf 'No numeric daily package-list or unattended-upgrade setting was found.\n'
fi
for timer in apt-daily.timer apt-daily-upgrade.timer; do
    printf '%s: enabled=%s active=%s\n' "$timer" \
        "$(systemctl is-enabled "$timer" 2>/dev/null)" "$(systemctl is-active "$timer" 2>/dev/null)"
done
if plan=$(timeout 15 apt-get -s -o Debug::NoLocking=1 --no-install-recommends install unattended-upgrades 2>/dev/null); then
    awk '/^Inst [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {
        print ($3 ~ /^\[/ ? "Would upgrade:" : "Would install:"), $2
    }
    /^(Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Would remove:", $2 }' <<< "$plan"
else
    printf 'Unattended-upgrades installation simulation failed.\n'
fi
ps -eo comm= | awk '$1 ~ /^chromium(-browser)?$/ { n++ } END { printf "Chromium processes: %d\n", n+0 }'

printf '\n===== NETWORK SERVICE AND KERNEL CANDIDATES =====\n'
systemctl list-units --type=service --state=running --no-legend --no-pager | awk '
    $1 ~ /^(apache2|dovecot|mysql|mariadb|smbd|nmbd|vsftpd|pure-ftpd|proftpd|telnet|cups|cups-browsed|avahi-daemon|ntp|chrony)\.service$/ {
        print "Active:", $1
    }
'
for key in net.ipv4.conf.all.send_redirects net.ipv4.conf.default.send_redirects \
    net.ipv4.tcp_syncookies kernel.kptr_restrict; do
    if value=$(sysctl -n "$key" 2>/dev/null) && [[ "$value" =~ ^[0-9]+$ ]]; then
        printf '%s = %s\n' "$key" "$value"
    fi
done
(( failures == 0 ))
