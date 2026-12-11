#!/usr/bin/env bash
# Approved changes: trust only loopback and the detected private /24, reject
# unauthorized relay requests, and disable SMTP VRFY. Keep Postfix running.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/postfix/main.cf
master=/etc/postfix/master.cf
backup=''
temp=''
applied=false
verified=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ "$applied" == true && "$verified" == false ]]; then
        if ! cmp -s "$config" "$backup/staged/main.cf"; then
            printf 'Postfix configuration changed concurrently. Review the private backup before restoring it.\n' >&2
        elif ! temp=$(mktemp /etc/postfix/.afa-restore.XXXXXXXX) ||
            ! cp -a -- "$backup/main.cf.before" "$temp" || ! mv -fT -- "$temp" "$config"; then
            printf 'Could not restore the original Postfix configuration automatically.\n' >&2
            if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
        elif postfix reload > "$backup/rollback-reload.log" 2>&1; then
            printf 'Restored the original Postfix configuration and reloaded the running service.\n' >&2
        else
            printf 'Original Postfix configuration restored, but its reload failed.\n' >&2
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

connected_network() {
    ip -o -4 route show table main scope link | awk '
        $1 ~ /^[0-9.]+\/[0-9]+$/ && / proto kernel / {
            split($1, net, "/"); split(net[1], octet, ".")
            if (net[2] != 24 || / linkdown([[:space:]]|$)/) { unexpected=1; next }
            if (octet[1]==10 || (octet[1]==172 && octet[2]>=16 && octet[2]<=31) ||
                (octet[1]==192 && octet[2]==168)) {
                count++
                subnet=$1
            } else unexpected=1
        }
        END {
            if (count != 1 || unexpected) exit 1
            print subnet
        }
    '
}

smtp_listeners() {
    ss -H -ltn 'sport = :25' |
        awk '$1 == "LISTEN" { print $4 } $2 == "LISTEN" { print $5 }' | sort -u
}

check_services() {
    local service
    for service in postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
}

policy_matches() {
    local actual_trust actual_relay actual_vrfy
    actual_trust=$(postconf "$@" -h mynetworks 2>/dev/null) || return 1
    actual_relay=$(postconf "$@" -h smtpd_relay_restrictions 2>/dev/null) || return 1
    actual_vrfy=$(postconf "$@" -h disable_vrfy_command 2>/dev/null) || return 1
    [[ "$actual_trust" == "$trust" && "$actual_relay" == "$relay" && "$actual_vrfy" == yes ]]
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
for file in "$config" "$master"; do
    [[ -f "$file" && ! -L "$file" && -O "$file" ]] || fail "Unexpected Postfix configuration file: $file"
done
check_services
before_listeners=$(smtp_listeners)
[[ -n "$before_listeners" ]] || fail 'SMTP is not listening on TCP 25.'
subnet=$(connected_network) || fail 'The VM does not have exactly the expected private /24.'
ip -o -6 route show table main | awk '
    $1 ~ /\// && / proto kernel / && tolower($1) !~ /^fe80:/ { unexpected=1 }
    END { exit unexpected }
' || fail 'A non-link-local IPv6 network is now present; review mail access first.'
postconf -M smtp/inet >/dev/null 2>&1 || fail 'Expected standard SMTP service definition is missing.'
postconf -P | awk -F' = ' '
    $1 ~ /^smtp\/inet\/(mynetworks|mynetworks_style|smtpd_(client|recipient|relay)_restrictions|smtpd_relay_before_recipient_restrictions|disable_vrfy_command)$/ { found=1 }
    END { exit found }
' || fail 'SMTP-specific policy overrides require review.'

printf '\n===== BACK UP AND STAGE MAIN.CF =====\n'
backup=$(mktemp -d /root/afa-state-postfix.XXXXXXXX)
mkdir "$backup/staged"
cp -a -- "$config" "$backup/main.cf.before"
cp -a -- "$master" "$backup/master.cf.before"
cp -a -- "$backup/main.cf.before" "$backup/staged/main.cf"
cp -a -- "$backup/master.cf.before" "$backup/staged/master.cf"
printf 'Private backups: %s\n' "$backup"

trust="127.0.0.0/8, [::1]/128, [::ffff:127.0.0.0]/104, $subnet"
relay='permit_mynetworks, permit_sasl_authenticated, reject_unauth_destination'
postconf -c "$backup/staged" -e \
    "mynetworks=$trust" "smtpd_relay_restrictions=$relay" 'disable_vrfy_command=yes' \
    > "$backup/staged-edits.log" 2>&1 || fail 'Could not build the staged Postfix configuration.'
policy_matches -c "$backup/staged" || fail 'The staged Postfix policy did not match the approved settings.'

if ! cmp -s "$backup/main.cf.before" "$backup/staged/main.cf"; then
    printf '\n===== VALIDATE AND RELOAD WITHOUT STOPPING POSTFIX =====\n'
    temp=$(mktemp /etc/postfix/.afa-main.cf.XXXXXXXX)
    cp -a -- "$backup/main.cf.before" "$temp"
    cat "$backup/staged/main.cf" > "$temp"
    cmp -s "$config" "$backup/main.cf.before" || fail 'Postfix main.cf changed during staging.'
    cmp -s "$master" "$backup/master.cf.before" || fail 'Postfix master.cf changed during staging.'
    [[ "$(connected_network)" == "$subnet" ]] || fail 'The detected private subnet changed during staging.'
    applied=true
    mv -fT -- "$temp" "$config"
    temp=''
    postfix check > "$backup/postfix-check.log" 2>&1 || fail 'Postfix configuration check failed.'
    policy_matches || fail 'The effective Postfix policy did not match the staged settings.'
    postfix reload > "$backup/postfix-reload.log" 2>&1 || fail 'Postfix reload failed.'
else
    printf 'Main.cf already matches the approved policy.\n'
fi

printf '\n===== VERIFY THE RUNNING SERVICE =====\n'
check_services
[[ "$(smtp_listeners)" == "$before_listeners" ]] || fail 'The addresses listening on SMTP TCP 25 changed.'
policy_matches || fail 'Effective Postfix policy failed verification.'
verified=true
printf 'Postfix trusts only loopback and the detected private /24; authenticated relaying is preserved.\n'
printf 'Unauthorized relay destinations are rejected and SMTP VRFY is disabled.\n'
printf 'Postfix is active and still listens on the same TCP 25 addresses. GDM and CCS Client are active.\n'
printf 'Undo: restore %s/main.cf.before to /etc/postfix/main.cf, check the configuration, and reload Postfix.\n' "$backup"
