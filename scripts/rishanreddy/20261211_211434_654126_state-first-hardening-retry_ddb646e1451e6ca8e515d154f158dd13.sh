#!/usr/bin/env bash
# Approved Debian 12 batch: disable the confirmed cron-backed listener, block
# root login through GDM, lock root's password, and correct two sudo memberships.
set -Eeuo pipefail
export LC_ALL=C
umask 077

admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
standard_users=(slang elensherr)
gdm_files=(/etc/pam.d/gdm-password /etc/pam.d/gdm-autologin)
smartcard=/etc/pam.d/gdm-smartcard
smartcard_target=''
root_guard='auth requisite pam_succeed_if.so uid != 0 quiet'
backup=''
temp=''
phase=preflight

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local result=$?
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( result != 0 )); then
        case "$phase" in
            preflight|backup) printf 'Stopped during %s before applying any fixes.\n' "$phase" >&2 ;;
            *) printf 'Stopped during %s. Completed fixes remain in place.\n' "$phase" >&2 ;;
        esac
        if [[ -n "$backup" ]]; then printf 'Private backups: %s\n' "$backup" >&2; fi
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service smtp
    for service in gdm.service postfix@-.service ccsclient.service cron.service; do
        systemctl is-active --quiet "$service" || fail "Expected service inactive: $service"
    done
    smtp=$(ss -H -ltn 'sport = :25')
    [[ -n "$smtp" ]] || fail 'No SMTP listener on port 25.'
}

has_sudo_group() {
    local groups
    groups=$(id -nG "$1") || fail "Could not query groups for $1."
    [[ " $groups " == *' sudo '* ]]
}

check_admins() {
    local name
    visudo -c >/dev/null 2>&1 || fail 'Sudo policy validation failed.'
    for name in "${admins[@]}"; do
        has_sudo_group "$name" || fail "Authorized administrator lacks sudo group: $name"
        sudo -n -l -U "$name" -- /bin/true >/dev/null 2>&1 ||
            fail "Authorized administrator lacks the expected sudo policy: $name"
    done
}

gdm_guard_first() {
    awk -v guard="$root_guard" '
        NF && $1 !~ /^#/ { found = ($0 == guard); exit }
        END { exit !found }
    ' "$1"
}

# Match the single observed job by schedule, executable name and port.
# The cron command itself is never written to the public output.
cron_without_listener() {
    awk -v count_file="$2" '
        $1 == "*" && $2 == "*" && $3 == "*" && $4 == "*" && $5 == "*" &&
        /(^|[[:space:]])([^[:space:]]*\/)?(ncat|nc|netcat)([[:space:]]|$)/ &&
        /(^|[[:space:]])7990([[:space:]]|$)/ { removed++; next }
        { print }
        END { print removed + 0 > count_file }
    ' "$1"
}

save_root_cron() {
    if crontab -u root -l > "$1" 2> "$backup/crontab.stderr"; then
        return
    fi
    grep -Fxq 'no crontab for root' "$backup/crontab.stderr" ||
        fail 'Could not read root crontab.'
    : > "$1"
}

listener_pid() {
    local listeners
    listeners=$(ss -H -ltnp 'sport = :7990') || return 1
    [[ -n "$listeners" ]] || return 0
    printf '%s\n' "$listeners" | awk '
        {
            if ($0 !~ /users:\(\("ncat",pid=[0-9]+,fd=[0-9]+\)\)[[:space:]]*$/) exit 1
            sub(/^.*"ncat",pid=/, "")
            sub(/,.*/, "")
            if (pid && pid != $0) exit 1
            pid = $0
        }
        END { if (pid) print pid }
    '
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
check_admins
primary_before=$(passwd -S pparker)
[[ "$primary_before" == 'pparker P '* ]] || fail 'Primary account is not password-ready.'
for name in "${standard_users[@]}"; do
    primary_group=$(id -gn "$name") || fail "Could not query the primary group for $name."
    [[ "$primary_group" != sudo ]] || fail "Sudo is the primary group for $name."
done
for service in gdm-fingerprint gdm-pin; do
    file="/etc/pam.d/$service"
    if [[ -e "$file" || -L "$file" ]]; then gdm_files+=("$file"); fi
done
# Debian manages the smart-card stack with update-alternatives. Edit the
# selected GDM file without replacing the alternatives symlink.
if [[ -L "$smartcard" ]]; then
    [[ "$(readlink -- "$smartcard")" == /etc/alternatives/gdm-smartcard ]] ||
        fail 'Unexpected GDM smart-card symlink.'
    smartcard_target=$(readlink -f -- "$smartcard")
    case "$smartcard_target" in
        /etc/pam.d/gdm-smartcard-sssd-exclusive|/etc/pam.d/gdm-smartcard-sssd-or-password|/etc/pam.d/gdm-smartcard-pkcs11-exclusive)
            gdm_files+=("$smartcard_target") ;;
        *) fail 'Unknown GDM smart-card alternative.' ;;
    esac
elif [[ -e "$smartcard" ]]; then
    gdm_files+=("$smartcard")
