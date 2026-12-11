#!/usr/bin/env bash
# Read-only: verify the configured SMTP certificate and private key match.
set -uo pipefail
export LC_ALL=C

cert=$(postconf -hx smtpd_tls_cert_file 2>/dev/null)
key=$(postconf -hx smtpd_tls_key_file 2>/dev/null)
host=$(postconf -hx myhostname 2>/dev/null)
[[ "$cert" == /* && "$key" == /* && -f "$cert" && -f "$key" ]] ||
    { printf 'Configured SMTP certificate or key is unavailable.\n'; exit 1; }
cert_id=$(openssl x509 -in "$cert" -pubkey -noout 2>/dev/null | sha256sum)
key_id=$(openssl pkey -in "$key" -passin pass: -pubout 2>/dev/null | sha256sum)
empty_id=$(sha256sum </dev/null)
if [[ "$cert_id" == "$key_id" && "$cert_id" != "$empty_id" ]]; then
    printf 'SMTP certificate and key match.\n'
else
    printf 'Could not verify a matching SMTP certificate and key.\n'
    exit 1
fi
if openssl x509 -in "$cert" -noout -checkhost "$host" 2>/dev/null | grep -F 'does match certificate' >/dev/null; then
    printf 'SMTP certificate matches Postfix myhostname.\n'
else
    printf 'SMTP certificate does not match Postfix myhostname.\n'
fi
if openssl verify -purpose sslserver "$cert" >/dev/null 2>&1; then
    printf 'The VM system trust store accepts the SMTP certificate.\n'
else
    printf 'The VM system trust store does not accept the SMTP certificate.\n'
fi
if [[ "$cert" == /etc/ssl/certs/ssl-cert-snakeoil.pem ]]; then
    printf 'The SMTP certificate is the default locally generated Debian certificate.\n'
fi
