#!/usr/bin/env bash
# Read-only: verify the official OpenSSH/OpenSSL packages and effective SSH policy.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
for package in openssh-server openssh-client openssh-sftp-server openssl libssl3; do
    version=$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null)
    candidate=$(apt-cache policy "$package" | awk '$1=="Candidate:" {print $2}')
    if [[ -n "$version" && "$version" == "$candidate" ]]; then
        printf '%s matches the indexed candidate: %s\n' "$package" "$version"
    else
        fail "$package does not match the indexed candidate."
    fi
done
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then printf 'Package database audit is clean.\n'
else fail 'Package database needs review.'; fi
if /usr/sbin/sshd -t >/dev/null 2>&1; then printf 'SSH configuration validates.\n'
else fail 'SSH configuration did not validate.'; fi
for user in root pparker slang; do
    if /usr/sbin/sshd -T -C "user=$user,host=localhost,addr=127.0.0.1" 2>/dev/null | awk '
        $1=="permitrootlogin" && $2=="no" { root=1 }
        $1=="x11forwarding" && $2=="no" { x11=1 }
        $1=="passwordauthentication" && $2=="yes" { password=1 }
        $1=="permitemptypasswords" && $2=="no" { empty=1 }
        END { exit !(root && x11 && password && empty) }
    '; then printf 'Expected SSH policy applies to %s.\n' "$user"
    else fail "SSH effective policy differs for $user."; fi
done
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is inactive."; fi
done
for port in 22 25; do
    if listening=$(ss -H -ltn "sport = :$port") && [[ -n "$listening" ]]; then
        printf 'TCP %s is listening.\n' "$port"
    else fail "TCP $port is not listening."; fi
done
if ufw status | grep -Fx 'Status: active' >/dev/null; then printf 'UFW is active.\n'
else fail 'UFW is inactive.'; fi
printf 'Verification failures: %d\n' "$failures"
(( failures == 0 ))
