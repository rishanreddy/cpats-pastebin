#!/usr/bin/env bash
# Approved password-policy batch. No account passwords or aging fields change.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077

authorized=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
            slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
stacks=(common-auth common-account common-password common-session common-session-noninteractive)
profiles=(afa-state-pwquality afa-state-pwhistory)
created_profiles=()
quality_config=/etc/security/pwquality.conf
history=/etc/security/opasswd
backup=''
selection=''
changed=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? restored=true file profile response
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ "$changed" == true ]]; then
        for file in "${stacks[@]}"; do
            cp -a -- "$backup/pam.d/$file" "/etc/pam.d/$file" >>"$backup/rollback.log" 2>&1 || restored=false
        done
        if [[ -d "$backup/pam-state.before" ]]; then
            cp -a -- "$backup/pam-state.before/." /var/lib/pam/ >>"$backup/rollback.log" 2>&1 || restored=false
        fi
        response=$(printf 'SET libpam-runtime/profiles %s\n' "$selection" |
            debconf-communicate libpam-runtime 2>>"$backup/rollback.log")
        [[ "$?" == 0 && "$response" =~ ^0([[:space:]]|$) ]] || restored=false
        for profile in "${created_profiles[@]}"; do
            if cmp -s -- "$backup/$profile.staged" "/usr/share/pam-configs/$profile"; then
                rm -f -- "/usr/share/pam-configs/$profile" >>"$backup/rollback.log" 2>&1 || restored=false
            else
                restored=false
            fi
        done
        if [[ -f "$backup/pwquality.conf.before" ]]; then
            cp -a -- "$backup/pwquality.conf.before" "$quality_config" >>"$backup/rollback.log" 2>&1 || restored=false
        elif [[ -f "$quality_config" ]]; then
            mv -- "$quality_config" "$backup/pwquality.conf.after-failure" >>"$backup/rollback.log" 2>&1 || restored=false
        fi
        if [[ "$restored" == true ]]; then
            printf 'Restored the original PAM stacks and profile selections. The package may remain installed.\n' >&2
        else
            printf 'PAM rollback needs attention. Use the open recovery shell and private rollback log.\n' >&2
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

