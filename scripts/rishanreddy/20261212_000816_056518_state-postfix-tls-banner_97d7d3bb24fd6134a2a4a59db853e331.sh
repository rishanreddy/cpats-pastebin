#!/usr/bin/env bash
# Approved: let postfix read its TLS key (ssl-cert group), enable opportunistic TLS with
# TLS-only authentication, and remove the version from the SMTP banner.
# Validated, reloaded (not restarted), and rolled back automatically on any failure.
set -Eeuo pipefail
export LC_ALL=C
umask 077

cfg=/etc/postfix/main.cf
backup=''
temp=''
group_added=false
cfg_changed=false
verified=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

smtp_addresses() { ss -H -ltn 'sport = :25' | awk '$1=="LISTEN" {print $4} $2=="LISTEN" {print $5}' | sort -u; }
smtp_master() {
    ss -H -ltnp 'sport = :25' | awk '
        { if (!match($0, /"master",pid=[0-9]+/)) { bad=1; next }
          o=substr($0,RSTART,RLENGTH); sub(/^.*pid=/,"",o); if (pid && o!=pid) bad=1; pid=o }
        END { if (bad || !pid) exit 1; print pid }'
}
smtp_ehlo() {
    timeout 12 bash -c '
        exec 3<>/dev/tcp/127.0.0.1/25 || exit 1
        IFS= read -r -t 8 line <&3 || exit 1
        printf "%s\n" "$line"
        case "$line" in 220*) ;; *) exit 1 ;; esac
        printf "EHLO localhost\r\n" >&3
        while IFS= read -r -t 8 line <&3; do
            printf "%s\n" "$line"
            case "$line" in 250\ *) break ;; 250-*) ;; *) exit 1 ;; esac
        done
        printf "QUIT\r\n" >&3
    ' | tr -d '\r'
}
check_core() {
    local s p l
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
        systemctl is-active --quiet "$s" || fail "$s is not active."
    done
    for p in 22 25; do
        l=$(ss -H -ltn "sport = :$p"); [[ -n $l ]] || fail "TCP $p is not listening."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
}

