#!/usr/bin/env bash
# Read-only: verify SSH and review Debian-relevant items from the checklist.
set -uo pipefail
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== SSH AND REQUIRED SERVICES =====\n'
if /usr/sbin/sshd -t >/dev/null 2>&1; then pass 'SSH config validates.'
else fail 'SSH config validation failed.'; fi
for user in root pparker slang; do
    if /usr/sbin/sshd -T -C "user=$user,host=localhost,addr=127.0.0.1" 2>/dev/null | awk '
        $1=="permitrootlogin" && $2=="no" { root=1 }
        $1=="x11forwarding" && $2=="no" { x11=1 }
        $1=="passwordauthentication" && $2=="yes" { password=1 }
        $1=="permitemptypasswords" && $2=="no" { empty=1 }
        END { exit !(root && x11 && password && empty) }
    '; then
        pass "Expected SSH policy applies to $user."
    else
        fail "SSH effective policy differs for $user."
    fi
done
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is inactive."; fi
done
for port in 22 25; do
    if listeners=$(ss -H -ltn "sport = :$port") && [[ -n "$listeners" ]]; then
        pass "TCP $port is listening."
    else
        fail "TCP $port is not listening."
    fi
done
if ufw status | grep -Fx 'Status: active' >/dev/null; then pass 'UFW is active.'
else fail 'UFW is inactive.'; fi
printf 'SSH verification failures: %s\n' "$failures"

printf '\n===== CHECKLIST: ACCOUNT FILES, GROUPS, AND LOGGING =====\n'
stat -c '%n %U:%G %a' /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/sudoers
awk -F: '$3==0 { count++ } END { printf "Accounts with UID 0: %d\n", count+0 }' /etc/passwd
for group in docker lxd disk adm; do
    if entry=$(getent group "$group"); then
        printf 'Members of %s: ' "$group"
        awk -F: '{print ($4=="" ? "none" : $4)}' <<< "$entry"
    fi
done
for service in systemd-journald.service rsyslog.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else printf '%s is not active.\n' "$service"; fi
done

printf '\n===== CHECKLIST: PASSWORD QUALITY AND AUTOMATIC UPDATES =====\n'
for module in pam_pwhistory.so pam_faillock.so; do
    files=(/usr/lib/*/security/"$module")
    if [[ -f "${files[0]}" ]]; then printf '%s is available.\n' "$module"
    else printf '%s is not available in the expected packaged path.\n' "$module"; fi
done
apt-config dump | grep -E '^APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)[[:space:]]+"[0-9]+";' || true
for timer in apt-daily.timer apt-daily-upgrade.timer; do
    if state=$(systemctl is-enabled "$timer" 2>/dev/null); then printf '%s: %s\n' "$timer" "$state"; fi
done
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 --no-install-recommends \
    install libpam-pwquality cracklib-runtime wamerican 2>/dev/null); then
    awk '/^Inst [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {
             print ($3 ~ /^\[/ ? "Would upgrade:" : "Would install:"), $2
         }
         /^(Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Would remove:", $2 }' <<< "$plan"
else
    printf 'Password-quality installation simulation did not complete successfully.\n'
fi

printf '\n===== CHECKLIST: EFFECTIVE KERNEL SETTINGS =====\n'
for key in net.ipv4.ip_forward net.ipv6.conf.all.forwarding net.ipv4.conf.all.accept_redirects \
    net.ipv6.conf.all.accept_redirects net.ipv4.conf.all.send_redirects net.ipv4.conf.all.accept_source_route \
    net.ipv4.conf.all.rp_filter net.ipv4.tcp_syncookies kernel.randomize_va_space \
    kernel.dmesg_restrict kernel.kptr_restrict fs.suid_dumpable fs.protected_hardlinks fs.protected_symlinks; do
    if value=$(sysctl -n "$key" 2>/dev/null) && [[ "$value" =~ ^[0-9]+$ ]]; then
        printf '%s = %s\n' "$key" "$value"
    fi
done
(( failures == 0 ))
