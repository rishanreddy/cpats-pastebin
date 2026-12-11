#!/usr/bin/env bash
# Read-only: verify IPv4 source validation and summarize remaining SSH settings.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
for directory in /proc/sys/net/ipv4/conf/*; do
    [[ -d "$directory" ]] || continue
    if [[ "$(cat "$directory/accept_source_route" 2>/dev/null)" != 0 ||
          "$(cat "$directory/rp_filter" 2>/dev/null)" != 1 ]]; then
        fail "Unexpected IPv4 source-validation settings for ${directory##*/}."
    fi
done
if (( failures == 0 )); then
    printf 'All current IPv4 interfaces and the defaults reject source routing and use strict reverse-path filtering.\n'
fi
if [[ "$(readlink -f /etc/sysctl.d/99-sysctl.conf)" == /etc/sysctl.conf ]] &&
    grep -Fx 'net/ipv4/conf/default/accept_source_route = 0' /etc/sysctl.conf >/dev/null &&
    grep -Fx 'net/ipv4/conf/default/rp_filter = 1' /etc/sysctl.conf >/dev/null; then
    printf 'The settings persist through the Debian sysctl boot configuration.\n'
else
    fail 'Persistent IPv4 source-validation settings were not verified.'
fi
if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" != 0 ]]; then fail 'IPv4 forwarding is enabled.'; fi
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is inactive."; fi
done
if ufw status | grep -Fx 'Status: active' >/dev/null; then printf 'UFW is active.\n'
else fail 'UFW is inactive.'; fi
printf 'Verification failures: %d\n' "$failures"

printf '\n===== SSH LOGIN LIMITS =====\n'
/usr/sbin/sshd -T 2>/dev/null |
    awk '$1 ~ /^(logingracetime|maxauthtries)$/ && $2 ~ /^[0-9]+$/ { print $1,$2 }'
(( failures == 0 ))