module_present() {
    local file
    for file in "/usr/lib/security/$1" /usr/lib/*/security/"$1"; do
        if [[ -f "$file" ]]; then return 0; fi
    done
    return 1
}

account_status() {
    local name status
    for name in "${authorized[@]}"; do
        status=$(passwd -S "$name") || return 1
        [[ "$status" == "$name P "* ]] || return 1
        printf '%s\n' "$status"
    done
}

check_services() {
    local service
    for service in gdm.service ssh.service postfix@-.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    /usr/sbin/sshd -t >/dev/null 2>&1 || fail 'SSH configuration validation failed.'
    visudo -c >/dev/null 2>&1 || fail 'Sudo configuration validation failed.'
    sudo -n -l -U pparker -- /usr/bin/true >/dev/null 2>&1 || fail 'The primary user lacks the expected sudo policy.'
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
module_present pam_pwhistory.so || fail 'The packaged PAM password-history module is missing.'
for file in "${stacks[@]}"; do
    [[ -f "/etc/pam.d/$file" && ! -L "/etc/pam.d/$file" ]] || fail "Unexpected PAM stack: $file"
done
for file in "$quality_config" "$history"; do
    if [[ -e "$file" || -L "$file" ]]; then
        [[ -f "$file" && ! -L "$file" && -O "$file" ]] || fail "Unexpected security file: $file"
    fi
done
if [[ -f "$history" && "$(stat -c '%a:%u:%g' "$history")" != 600:0:0 ]]; then
    fail 'Password history requires a separate permission review.'
fi
for extension in pwd pwi hwm; do
    [[ -s "/var/cache/cracklib/cracklib_dict.$extension" ]] || fail 'The CrackLib dictionary needs review.'
done
printf '\n===== PRIVATE CONFIGURATION BACKUP =====\n'
backup=$(mktemp -d /root/afa-state-pam.XXXXXXXX)
cp -a /etc/pam.d /usr/share/pam-configs "$backup/"
if [[ -d /var/lib/pam ]]; then cp -a /var/lib/pam "$backup/pam-state.before"; fi
if [[ -f "$quality_config" ]]; then cp -a "$quality_config" "$backup/pwquality.conf.before"; fi
if [[ -f "$history" ]]; then cp -a "$history" "$backup/opasswd.before"; fi
account_status > "$backup/password-status.before" ||
    fail 'Not all authorized accounts are password-ready.'
selection=$(printf 'GET libpam-runtime/profiles\n' | debconf-communicate libpam-runtime 2>"$backup/debconf.stderr")
case "$selection" in
    '0 '*) selection=${selection#0 } ;;
    *) fail 'Could not save the current PAM profile selections.' ;;
esac
printf '%s\n' "$selection" > "$backup/profile-selection.before"
printf 'Private backups: %s\n' "$backup"

printf '\n===== INSTALL THE APPROVED PASSWORD-QUALITY MODULE =====\n'
if ! module_present pam_pwquality.so; then
    plan=$(apt-get -s -o Debug::NoLocking=1 --no-install-recommends install libpam-pwquality 2>"$backup/apt.stderr") ||
        fail 'The password-quality package simulation failed.'
    awk '/^(Remv|Purg) / { unexpected=1 }
         /^Inst / { if ($2 != "libpam-pwquality" || $3 ~ /^\[/) unexpected=1; else quality=1 }
         END { exit !(quality && !unexpected) }' <<< "$plan" ||
        fail 'The install plan no longer matches the approved package.'
    changed=true
    apt-get -o DPkg::Lock::Timeout=120 -o Acquire::Retries=1 -o Acquire::https::Timeout=25 \
        --no-install-recommends --no-remove -y install libpam-pwquality \
        > "$backup/apt-install.log" 2>&1 || fail 'Password-quality package installation failed.'
fi
module_present pam_pwquality.so || fail 'The password-quality module did not install.'

printf '\n===== CONFIGURE PASSWORD QUALITY AND HISTORY =====\n'
quality_rule='requisite pam_pwquality.so retry=3 minlen=14 difok=3 ucredit=-1 lcredit=-1 dcredit=-1 ocredit=-1 dictcheck=1 usercheck=1 enforce_for_root'
history_rule='requisite pam_pwhistory.so remember=5 retry=3 enforce_for_root'
printf '%s\n' \
    'Name: AFA password quality' 'Default: yes' 'Priority: 1024' 'Password-Type: Primary' \
    'Password:' " $quality_rule" 'Password-Initial:' " $quality_rule" \
    > "$backup/${profiles[0]}.staged"
printf '%s\n' \
    'Name: AFA password history' 'Default: yes' 'Priority: 1000' 'Password-Type: Primary' \
    'Password:' " $history_rule use_authtok" 'Password-Initial:' " $history_rule" \
    > "$backup/${profiles[1]}.staged"
for profile in "${profiles[@]}"; do
    target="/usr/share/pam-configs/$profile"
    if [[ -e "$target" || -L "$target" ]]; then
        [[ -f "$target" && ! -L "$target" ]] &&
            cmp -s "$backup/$profile.staged" "$target" || fail "Conflicting PAM profile exists: $profile"
    fi
done

changed=true
for profile in "${profiles[@]}"; do
    if [[ ! -f "/usr/share/pam-configs/$profile" ]]; then
        (set -o noclobber; cat "$backup/$profile.staged" > "/usr/share/pam-configs/$profile") ||
            fail "Could not create the new PAM profile: $profile"
        created_profiles+=("$profile")
        chmod 644 "/usr/share/pam-configs/$profile"
    fi
done
if [[ ! -e "$history" ]]; then
    (set -o noclobber; : > "$history") || fail 'Could not initialize a private password-history file.'
fi
[[ -f "$history" && ! -L "$history" && "$(stat -c '%a:%u:%g' "$history")" == 600:0:0 ]] ||
    fail 'Password-history file permissions are unexpected.'

awk '
    /^[[:space:]]*(minlen|difok|ucredit|lcredit|dcredit|ocredit|dictcheck|usercheck|enforcing)[[:space:]]*=/ { next }
    { print }
' "$quality_config" > "$backup/pwquality.conf.staged"
printf '\n%s\n' '# AFA password quality' 'minlen = 14' 'difok = 3' 'ucredit = -1' 'lcredit = -1' \
    'dcredit = -1' 'ocredit = -1' 'dictcheck = 1' 'usercheck = 1' 'enforcing = 1' \
    >> "$backup/pwquality.conf.staged"
install -o root -g root -m 644 "$backup/pwquality.conf.staged" "$quality_config"
pam-auth-update --package --disable pwquality --enable "${profiles[@]}" \
    > "$backup/pam-auth-update.log" 2>&1 || fail 'Could not activate the approved PAM profiles.'
sed -i -E '/^[[:space:]]*auth[[:space:]].*pam_unix\.so/ s/(^|[[:space:]])nullok(_secure)?([[:space:]]|$)/\1\3/g' \
    /etc/pam.d/common-auth

printf '\n===== VERIFY THE ACTIVE PAM CONFIGURATION =====\n'
awk '
    /^[[:space:]]*(#|$)/ { next }
    /pam_pwquality\.so/ {
        quality=NR; q++
        if ($2!="requisite" || $0 !~ /minlen=14/ || $0 !~ /enforce_for_root/) bad=1
    }
    /pam_pwhistory\.so/ {
        history=NR; h++
        if ($2!="requisite" || $0 !~ /remember=5/ || $0 !~ /use_authtok/ || $0 !~ /enforce_for_root/) bad=1
    }
    /pam_unix\.so/ { unix=NR; u++; if ($0 !~ /use_authtok/ || $0 !~ /yescrypt/) bad=1 }
    END { exit !(q==1 && h==1 && u==1 && quality<history && history<unix && !bad) }
' /etc/pam.d/common-password || fail 'Password stack order or token passing failed verification.'
if grep -E '^[[:space:]]*auth[[:space:]].*pam_unix\.so[[:space:]].*[[:space:]]nullok(_secure)?([[:space:]]|$)|^[[:space:]]*auth[[:space:]].*pam_unix\.so[[:space:]]+nullok(_secure)?([[:space:]]|$)' \
    /etc/pam.d/common-auth >/dev/null; then
    fail 'An empty-password option remains in common-auth.'
fi
for file in "${stacks[@]}"; do
    references=$(awk '!/^[[:space:]]*#/ {
        for (i=1;i<=NF;i++) if ($i ~ /^pam_[[:alnum:]_]+\.so$/) print $i
    }' "/etc/pam.d/$file")
    while IFS= read -r module; do
        if [[ -n "$module" ]]; then module_present "$module" || fail "PAM module unavailable: $module"; fi
    done <<< "$references"
done
account_status > "$backup/password-status.after" || fail 'An authorized account is not password-ready.'
cmp -s "$backup/password-status.before" "$backup/password-status.after" ||
    fail 'Account password or aging metadata changed unexpectedly.'
check_services
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
changed=false

printf 'A 14-character minimum, all four character classes, dictionary checks, and five-password history are active.\n'
printf 'PAM no longer accepts empty passwords through common-auth. Existing password metadata is unchanged for all 20 authorized accounts.\n'
printf 'SSH, GDM, Postfix and the CCS Client remain active. Test sudo in a second terminal while keeping the recovery shell open.\n'
printf 'Undo uses the private backups at %s; restore common PAM stacks and their saved profile selections together.\n' "$backup"