fi
module_found=false
for module in /usr/lib/security/pam_succeed_if.so /usr/lib/*/security/pam_succeed_if.so; do
    if [[ -f "$module" ]]; then module_found=true; break; fi
done
[[ "$module_found" == true ]] || fail 'PAM module pam_succeed_if.so is unavailable.'
for file in "${gdm_files[@]}"; do
    [[ -f "$file" && ! -L "$file" && -s "$file" ]] || fail "Unexpected GDM PAM file: $file"
done
pid_before=$(listener_pid) || fail 'Port 7990 has an unexpected listener or more than one process.'

phase=backup
backup=$(mktemp -d /root/afa-state-first.XXXXXXXX)
cp -a /etc/shadow /etc/group /etc/gshadow "${gdm_files[@]}" "$backup/"
save_root_cron "$backup/root.crontab.before"
cron_without_listener "$backup/root.crontab.before" "$backup/cron.matches" > "$backup/root.crontab.clean"
matches=$(< "$backup/cron.matches")
case "$matches" in
    1) ;;
    0) [[ -z "$pid_before" ]] || fail 'Listener found without the expected cron entry; nothing was modified.' ;;
    *) fail 'More than one possible cron entry; nothing was modified.' ;;
esac
printf 'Private backups: %s\n' "$backup"

phase='cron and listener cleanup'
printf '\n===== DISABLE THE CONFIRMED CRON JOB AND LISTENER =====\n'
if [[ "$matches" == 1 ]]; then
    save_root_cron "$backup/root.crontab.current"
    cmp -s "$backup/root.crontab.before" "$backup/root.crontab.current" ||
        fail 'Root crontab changed during preflight.'
    crontab -u root "$backup/root.crontab.clean" 2> "$backup/crontab.install.stderr" ||
        fail 'Could not install the edited root crontab.'
    save_root_cron "$backup/root.crontab.after"
    cmp -s "$backup/root.crontab.clean" "$backup/root.crontab.after" ||
        fail 'Root crontab verification failed.'
    printf 'Removed exactly one root cron job.\n'
fi
pid=$(listener_pid) || fail 'Port 7990 now has an unexpected listener.'
if [[ -n "$pid" ]]; then
    if [[ -r "/proc/$pid/comm" ]] && [[ "$(< "/proc/$pid/comm")" == ncat ]]; then
        kill -TERM "$pid" 2>/dev/null || true
    fi
fi

phase='GDM and root password policy'
printf '\n===== BLOCK ROOT LOGIN THROUGH GDM =====\n'
for file in "${gdm_files[@]}"; do
    original="$backup/${file##*/}"
    if gdm_guard_first "$original"; then continue; fi
    temp=$(mktemp /etc/pam.d/.afa-gdm.XXXXXXXX)
    cp -a -- "$original" "$temp"
    awk -v guard="$root_guard" '
        NR == 1 && /^#%PAM-/ { print; print guard; next }
        NR == 1 { print guard }
        { print }
    ' "$original" > "$temp"
    cmp -s "$original" "$file" || fail "GDM configuration changed during preflight: ${file##*/}"
    mv -fT -- "$temp" "$file"
    temp=''
done
root_status=$(passwd -S root)
if [[ "$root_status" != 'root L '* ]]; then
    passwd -l root > "$backup/passwd-lock.log" 2>&1 || fail 'Could not lock the root password.'
fi
root_status=$(passwd -S root)
[[ "$root_status" == 'root L '* ]] || fail 'Root password is not locked.'
for file in "${gdm_files[@]}"; do
    gdm_guard_first "$file" || fail "GDM root guard is not first in ${file##*/}."
done
if [[ -n "$smartcard_target" ]]; then
    [[ "$(readlink -f -- "$smartcard")" == "$smartcard_target" ]] ||
        fail 'GDM smart-card alternative changed during this batch.'
fi
[[ "$(passwd -S pparker)" == "$primary_before" ]] || fail 'Primary account password status changed.'
printf 'Root password is locked; GDM login stacks deny UID 0. Primary login was preserved.\n'

phase='sudo membership cleanup'
printf '\n===== CORRECT SUDO MEMBERSHIPS =====\n'
for name in "${standard_users[@]}"; do
    if has_sudo_group "$name"; then
        gpasswd -d "$name" sudo > "$backup/gpasswd-$name.log" 2>&1 ||
            fail "Could not remove $name from sudo."
    fi
    getent passwd "$name" >/dev/null || fail "Authorized account is missing: $name"
    if has_sudo_group "$name"; then fail "Unexpected sudo membership remains for $name."; fi
    if sudo -n -l -U "$name" >/dev/null 2>&1; then
        printf 'Review separately: %s still has a sudo rule outside group membership.\n' "$name"
    else
        printf '%s is outside the sudo group and has no sudo grant reported.\n' "$name"
    fi
done
check_admins

phase=verification
printf '\n===== VERIFY REQUIRED SERVICES AND THE NEXT CRON CYCLE =====\n'
check_services
sleep 65
remaining=$(ss -H -ltn 'sport = :7990')
[[ -z "$remaining" ]] || fail 'TCP port 7990 is still listening after a cron cycle.'
check_services
printf 'TCP 7990 remains closed after a cron cycle. SMTP port 25 is listening.\n'
printf 'GDM, Postfix, CCS Client and cron remain active. All seven admins retain sudo.\n'
printf 'Undo if needed: restore individual GDM PAM files from %s; restore only the saved root credential fields or re-add an individual group member as appropriate.\n' "$backup"