cleanup() {
    local status=$?
    trap - EXIT
    set +e
    [[ -n $temp ]] && rm -f -- "$temp"
    if (( status != 0 )) && [[ $verified == false ]]; then
        if [[ $cfg_changed == true && -f $backup/main.cf.before ]]; then
            temp=$(mktemp /etc/postfix/.afa-restore.XXXXXXXX)
            if cp -a -- "$backup/main.cf.before" "$temp" && mv -fT -- "$temp" "$cfg"; then
                postfix check >> "$backup/rollback.log" 2>&1 && systemctl reload postfix@-.service >> "$backup/rollback.log" 2>&1 &&
                    printf 'Restored the original Postfix main.cf and reloaded Postfix.\n' >&2
            else
                printf 'Could not restore main.cf automatically; backup is in %s\n' "$backup" >&2
            fi
        fi
        if [[ $group_added == true ]]; then
            gpasswd -d postfix ssl-cert >> "$backup/rollback.log" 2>&1 && printf 'Removed postfix from ssl-cert again.\n' >&2
        fi
        [[ -n $backup ]] && printf 'Private backup and logs: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f $cfg && ! -L $cfg ]] || fail 'Unexpected Postfix main.cf.'
getent group ssl-cert >/dev/null || fail 'The ssl-cert group does not exist.'
id postfix >/dev/null 2>&1 || fail 'The postfix user does not exist.'
check_core
before_master=$(smtp_master) || fail 'Could not identify the Postfix master process.'
before_listen=$(smtp_addresses)
smtp_ehlo >/dev/null || fail 'SMTP did not answer before the change.'

backup=$(mktemp -d /root/afa-state-postfix-tls.XXXXXXXX)
cp -a -- "$cfg" "$backup/main.cf.before"
postconf -h mynetworks smtpd_relay_restrictions disable_vrfy_command smtpd_helo_required inet_interfaces mydestination > "$backup/policy.before"
printf 'Private backup: %s\n' "$backup"

printf '\n===== LET POSTFIX READ ITS TLS KEY =====\n'
key=$(postconf -hx smtpd_tls_key_file); cert=$(postconf -hx smtpd_tls_cert_file)
[[ $key == /* && $cert == /* && -f $key && -f $cert ]] || fail 'The configured TLS certificate or key file is missing.'
if [[ " $(id -nG postfix) " != *' ssl-cert '* ]]; then
    gpasswd -a postfix ssl-cert >> "$backup/group.log" 2>&1 || fail 'Could not add postfix to ssl-cert.'
    group_added=true
fi
runuser -u postfix -- test -r "$key" || fail 'postfix still cannot read the TLS key.'
runuser -u postfix -- test -r "$cert" || fail 'postfix cannot read the TLS certificate.'
printf 'postfix can now read the TLS key and certificate.\n'

printf '\n===== STAGE AND APPLY POSTFIX SETTINGS =====\n'
cp -a /etc/postfix "$backup/staged-etc"
postconf -c "$backup/staged-etc" -e \
    smtpd_tls_security_level=may smtp_tls_security_level=may smtpd_tls_auth_only=yes smtpd_use_tls=yes \
    'smtpd_banner=$myhostname ESMTP $mail_name' >> "$backup/postfix.log" 2>&1 || fail 'Could not stage the new settings.'
cmp -s "$cfg" "$backup/main.cf.before" || fail 'main.cf changed during staging.'
temp=$(mktemp /etc/postfix/.afa-main.XXXXXXXX)
cp -a -- "$cfg" "$temp"; cat "$backup/staged-etc/main.cf" > "$temp"
mv -fT -- "$temp" "$cfg"; temp=''
cfg_changed=true
postfix check >> "$backup/postfix.log" 2>&1 || fail 'postfix check failed.'
for want in smtpd_tls_security_level=may smtp_tls_security_level=may smtpd_tls_auth_only=yes; do
    [[ "$(postconf -h "${want%%=*}")" == "${want#*=}" ]] || fail "${want%%=*} did not take effect."
done
[[ "$(postconf -h smtpd_banner)" == '$myhostname ESMTP $mail_name' ]] || fail 'The banner did not take effect.'
postconf -h mynetworks smtpd_relay_restrictions disable_vrfy_command smtpd_helo_required inet_interfaces mydestination |
    cmp -s - "$backup/policy.before" || fail 'A protected Postfix policy setting changed.'
systemctl reload postfix@-.service >> "$backup/postfix.log" 2>&1 || fail 'Postfix reload failed.'
sleep 3

printf '\n===== VERIFY =====\n'
[[ "$(smtp_master)" == "$before_master" && "$(smtp_addresses)" == "$before_listen" ]] || fail 'The SMTP master or listener changed.'
ehlo=$(smtp_ehlo) || fail 'SMTP did not answer after the reload.'
greeting=$(head -n 1 <<< "$ehlo")
if grep -E '[0-9]+\.[0-9]+\.[0-9]+' >/dev/null <<< "$greeting"; then fail 'The SMTP greeting still shows a version number.'; fi
grep -Eix '250[- ]STARTTLS' >/dev/null <<< "$ehlo" || fail 'STARTTLS is not offered after the change.'
tls=$(printf 'QUIT\n' | timeout 20 openssl s_client -starttls smtp -connect 127.0.0.1:25 2>&1 || true)
grep -E 'TLSv1\.[23]' >/dev/null <<< "$tls" || fail 'A real STARTTLS handshake did not succeed.'
check_core
verified=true
printf 'Greeting now: %s\n' "$greeting"
printf 'STARTTLS is offered and a real TLS handshake succeeded; authentication is allowed only over TLS.\n'
printf 'The same Postfix master and listeners stayed up; relay, HELO and VRFY settings are unchanged.\n'
printf 'Undo: restore %s/main.cf.before, reload Postfix, and run: gpasswd -d postfix ssl-cert\n' "$backup"
