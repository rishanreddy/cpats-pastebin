#!/usr/bin/env bash
# Approved retry: preserve the existing local PAM stack and add only password
# quality/history and the empty-password restriction. Do not change credentials.
set -Eeuo pipefail
export LC_ALL=C
umask 077

backup=''
temp=''
applied=()
authorized=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
            slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
quality='password requisite pam_pwquality.so retry=3 minlen=14 difok=3 ucredit=-1 lcredit=-1 dcredit=-1 ocredit=-1 dictcheck=1 usercheck=1 enforce_for_root'
history='password requisite pam_pwhistory.so remember=5 retry=3 use_authtok enforce_for_root'
history_file=/etc/security/opasswd

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? file base restored=true
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )); then
        for file in "${applied[@]}"; do
            base="${file##*/}"
            if ! cmp -s -- "$file" "$backup/$base.staged"; then
                restored=false
            elif [[ -f "$backup/$base.before" ]]; then
                temp=$(mktemp "${file%/*}/.afa-restore.XXXXXXXX")
                if [[ -z "$temp" ]] ||
                    ! cp -a -- "$backup/$base.before" "$temp" ||
                    ! mv -fT -- "$temp" "$file"; then
                    restored=false
                    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
                fi
            else
                rm -f -- "$file" || restored=false
            fi
        done
        if (( ${#applied[@]} > 0 )); then
            if [[ "$restored" == true ]]; then printf 'Restored the prior PAM configuration.\n' >&2
            else printf 'PAM rollback needs attention; keep the recovery shell open.\n' >&2; fi
        fi
        if [[ -n "$backup" ]]; then printf 'Private backup: %s\n' "$backup" >&2; fi
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

password_status() {
    local name state
    for name in "${authorized[@]}"; do
        state=$(passwd -S "$name") || return 1
        [[ "$state" == "$name P "* ]] || return 1
        printf '%s\n' "$state"
    done
}

check_services() {
    local service
    for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    sudo -n -l -U pparker -- /usr/bin/true >/dev/null 2>&1 || fail 'Expected primary sudo policy is unavailable.'
}

validate_stacks() {
    awk -v quality="$quality" -v history="$history" '
        /^[[:space:]]*(#|$)/ { next }
        {
            if ($0 == quality) q++
            if ($0 == history) h++
            if ($1=="password" && /[[:space:]]pam_unix\.so[[:space:]]/) {
                u++
                if (previous != history || before_previous != quality ||
                    $0 !~ /[[:space:]]use_authtok([[:space:]]|$)/ ||
                    $0 !~ /[[:space:]]yescrypt([[:space:]]|$)/) bad=1
            }
            before_previous=previous; previous=$0
        }
        END { exit !(q==1 && h==1 && u==1 && !bad) }
    ' "$1" || fail 'The password quality and history chain failed validation.'
    awk '
        /^[[:space:]]*(#|$)/ { next }
        $1=="auth" {
            for (i=1;i<=NF;i++) {
                if ($i=="pam_unix.so") unix++
                if ($i ~ /^nullok(_secure)?$/) bad=1
            }
        }
        END { exit !(unix==1 && !bad) }
    ' "$2" || fail 'The common-auth configuration still allows empty passwords or lacks pam_unix.'
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
for module in pam_pwquality.so pam_pwhistory.so; do
    module_found=false
    for path in /usr/lib/*/security/"$module"; do
        if [[ -f "$path" ]]; then module_found=true; break; fi
    done
    [[ "$module_found" == true ]] || fail "Required PAM module missing: $module"
done
for extension in pwd pwi hwm; do
    [[ -s "/var/cache/cracklib/cracklib_dict.$extension" ]] || fail 'CrackLib dictionary component is unavailable.'
done
[[ -f "$history_file" && ! -L "$history_file" &&
   "$(stat -c '%a:%u:%g' "$history_file")" == 600:0:0 ]] || fail 'Password history is not a private root-owned file.'
for file in /etc/pam.d/common-password /etc/pam.d/common-auth; do
    [[ -f "$file" && ! -L "$file" && -O "$file" ]] || fail "Unexpected PAM stack: $file"
done

printf '\n===== PRIVATE BACKUP AND STAGED POLICY =====\n'
backup=$(mktemp -d /root/afa-state-pam-retry.XXXXXXXX)
printf 'Private backup: %s\n' "$backup"
password_status > "$backup/accounts.before" || fail 'Not all authorized accounts have working password metadata.'
cp -a /etc/pam.d/common-password "$backup/common-password.before"
cp -a /etc/pam.d/common-auth "$backup/common-auth.before"
cp -a "$history_file" "$backup/opasswd.before"

awk -v quality="$quality" -v history="$history" '
    /^[[:space:]]*(#|$)/ { print; next }
    $1=="password" {
        if ($0 ~ /pam_(pwquality|pwhistory|passwdqc|cracklib)\.so/) unexpected=1
        if ($0 ~ /[[:space:]]pam_unix\.so[[:space:]]/) {
            unix++
            if ($0 !~ /[[:space:]]yescrypt([[:space:]]|$)/ ||
                $0 ~ /[[:space:]]use_authtok([[:space:]]|$)/ || $0 ~ /#/) unexpected=1
            print quality
            print history
            print $0 " use_authtok"
            next
        }
    }
    { print }
    END { exit !(unix==1 && !unexpected) }
' "$backup/common-password.before" > "$backup/common-password.staged" ||
    fail 'The existing password stack no longer matches the expected layout.'
sed -E '/^[[:space:]]*auth[[:space:]].*pam_unix\.so/ s/(^|[[:space:]])nullok(_secure)?([[:space:]]|$)/\1\3/g' \
    "$backup/common-auth.before" > "$backup/common-auth.staged"
validate_stacks "$backup/common-password.staged" "$backup/common-auth.staged"

config=/etc/security/pwquality.conf
if [[ -e "$config" || -L "$config" ]]; then
    [[ -f "$config" && ! -L "$config" && -O "$config" ]] || fail 'Unexpected password-quality configuration file.'
    cp -a -- "$config" "$backup/pwquality.conf.before"
    awk '
        /^[[:space:]]*(minlen|difok|ucredit|lcredit|dcredit|ocredit|dictcheck|usercheck|enforcing)[[:space:]]*=/ { next }
        { print }
    ' "$backup/pwquality.conf.before" > "$backup/pwquality.conf.staged"
fi
printf '\n%s\n' '# AFA password policy' 'minlen = 14' 'difok = 3' 'ucredit = -1' 'lcredit = -1' \
    'dcredit = -1' 'ocredit = -1' 'dictcheck = 1' 'usercheck = 1' 'enforcing = 1' \
    >> "$backup/pwquality.conf.staged"

printf '\n===== APPLY ONLY THE VALIDATED FILES =====\n'
for file in "$config" /etc/pam.d/common-password /etc/pam.d/common-auth; do
    base="${file##*/}"
    temp=$(mktemp "${file%/*}/.afa-pam.XXXXXXXX")
    if [[ -f "$backup/$base.before" ]]; then
        cmp -s -- "$file" "$backup/$base.before" || fail "Configuration changed during staging: $base"
        cp -a -- "$backup/$base.before" "$temp"
    else
        [[ ! -e "$file" && ! -L "$file" ]] || fail "Configuration appeared while staging: $base"
        chmod 644 "$temp"
    fi
    cat "$backup/$base.staged" > "$temp"
    mv -fT -- "$temp" "$file"
    applied+=("$file")
    temp=''
done
validate_stacks /etc/pam.d/common-password /etc/pam.d/common-auth
password_status > "$backup/accounts.after" || fail 'An authorized account is not password-ready.'
cmp -s "$backup/accounts.before" "$backup/accounts.after" ||
    fail 'Password status or aging metadata changed unexpectedly.'
check_services

printf 'Password quality and five-password history are active; common-auth no longer allows empty passwords.\n'
printf 'All 20 authorized accounts retain their password and aging metadata. SSH, GDM, Postfix and CCS Client remain active.\n'
printf 'Undo: restore the prior common-auth and common-password together from %s.\n' "$backup"
