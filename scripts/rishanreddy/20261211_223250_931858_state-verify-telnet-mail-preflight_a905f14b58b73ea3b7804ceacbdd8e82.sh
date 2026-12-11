#!/usr/bin/env bash
# Read-only: verify Telnet removal, then audit normal Postfix and system config.
# No credentials, key material, log contents or mail are printed or transmitted.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== TELNET REMOVAL VERIFICATION =====\n'
status=$(dpkg-query -W -f='${db:Status-Status}' inetutils-telnet 2>/dev/null) || status=absent
case "$status" in
    absent|not-installed|config-files) printf 'inetutils-telnet is no longer installed.\n' ;;
    *) fail "inetutils-telnet has unexpected status: $status" ;;
esac
if (cd /root/afa-state-telnet.Fvbnsz2g/packages && sha256sum -c SHA256SUMS >/dev/null 2>&1); then
    printf 'The private rollback package checksum matches.\n'
else
    fail 'Could not confirm the rollback package checksum.'
fi
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is not active."; fi
done
printf 'Verification failures: %d\n' "$failures"

printf '\n===== POSTFIX TRANSPORT AND AUTHENTICATION =====\n'
for option in smtpd_tls_security_level smtpd_tls_auth_only smtpd_sasl_auth_enable smtpd_helo_required \
    disable_vrfy_command smtpd_reject_unlisted_sender smtpd_reject_unlisted_recipient \
    smtpd_delay_reject smtpd_enforce_tls smtpd_tls_received_header; do
    value=$(postconf -h "$option" 2>/dev/null) || continue
    case "$value" in yes|no|none|may|encrypt) printf '%s: %s\n' "$option" "$value" ;; esac
done
cert=$(postconf -hx smtpd_tls_cert_file 2>/dev/null || true)
key=$(postconf -hx smtpd_tls_key_file 2>/dev/null || true)
if [[ "$cert" == /* && -f "$cert" ]] && openssl x509 -in "$cert" -noout -checkend 0 >/dev/null 2>&1; then
    printf 'Configured SMTP certificate is readable and has not expired.\n'
else
    printf 'No valid configured SMTP certificate was found.\n'
fi
if [[ "$key" == /* && -f "$key" && -r "$key" ]]; then
    printf 'Configured SMTP private-key file metadata: '
    stat -Lc '%U:%G %a' -- "$key"
else
    printf 'No readable SMTP key file is configured.\n'
fi
postconf -P | awk -F' = ' '
    $1 ~ /^smtp\/inet\/smtpd_(tls_|sasl_|helo_|client_|relay_)/ { print "SMTP service override:", $1; n++ }
    END { if (!n) print "No SMTP service override of these policy settings." }
'

printf '\n===== OTHER CHECKLIST ITEMS =====\n'
for package in clamav clamav-daemon avahi-daemon cups-browsed; do
    dpkg-query -W -f='${Package} ${db:Status-Status}\n' "$package" 2>/dev/null || true
done
/usr/sbin/sshd -T 2>/dev/null |
    awk '$1 ~ /^(logingracetime|maxauthtries)$/ && $2 ~ /^[0-9]+$/ {print $1,$2}'
for key in net.ipv4.conf.all.rp_filter net.ipv4.conf.default.rp_filter \
    net.ipv4.conf.default.accept_redirects net.ipv6.conf.default.accept_redirects \
    net.ipv4.conf.default.accept_source_route net.ipv6.conf.default.accept_source_route; do
    if value=$(sysctl -n "$key" 2>/dev/null) && [[ "$value" =~ ^[0-9]+$ ]]; then
        printf '%s = %s\n' "$key" "$value"
    fi
done
(( failures == 0 ))
