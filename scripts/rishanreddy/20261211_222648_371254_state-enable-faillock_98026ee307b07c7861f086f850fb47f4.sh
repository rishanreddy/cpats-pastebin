#!/usr/bin/env bash
# Approved: five failed logins within 15 minutes trigger a 30-minute lockout.
# Preserve the existing Debian authentication behavior and recovery access.
set -Eeuo pipefail
export LC_ALL=C
umask 077

auth=/etc/pam.d/common-auth
policy=/etc/security/faillock.conf
users=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
       slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
backup=''
temp=''
installed_auth=false
installed_policy=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
restore_file() {
    local target="$1" name="${1##*/}"
    cmp -s -- "$target" "$backup/$name.staged" || return 1
    if [[ -f "$backup/$name.before" ]]; then
        temp=$(mktemp "${target%/*}/.afa-faillock-restore.XXXXXXXX") || return 1
        cp -a -- "$backup/$name.before" "$temp" && mv -fT -- "$temp" "$target" || return 1
        temp=''
    else
        rm -f -- "$target"
    fi
}

cleanup() {
    local status=$? restored=true
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then
        if [[ "$installed_auth" == true ]]; then restore_file "$auth" || restored=false; fi
        if [[ "$installed_policy" == true ]]; then restore_file "$policy" || restored=false; fi
        if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
        if [[ "$restored" == false ]]; then printf 'PAM rollback needs review; keep the recovery shell open.\n' >&2; fi
        printf 'Private backup: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service
    for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    visudo -c >/dev/null 2>&1 || fail 'Sudo policy did not validate.'
    sudo -n -l -U pparker -- /usr/bin/true >/dev/null 2>&1 || fail 'Expected primary sudo policy is missing.'
}

stage_auth() {
    awk '
        /^[[:space:]]*(#|$)/ { print; next }
        {
            normalized=$0
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", normalized)
            gsub(/[[:space:]]+/, " ", normalized)
            active++
            if (active==1 && normalized=="auth [success=1 default=ignore] pam_unix.so") {
                print "auth requisite pam_faillock.so preauth silent"
                print
                print "auth [default=die] pam_faillock.so authfail"
                print "auth [success=1 default=die] pam_faillock.so authsucc"
                next
            }
            if (active==2 && normalized=="auth requisite pam_deny.so") { print; next }
            if (active==3 && normalized=="auth required pam_permit.so") { print; next }
            unexpected=1
        }
        END { exit !(active==3 && !unexpected) }
    ' "$1"
}

validate_auth() {
    awk '
        BEGIN {
            expected[1]="auth requisite pam_faillock.so preauth silent"
            expected[2]="auth [success=1 default=ignore] pam_unix.so"
            expected[3]="auth [default=die] pam_faillock.so authfail"
            expected[4]="auth [success=1 default=die] pam_faillock.so authsucc"
            expected[5]="auth requisite pam_deny.so"
            expected[6]="auth required pam_permit.so"
        }
        /^[[:space:]]*(#|$)/ { next }
        {
            gsub(/^[[:space:]]+|[[:space:]]+$/, "")
            gsub(/[[:space:]]+/, " ")
            if ($0!=expected[++n]) mismatch=1
        }
        END { exit !(n==6 && !mismatch) }
    ' "$1"
}

apply_staged() {
    local target="$1" name="${1##*/}"
    temp=$(mktemp "${target%/*}/.afa-faillock.XXXXXXXX")
    if [[ -f "$backup/$name.before" ]]; then
        cmp -s -- "$backup/$name.before" "$target" || fail "$name changed during staging."
        cp -a -- "$backup/$name.before" "$temp"
    else
        [[ ! -e "$target" && ! -L "$target" ]] || fail "$name appeared during staging."
        chmod 644 "$temp"
    fi
    cat "$backup/$name.staged" > "$temp"
    mv -fT -- "$temp" "$target"
    temp=''
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
module_found=false
for module in /usr/lib/*/security/pam_faillock.so; do
    if [[ -f "$module" ]]; then module_found=true; break; fi
done
[[ "$module_found" == true ]] || fail 'The supported PAM lockout module is missing.'
[[ -f "$auth" && ! -L "$auth" && -O "$auth" ]] || fail 'Unexpected common-auth file.'
if [[ -e "$policy" || -L "$policy" ]]; then
    [[ -f "$policy" && ! -L "$policy" && -O "$policy" ]] || fail 'Unexpected faillock.conf file.'
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            name=$0; sub(/^[[:space:]]+/, "", name); sub(/[[:space:]=].*$/, "", name)
            if (name ~ /^(dir|even_deny_root|root_unlock_time|admin_group)$/) unexpected=1
        }
        END { exit unexpected }
    ' "$policy" || fail 'Existing custom lockout storage or administrator policy requires review.'
fi
for name in "${users[@]}"; do
    [[ ! -s "/run/faillock/$name" ]] || fail 'An authorized account has an existing failure tally. Review before enabling lockout.'
done
check_services

printf '\n===== BACK UP AND STAGE PAM LOCKOUT =====\n'
backup=$(mktemp -d /root/afa-state-faillock.XXXXXXXX)
cp -a "$auth" "$backup/common-auth.before"
printf 'Private backup: %s\n' "$backup"
stage_auth "$backup/common-auth.before" > "$backup/common-auth.staged" ||
    fail 'The existing common-auth stack differs from the reviewed layout.'
validate_auth "$backup/common-auth.staged" || fail 'The staged lockout control flow did not validate.'
if [[ -f "$policy" ]]; then
    cp -a "$policy" "$backup/faillock.conf.before"
    awk '/^[[:space:]]*(deny|unlock_time|fail_interval)[[:space:]]*=/ { next } { print }' \
        "$backup/faillock.conf.before" > "$backup/faillock.conf.staged"
fi
printf '\n%s\n' '# AFA login lockout policy' 'deny = 5' 'fail_interval = 900' 'unlock_time = 1800' \
    >> "$backup/faillock.conf.staged"

printf '\n===== APPLY AND VERIFY =====\n'
apply_staged "$policy"
installed_policy=true
apply_staged "$auth"
installed_auth=true
validate_auth "$auth" || fail 'The live authentication stack failed the control-flow check.'
cmp -s "$policy" "$backup/faillock.conf.staged" || fail 'The active lockout settings differ from the staged file.'
check_services
printf 'PAM records failed passwords, clears the tally after success, and locks non-root accounts for 30 minutes after five failed attempts within 15 minutes.\n'
printf 'SSH, GDM, Postfix and CCS Client are active. Test a successful sudo login before closing your recovery shell.\n'
printf 'Undo: restore common-auth.before and faillock.conf.before from %s.\n' "$backup"
