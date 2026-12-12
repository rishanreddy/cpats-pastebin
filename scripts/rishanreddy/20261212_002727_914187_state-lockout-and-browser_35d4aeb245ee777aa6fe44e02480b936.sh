#!/usr/bin/env bash
# Approved: (1) put the lockout options on the pam_faillock lines in common-auth,
# (2) make Chromium the gnome-www-browser alternative. No reboot, no service restart.
set -uo pipefail
export LC_ALL=C
umask 077

auth=/etc/pam.d/common-auth
opts='deny=5 unlock_time=1800 fail_interval=900'
backup=$(mktemp -d /root/afa-state-lockout-browser.XXXXXXXX)
printf 'Private backup: %s\n' "$backup"
results=()

core_ok() {
    local s
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do systemctl is-active --quiet "$s" || return 1; done
    ufw status | grep -Fx 'Status: active' >/dev/null
}
# Normalized module sequence of the auth stack, ignoring options we add.
shape() { awk '!/^[[:space:]]*(#|$)/ { printf "%s %s %s", $1, $2, $3; if ($3 ~ /pam_faillock/) printf " %s", $4; printf "\n" }' "$1"; }
restore_auth() {
    local t
    t=$(mktemp /etc/pam.d/.afa-auth.XXXXXXXX) && cp -a -- "$backup/common-auth.before" "$t" && mv -fT -- "$t" "$auth"
}

printf '\n===== 1: LOCKOUT OPTIONS ON THE PAM LINES =====\n'
(
    set -e
    [[ -f $auth && ! -L $auth ]]
    cp -a -- "$auth" "$backup/common-auth.before"
    core_ok
    grep -E '^[[:space:]]*auth[[:space:]].*pam_faillock\.so[[:space:]]+preauth' "$auth" >/dev/null
    grep -E '^[[:space:]]*auth[[:space:]].*pam_faillock\.so[[:space:]]+authfail' "$auth" >/dev/null
    awk -v o="$opts" '/^[[:space:]]*auth[[:space:]].*pam_faillock\.so[[:space:]]+(preauth|authfail)/ && !/deny=/ { print $0 " " o; next } { print }' \
        "$backup/common-auth.before" > "$backup/common-auth.staged"
    [[ "$(shape "$backup/common-auth.before")" == "$(shape "$backup/common-auth.staged")" ]]
    [[ "$(grep -cE 'pam_faillock\.so.*deny=5 unlock_time=1800 fail_interval=900' "$backup/common-auth.staged")" == 2 ]]
    cmp -s "$auth" "$backup/common-auth.before"
    t=$(mktemp /etc/pam.d/.afa-auth.XXXXXXXX)
    cp -a -- "$auth" "$t"; cat "$backup/common-auth.staged" > "$t"; mv -fT -- "$t" "$auth"
    [[ "$(shape "$auth")" == "$(shape "$backup/common-auth.before")" ]]
    [[ "$(grep -cE 'pam_faillock\.so.*deny=5' "$auth")" == 2 ]]
    grep -E '^[[:space:]]*auth[[:space:]].*pam_unix\.so' "$auth" >/dev/null
    ! grep -E 'nullok' "$auth" >/dev/null
    core_ok
    sudo -n -l -U pparker -- /usr/bin/true >/dev/null 2>&1
) && { results+=('1 lockout options on the PAM lines: applied'); printf 'common-auth faillock lines now:\n'; grep pam_faillock "$auth" | sed 's/^/  /'; } || {
    printf 'Step 1 failed verification; restoring the original common-auth.\n'
    restore_auth && results+=('1 lockout options: FAILED, original restored') || results+=('1 lockout options: FAILED, RESTORE NEEDS REVIEW')
}

printf '\n===== 2: gnome-www-browser ALTERNATIVE =====\n'
(
    set -e
    update-alternatives --query gnome-www-browser > "$backup/gnome-www-browser.before"
    grep -Fx 'Alternative: /usr/bin/chromium' "$backup/gnome-www-browser.before" >/dev/null
    update-alternatives --set gnome-www-browser /usr/bin/chromium >> "$backup/alternatives.log" 2>&1
    [[ "$(readlink -f /etc/alternatives/gnome-www-browser)" == /usr/bin/chromium ]]
    [[ "$(readlink -f /etc/alternatives/x-www-browser)" == /usr/bin/chromium ]]
    core_ok
) && { results+=('2 gnome-www-browser now Chromium: applied'); } || {
    prev_mode=$(awk '$1=="Status:" {print $2}' "$backup/gnome-www-browser.before" 2>/dev/null)
    prev_val=$(awk '$1=="Value:" {print $2}' "$backup/gnome-www-browser.before" 2>/dev/null)
    if [[ $prev_mode == auto ]]; then update-alternatives --auto gnome-www-browser >/dev/null 2>&1
    elif [[ -n $prev_val ]]; then update-alternatives --set gnome-www-browser "$prev_val" >/dev/null 2>&1; fi
    results+=('2 gnome-www-browser: FAILED, previous setting restored')
}

printf '\n===== SUMMARY =====\n'
printf '%s\n' "${results[@]}"
printf 'Alternatives now: x-www-browser=%s gnome-www-browser=%s\n' "$(readlink -f /etc/alternatives/x-www-browser)" "$(readlink -f /etc/alternatives/gnome-www-browser)"
core_ok && printf 'Required services and UFW are all active.\n' || printf 'WARNING: a required service or UFW is not active.\n'
printf 'Undo 1: copy %s/common-auth.before back to /etc/pam.d/common-auth. Undo 2: update-alternatives --auto gnome-www-browser\n' "$backup"
