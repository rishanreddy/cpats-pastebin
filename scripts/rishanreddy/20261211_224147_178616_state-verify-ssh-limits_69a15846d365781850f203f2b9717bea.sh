#!/usr/bin/env bash
# Read-only: verify effective SSH limits and inspect Postfix upgrade prerequisites.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
printf '===== VERIFY SSH LIMITS =====\n'
if /usr/sbin/sshd -t >/dev/null 2>&1; then printf 'SSH configuration validates.\n'
else fail 'SSH configuration did not validate.'; fi
for name in root pparker slang; do
    if /usr/sbin/sshd -T -C "user=$name,host=localhost,addr=127.0.0.1" 2>/dev/null | awk '
        $1=="logingracetime" && $2==60 { grace=1 }
        $1=="maxauthtries" && $2==4 { tries=1 }
        $1=="passwordauthentication" && $2=="yes" { password=1 }
        $1=="pubkeyauthentication" && $2=="yes" { key=1 }
        $1=="permitrootlogin" && $2=="no" { root=1 }
        END { exit !(grace && tries && password && key && root) }
    '; then
        printf 'Expected SSH policy applies to %s.\n' "$name"
    else
        fail "Unexpected SSH settings for $name."
    fi
done
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is inactive."; fi
done
for port in 22 25; do
    if listeners=$(ss -H -ltn "sport = :$port") && [[ -n "$listeners" ]]; then
        printf 'TCP %s is listening.\n' "$port"
    else fail "TCP $port is not listening."; fi
done
printf 'Verification failures: %d\n' "$failures"

printf '\n===== POSTFIX PACKAGE AND MAINTENANCE POLICY =====\n'
apt-cache policy postfix | awk '/^postfix:$/ || /^[[:space:]]*(Installed|Candidate):[[:space:]]+[a-zA-Z0-9:.+~()_-]+$/'
if [[ -e /usr/sbin/policy-rc.d || -L /usr/sbin/policy-rc.d ]]; then
    printf 'A Debian service-action policy hook already exists.\n'
else
    printf 'No existing Debian service-action policy hook.\n'
fi
if [[ "$(systemctl show --property=CanReload --value postfix.service)" == yes ]]; then
    printf 'The Postfix service supports a reload.\n'
fi
if [[ "$(systemctl show --property=CanReload --value postfix@-.service)" == yes ]]; then
    printf 'The Postfix instance supports a reload.\n'
fi
printf 'Postfix instance state: %s.\n' "$(systemctl show --property=SubState --value postfix@-.service)"
(( failures == 0 ))
