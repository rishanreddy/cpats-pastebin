#!/usr/bin/env bash
# Mint 21 Arc Foundry. Lock root's local password and verify sudo authorization.
set -Eeuo pipefail
export LC_ALL=C
umask 077

fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
check_access() {
    visudo -c >/dev/null 2>&1 || fail 'Sudoers validation failed.'
    sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1 ||
        fail 'Sudo policy check failed for pparker.'
}
root_status() {
    local status
    status=$(passwd -S root 2>/dev/null) || return 1
    awk '$1=="root" {print $2}' <<<"$status"
}

(( EUID == 0 )) || fail 'Run with sudo from the pparker session.'
grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Expected Linux Mint 21.x.'
for tool in awk flock id mktemp passwd sudo visudo; do
    command -v "$tool" >/dev/null || fail "Required tool is missing: $tool."
done
exec 9>/run/mint21-account-privileges.lock
flock -n 9 || fail 'Another account repair is running.'
[[ $(id -u root 2>/dev/null) == 0 && -f /etc/shadow && ! -L /etc/shadow ]] ||
    fail 'Unexpected root account or shadow database.'
check_access

case $(root_status) in
    L) echo 'Verified root password is already locked and pparker has sudo authorization.'; exit 0 ;;
    P|NP) ;;
    *) fail 'Root password status is unavailable.' ;;
esac

backup=$(mktemp -d /root/mint21-root-password.XXXXXXXX)
awk -F: '$1 == "root" {print; n++} END {exit n != 1}' /etc/shadow >"$backup/root.shadow" ||
    fail 'Could not back up exactly one root shadow record.'
printf 'Private backup for targeted recovery: %s/root.shadow\n' "$backup"
passwd -l root >"$backup/passwd.log" 2>&1 ||
    fail 'passwd reported failure. See the private log.'
[[ $(root_status) == L ]] || fail 'Root password lock could not be verified.'
check_access
echo 'Verified root password is locked and pparker has sudo authorization.'
echo 'This check covers local password authentication. Review direct root SSH login separately.'
