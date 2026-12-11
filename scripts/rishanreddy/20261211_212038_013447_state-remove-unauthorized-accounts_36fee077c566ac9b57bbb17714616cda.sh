#!/usr/bin/env bash
# Approved Debian 12 changes: remove two unauthorized login accounts.
# Keep their home directories and their existing numeric ownership.
set -Eeuo pipefail
export LC_ALL=C
umask 077

admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
users=(bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
targets=(vfontaine ekillmonger)
target_uids=(1002 1003)
backup=''

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
on_exit() {
    local status=$?
    if (( status != 0 )) && [[ -n "$backup" ]]; then
        printf 'Check which accounts were removed before retrying. Private backups: %s\n' "$backup" >&2
    fi
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_vm() {
    local name service smtp
    for name in "${admins[@]}" "${users[@]}"; do
        getent passwd "$name" >/dev/null || fail "Authorized account missing: $name"
    done
    visudo -c >/dev/null 2>&1 || fail 'Sudo configuration failed validation.'
    for name in "${admins[@]}"; do
        sudo -n -l -U "$name" -- /usr/bin/true >/dev/null 2>&1 ||
            fail "Expected sudo access unavailable for $name."
    done
    for service in gdm.service postfix@-.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    smtp=$(ss -H -ltn 'sport = :25')
    [[ -n "$smtp" ]] || fail 'Postfix SMTP port 25 is not listening.'
}

local_account() {
    awk -F: -v name="$1" '$1 == name { print; count++ } END { if (count > 1) exit 1 }' /etc/passwd
}

check_no_processes() {
    local processes status=0
    processes=$(ps -U "$1" -u "$1" -o pid= 2>&1) || status=$?
    [[ -z "$processes" && "$status" -le 1 ]] || fail "UID $1 has running processes or could not be checked."
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_vm
if grep -Eq '^[[:space:]]*USERDEL_CMD[[:space:]]+[^[:space:]#]' /etc/login.defs; then
    fail 'A custom userdel command is configured; review its behavior before deleting accounts.'
fi
for hook in /etc/shadow-maint/userdel-pre.d/* /etc/shadow-maint/userdel-post.d/*; do
    if [[ -f "$hook" && -x "$hook" ]]; then
        fail 'A custom userdel hook is configured; review its behavior before deleting accounts.'
    fi
done

entries=()
home_stats=()
for index in "${!targets[@]}"; do
    name="${targets[index]}"
    expected_uid="${target_uids[index]}"
    expected_home="/home/$name"
    entry=$(local_account "$name") || fail "Duplicate local account records for $name."
    entries[index]="$entry"
    [[ -d "$expected_home" && ! -L "$expected_home" ]] || fail "Unexpected home path: $expected_home"
    home_stats[index]=$(stat -c '%d:%i:%u:%g:%a' -- "$expected_home")
    if [[ -z "$entry" ]]; then
        if getent passwd "$name" >/dev/null; then fail "$name exists in a nonlocal account source."; fi
        continue
    fi
    IFS=: read -r user placeholder uid gid gecos home shell <<< "$entry"
    [[ "$uid" == "$expected_uid" && "$home" == "$expected_home" ]] ||
        fail "UID or home changed for $name; compare with the README and prior inventory."
    if awk -F: -v uid="$uid" -v home="$home" -v name="$name" \
        '$1 != name && ($3 == uid || $6 == home) { found=1 } END { exit !found }' /etc/passwd; then
        fail "Another local user shares the UID or home of $name."
    fi
    check_no_processes "$uid"
done

printf '\n===== PRIVATE BACKUPS =====\n'
backup=$(mktemp -d /root/afa-state-accounts.XXXXXXXX)
for file in /etc/passwd /etc/shadow /etc/group /etc/gshadow /etc/subuid /etc/subgid; do
    if [[ -f "$file" ]]; then cp -a -- "$file" "$backup/"; fi
done
for name in "${targets[@]}"; do
    if [[ -f "/var/spool/cron/crontabs/$name" ]]; then
        cp -a -- "/var/spool/cron/crontabs/$name" "$backup/$name.crontab"
    fi
    if [[ -f "/var/mail/$name" ]]; then
        cp -a -- "/var/mail/$name" "$backup/$name.mail"
    fi
done
printf 'Private backup directory: %s\n' "$backup"

printf '\n===== REMOVE ONLY THE UNAUTHORIZED LOGIN ACCOUNTS =====\n'
for index in "${!targets[@]}"; do
    name="${targets[index]}"
    current=$(local_account "$name") || fail "Duplicate local account records for $name."
    [[ "$current" == "${entries[index]}" ]] || fail "Account record changed for $name during preflight."
    if [[ -n "$current" ]]; then
        check_no_processes "${target_uids[index]}"
        userdel -- "$name" > "$backup/$name.userdel.log" 2>&1 || fail "Account removal failed for $name."
        printf 'Removed account: %s\n' "$name"
    else
        printf 'Account already absent: %s\n' "$name"
    fi
    if getent passwd "$name" >/dev/null; then fail "Account still resolves after removal: $name"; fi
    [[ "$(stat -c '%d:%i:%u:%g:%a' -- "/home/$name")" == "${home_stats[index]}" ]] ||
        fail "Home directory metadata changed for $name."
    printf 'Preserved home directory: /home/%s\n' "$name"
done

printf '\n===== VERIFY AUTHORIZED ACCOUNTS AND REQUIRED SERVICES =====\n'
check_vm
printf 'All 20 authorized accounts remain, all seven admins retain sudo, and GDM, Postfix, and CCS Client are active.\n'
printf 'Undo: use the root-only backup to restore only the affected records and memberships, keeping any later account changes.\n'
