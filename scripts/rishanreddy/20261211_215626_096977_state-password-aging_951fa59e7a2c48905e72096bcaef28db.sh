#!/usr/bin/env bash
# Approved: defaults and age fields for the 20 authorized Debian 12 accounts.
# Preserve credentials, last-change dates, account expirations and inactivity.
set -Eeuo pipefail
export LC_ALL=C
umask 077

users=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
       slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
config=/etc/login.defs
backup=''
temp=''
config_changed=false
updated=()

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? name old_min old_max old_warn restored=true
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then
        if [[ "$config_changed" == true ]]; then
            if cmp -s "$config" "$backup/login.defs.staged"; then
                temp=$(mktemp /etc/.afa-aging-restore.XXXXXXXX)
                if [[ -z "$temp" ]] || ! cp -a "$backup/login.defs.before" "$temp" ||
                    ! mv -fT -- "$temp" "$config"; then
                    restored=false
                    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
                fi
            else
                restored=false
            fi
        fi
        if (( ${#updated[@]} > 0 )); then
            while read -r name old_min old_max old_warn; do
                if [[ " ${updated[*]} " == *" $name "* ]]; then
                    chage -m "$old_min" -M "$old_max" -W "$old_warn" "$name" \
                        >>"$backup/rollback.log" 2>&1 || restored=false
                fi
            done < "$backup/aging.before"
        fi
        if [[ "$restored" == false ]]; then printf 'Aging rollback needs attention.\n' >&2
        elif [[ "$config_changed" == true ]] || (( ${#updated[@]} > 0 )); then
            printf 'Restored the original aging fields and defaults.\n' >&2
        fi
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
}

check_expiration() {
    local user="$1"
    awk -F: -v user="$user" -v today="$today" '
        $1==user {
            found++
            if ($3 !~ /^[0-9]+$/ || $3>today ||
                ($3==0 && user!="hhogan") || ($3>0 && today-$3>=90)) bad=1
            if ($8!="" && $8!=-1 && ($8 !~ /^[0-9]+$/ || $8<=today)) bad=1
        }
        END { exit !(found==1 && !bad) }
    ' /etc/shadow
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$config" && ! -L "$config" && -O "$config" ]] || fail 'Unexpected login.defs file.'
check_services
today=$(( $(date -u +%s) / 86400 ))

printf '\n===== BACK UP ORIGINAL AGING VALUES =====\n'
backup=$(mktemp -d /root/afa-state-aging.XXXXXXXX)
cp -a "$config" "$backup/login.defs.before"
cp -a /etc/shadow "$backup/shadow.before"
printf 'Private backup: %s\n' "$backup"
for name in "${users[@]}"; do
    status=$(passwd -S "$name")
    read -r user state last min max warn inactive <<< "$status"
    [[ "$user" == "$name" && "$state" == P &&
       "$min" =~ ^-?[0-9]+$ && "$max" =~ ^-?[0-9]+$ && "$warn" =~ ^-?[0-9]+$ ]] ||
        fail "Unexpected aging metadata for $name."
    printf '%s %s %s %s\n' "$name" "$min" "$max" "$warn" >> "$backup/aging.before"
    check_expiration "$name" || fail "The new settings could expire $name or need account review."
done

printf '\n===== SET AGING DEFAULTS AND AUTHORIZED ACCOUNT FIELDS =====\n'
awk '
    BEGIN { value["PASS_MAX_DAYS"]=90; value["PASS_MIN_DAYS"]=10; value["PASS_WARN_AGE"]=7 }
    $1 in value { if (!seen[$1]++) print $1 "\t" value[$1]; next }
    { print }
    END {
        if (!seen["PASS_MAX_DAYS"]) print "PASS_MAX_DAYS\t90"
        if (!seen["PASS_MIN_DAYS"]) print "PASS_MIN_DAYS\t10"
        if (!seen["PASS_WARN_AGE"]) print "PASS_WARN_AGE\t7"
    }
' "$backup/login.defs.before" > "$backup/login.defs.staged"
if ! cmp -s "$backup/login.defs.before" "$backup/login.defs.staged"; then
    temp=$(mktemp /etc/.afa-aging.XXXXXXXX)
    cp -a "$backup/login.defs.before" "$temp"
    cat "$backup/login.defs.staged" > "$temp"
    cmp -s "$config" "$backup/login.defs.before" || fail 'login.defs changed during staging.'
    mv -fT -- "$temp" "$config"
    config_changed=true
    temp=''
fi
for name in "${users[@]}"; do
    check_expiration "$name" || fail "Account expiration status changed during preflight: $name"
    updated+=("$name")
    chage -M 90 -m 10 -W 7 "$name" || fail "Could not set aging for $name."
done

printf '\n===== VERIFY CREDENTIALS AND EXPIRATION FLAGS WERE PRESERVED =====\n'
awk -F: -v users="${users[*]}" '
    BEGIN { count=split(users, list, " "); for (i=1;i<=count;i++) wanted[list[i]]=1 }
    FNR==NR {
        if ($1 in wanted) prior[$1]=$2 FS $3 FS $7 FS $8 FS $9
        next
    }
    $1 in wanted {
        seen++
        if (!($1 in prior) || prior[$1] != ($2 FS $3 FS $7 FS $8 FS $9) ||
            $4!=10 || $5!=90 || $6!=7) bad=1
    }
    END { exit !(seen==count && !bad) }
' "$backup/shadow.before" /etc/shadow ||
    fail 'Credentials, expiry flags, or aging values changed unexpectedly.'
cmp -s "$config" "$backup/login.defs.staged" || fail 'Aging defaults did not match the staged settings.'
check_services
printf 'Defaults and all 20 authorized accounts now use max=90, min=10, warning=7 days.\n'
printf 'Passwords, last-change dates (including any pending change for hhogan), inactive periods and account expirations are unchanged.\n'
printf 'Postfix, SSH, GDM and CCS Client remain active. Undo restores login.defs and only the saved min/max/warn fields.\n'
