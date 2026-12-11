#!/usr/bin/env bash
# Approved changes: set a 60-second SSH login grace period and four tries.
# Preserve the active SSH listener and every other effective SSH setting.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/ssh/sshd_config
sshd=/usr/sbin/sshd
backup=''
temp=''
installed=false
verified=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ "$installed" == true && "$verified" == false ]]; then
        if ! cmp -s "$config" "$backup/sshd_config.staged"; then
            printf 'SSH config changed concurrently; review the private backup before restoring it.\n' >&2
        elif ! temp=$(mktemp /etc/ssh/.afa-restore.XXXXXXXX) ||
            ! cp -a -- "$backup/sshd_config.before" "$temp" || ! mv -fT -- "$temp" "$config"; then
            printf 'Could not restore the original SSH configuration automatically.\n' >&2
            if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
        elif "$sshd" -t > "$backup/rollback.log" 2>&1 &&
            systemctl reload ssh.service >> "$backup/rollback.log" 2>&1; then
            printf 'Restored the original SSH configuration and reloaded SSH.\n' >&2
        else
            printf 'The original SSH configuration was restored, but validation or reload failed.\n' >&2
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service listeners smtp
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    listeners=$(ss -H -ltnp 'sport = :22')
    [[ "$listeners" == *'"sshd"'* ]] || fail 'SSH is not listening on TCP 22.'
    smtp=$(ss -H -ltn 'sport = :25')
    [[ -n "$smtp" ]] || fail 'SMTP is not listening on TCP 25.'
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
}

check_scope() {
    local inputs=("$config") file
    for file in /etc/ssh/sshd_config.d/*.conf; do
        if [[ -e "$file" || -L "$file" ]]; then inputs+=("$file"); fi
    done
    # Any Match block or nonstandard Include needs review before editing the
    # globals: conditional settings can override a global restriction.
    awk -v main="$config" '
        /^[[:space:]]*(#|$)/ { next }
        {
            directive=tolower($1)
            sub(/=.*/, "", directive)
            if (directive == "match") unexpected=1
            if (directive == "include" &&
                (FILENAME != main || $2 != "/etc/ssh/sshd_config.d/*.conf" || (NF>2 && $3 !~ /^#/)))
                unexpected=1
        }
        END { exit unexpected }
    ' "${inputs[@]}" || fail 'An SSH Match block or nonstandard Include requires review.'
}

check_changed_settings() {
    local output="$1"
    grep -Fx 'logingracetime 60' "$output" >/dev/null ||
        fail 'SSH login grace period does not match 60 seconds.'
    grep -Fx 'maxauthtries 4' "$output" >/dev/null ||
        fail 'SSH authentication limit does not match four attempts.'
    awk '$1 != "logingracetime" && $1 != "maxauthtries"' "$output" \
        > "$backup/effective.other-to-compare"
    cmp -s "$backup/effective.other-before" "$backup/effective.other-to-compare" ||
        fail 'An SSH setting outside the approved scope changed.'
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$config" && ! -L "$config" && -O "$config" ]] || fail 'Unexpected SSH configuration file.'
check_services
check_scope

printf '\n===== BACK UP AND VALIDATE SSH CONFIGURATION =====\n'
backup=$(mktemp -d /root/afa-state-ssh-limits.XXXXXXXX)
cp -a -- "$config" "$backup/sshd_config.before"
printf 'Private backups: %s\n' "$backup"
"$sshd" -T > "$backup/effective.before" 2>"$backup/sshd-validation.log" ||
    fail 'Existing SSH configuration did not validate.'
awk '$1 != "logingracetime" && $1 != "maxauthtries"' "$backup/effective.before" \
    > "$backup/effective.other-before"
if grep -Fx 'logingracetime 60' "$backup/effective.before" >/dev/null &&
    grep -Fx 'maxauthtries 4' "$backup/effective.before" >/dev/null; then
    printf 'SSH already has both approved settings.\n'
    exit 0
fi
# SSH uses the first global value it reads, so put these settings before Include.
{
    printf '%s\n' '# AFA SSH login limits' 'LoginGraceTime 60' 'MaxAuthTries 4'
    cat "$backup/sshd_config.before"
} > "$backup/sshd_config.staged"
"$sshd" -t -f "$backup/sshd_config.staged" >> "$backup/sshd-validation.log" 2>&1 ||
    fail 'Staged SSH configuration did not validate.'
"$sshd" -T -f "$backup/sshd_config.staged" > "$backup/effective.staged" 2>>"$backup/sshd-validation.log" ||
    fail 'Could not read the staged SSH settings.'
check_changed_settings "$backup/effective.staged"

printf '\n===== RELOAD AND VERIFY THE RUNNING SERVICE =====\n'
temp=$(mktemp /etc/ssh/.afa-sshd-config.XXXXXXXX)
cp -a -- "$backup/sshd_config.before" "$temp"
cat "$backup/sshd_config.staged" > "$temp"
cmp -s "$config" "$backup/sshd_config.before" || fail 'SSH configuration changed during staging.'
installed=true
mv -fT -- "$temp" "$config"
temp=''
check_scope
"$sshd" -t >> "$backup/sshd-validation.log" 2>&1 || fail 'Live SSH config failed validation.'
"$sshd" -T > "$backup/effective.after" 2>>"$backup/sshd-validation.log" ||
    fail 'Could not read the live SSH settings.'
check_changed_settings "$backup/effective.after"
systemctl reload ssh.service > "$backup/ssh-reload.log" 2>&1 || fail 'SSH reload failed.'
check_services
verified=true
printf 'SSH now allows 60 seconds and four authentication attempts per connection. All other effective SSH settings were preserved.\n'
printf 'SSH is listening on TCP 22; Postfix is listening on TCP 25. UFW, GDM and the CCS Client remain active.\n'
printf 'Undo: restore %s/sshd_config.before, validate with sshd -t, and reload ssh.service.\n' "$backup"
