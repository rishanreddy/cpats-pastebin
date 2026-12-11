#!/usr/bin/env bash
# Read-only: verify the lockout policy and review the remaining Telnet client.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== AUTHENTICATION LOCKOUT VERIFICATION =====\n'
if awk -F= '
    /^[[:space:]]*(#|$)/ { next }
    { key=$1; val=$2; gsub(/[[:space:]]/, "", key); gsub(/[[:space:]]/, "", val) }
    key=="deny" && val==5 { deny++ }
    key=="fail_interval" && val==900 { interval++ }
    key=="unlock_time" && val==1800 { unlock++ }
    key=="even_deny_root" { root=1 }
    END { exit !(deny==1 && interval==1 && unlock==1 && !root) }
' /etc/security/faillock.conf; then
    printf 'Five failed attempts in 15 minutes cause a 30-minute lockout; root is exempt from the tally lockout.\n'
else
    fail 'Lockout settings differ from the approved configuration.'
fi
if awk '
    /^[[:space:]]*(#|$)/ { next }
    {
        n++
        if (n==1 && $1=="auth" && $2=="requisite" && $3=="pam_faillock.so" && $4=="preauth" && $5=="silent") ok++
        if (n==2 && $1=="auth" && $2=="[success=1" && $3=="default=ignore]" && $4=="pam_unix.so" && NF==4) ok++
        if (n==3 && $1=="auth" && $2=="[default=die]" && $3=="pam_faillock.so" && $4=="authfail") ok++
        if (n==4 && $1=="auth" && $2=="[success=1" && $3=="default=die]" && $4=="pam_faillock.so" && $5=="authsucc") ok++
        if (n==5 && $1=="auth" && $2=="requisite" && $3=="pam_deny.so") ok++
        if (n==6 && $1=="auth" && $2=="required" && $3=="pam_permit.so") ok++
    }
    END { exit !(n==6 && ok==6) }
' /etc/pam.d/common-auth; then
    printf 'Password success skips the failure tally and denial, while password failure enters the failure handler.\n'
else
    fail 'Authentication module order or PAM control flow differs.'
fi
for service in sudo sshd gdm-password; do
    if grep -Eq '^[[:space:]]*@include[[:space:]]+common-auth([[:space:]]|$)' "/etc/pam.d/$service"; then
        printf '%s uses the common-auth policy.\n' "$service"
    else
        fail "$service does not have the expected common-auth include."
    fi
done
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is not active."; fi
done
printf 'Verification failures: %d\n' "$failures"

printf '\n===== REMAINING LEGACY CLIENT =====\n'
dpkg-query -W -f='${Package} ${db:Status-Status} ${Version}\n' inetutils-telnet 2>/dev/null || true
if plan=$(timeout 15 apt-get -s -o Debug::NoLocking=1 remove inetutils-telnet 2>/dev/null); then
    awk '/^(Remv|Inst|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {print $1, $2}' <<< "$plan"
fi
ps -eo comm= | awk '$1 ~ /^(telnet|inetutils-telnet|telnetd)$/ { n++ }
    END { printf "Running Telnet processes: %d\n", n+0 }'
(( failures == 0 ))
