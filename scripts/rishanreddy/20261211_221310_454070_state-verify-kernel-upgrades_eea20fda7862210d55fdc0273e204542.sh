#!/usr/bin/env bash
# Read-only: verify sysctl policy and review pending Debian security packages.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== KERNEL POLICY VERIFICATION =====\n'
cookies=$(sysctl -n net.ipv4.tcp_syncookies 2>/dev/null)
if [[ "$cookies" == 1 || "$cookies" == 2 ]]; then printf 'SYN cookies are enabled.\n'
else fail 'TCP SYN cookies are disabled or unavailable.'; fi
if [[ "$(sysctl -n kernel.kptr_restrict 2>/dev/null)" == 2 ]]; then printf 'Kernel pointer restriction is 2.\n'
else fail 'Kernel pointer restriction differs from 2.'; fi
for path in /proc/sys/net/ipv4/conf/*/send_redirects; do
    if [[ "$(cat "$path" 2>/dev/null)" != 0 ]]; then
        interface="${path%/*}"
        fail "IPv4 redirect sending is not disabled on ${interface##*/}."
    fi
done
if [[ "$(readlink -f /etc/sysctl.d/99-sysctl.conf)" == /etc/sysctl.conf ]] &&
    grep -Fx '# BEGIN AFA approved kernel settings' /etc/sysctl.conf >/dev/null &&
    grep -Fx 'net/ipv4/conf/default/send_redirects = 0' /etc/sysctl.conf >/dev/null; then
    printf 'The persistent settings are linked into Debian’s sysctl configuration.\n'
else
    fail 'Persistent kernel settings were not verified.'
fi
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is inactive."; fi
done
if ufw status | grep -Fx 'Status: active' >/dev/null; then printf 'UFW is active.\n'
else fail 'UFW is inactive.'; fi
printf 'Verification failures: %d\n' "$failures"

printf '\n===== PENDING SECURITY PACKAGE VERSIONS =====\n'
apt-cache policy openssh-server openssh-client openssh-sftp-server libssl3 openssl postfix |
    awk '/^[a-z][a-z0-9+.-]*:$/ || /^[[:space:]]*(Installed|Candidate):[[:space:]]+[a-zA-Z0-9:.+~()_-]+$/'
printf '\n===== SIMULATE UPGRADING OPENSSH SERVER =====\n'
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 --no-install-recommends --only-upgrade install openssh-server 2>/dev/null); then
    awk '/^(Inst|Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print $1, $2; n++ }
         END { if (!n) print "No package changes proposed." }' <<< "$plan"
else
    printf 'OpenSSH upgrade simulation failed.\n'
fi
(( failures == 0 ))
