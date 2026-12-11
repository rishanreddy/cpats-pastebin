#!/usr/bin/env bash
# Arc Foundry Mint 21. Remove Indexes from the audited standard /var/www block.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
config=/etc/apache2/apache2.conf
[[ -f $config && ! -L $config ]] || fail 'Expected regular Apache main configuration.'
healthy() {
    local path status body result
    systemctl is-active --quiet apache2.service || return 1
    for path in / /docs/; do
        result=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
            -sS --max-time 5 -w '\n%{http_code}' "http://wiki.arcfoundry.local$path" 2>/dev/null) || return 1
        status=${result##*$'\n'}
        body=${result%$'\n'*}
        [[ $status == 200 ]] || return 1
        if grep -Eiq '<title>Index of |<h1>Index of ' <<<"$body"; then return 1; fi
    done
}
healthy && apache2ctl configtest >/dev/null 2>&1 || fail 'Wiki or Apache baseline does not match the audit.'
backup=$(mktemp -d /root/mint21-apache-indexes.XXXXXXXX) || exit 2
cp -a "$config" "$backup/apache2.conf" || fail 'Could not back up Apache configuration.'
printf 'Private recovery file: %s/apache2.conf\n' "$backup"
stage=$(mktemp /etc/apache2/.mint21-indexes.XXXXXXXX) || exit 2
trap '[[ ! -f $stage ]] || rm -f -- "$stage"' EXIT
cp -a "$config" "$stage" || exit 2
awk '
    /^[[:space:]]*#/ {print; next}
    /^[[:space:]]*<Directory[[:space:]]+"?\/var\/www\/?"?>[[:space:]]*$/ {block=1; blocks++}
    block && /^[[:space:]]*Options[[:space:]]+Indexes[[:space:]]+FollowSymLinks[[:space:]]*$/ {
        sub(/Indexes[[:space:]]+/, "")
        changed++
    }
    /^[[:space:]]*<\/Directory>[[:space:]]*$/ {block=0}
    {print}
    END {exit(blocks!=1 || changed!=1)}
' "$backup/apache2.conf" >"$stage" || fail 'The expected single /var/www rule changed since the audit.'
cp -a "$stage" "$backup/apache2.conf.installed" &&
    cmp -s "$config" "$backup/apache2.conf" && mv -fT "$stage" "$config" ||
    fail 'Apache configuration changed during preflight or installation failed.'
verified=false
if apache2ctl configtest >"$backup/apache.log" 2>&1 &&
    systemctl reload apache2.service >>"$backup/apache.log" 2>&1; then
    for attempt in 1 2 3; do
        if healthy && cmp -s "$config" "$backup/apache2.conf.installed"; then verified=true; break; fi
        sleep 1
    done
fi
if [[ $verified == true ]]; then
    echo 'OK      Removed Indexes from the /var/www Options rule and validated Apache after reload.'
    echo 'OK      Wiki home and /docs/ return HTTP 200 without auto-generated directory listings.'
    echo 'LOCAL   Open a document from the portal to verify its download.'
    exit 0
fi
cmp -s "$config" "$backup/apache2.conf.installed" &&
    cp -a "$backup/apache2.conf" "$stage" && mv -fT "$stage" "$config" &&
    apache2ctl configtest >>"$backup/apache.log" 2>&1 &&
    systemctl reload apache2.service >>"$backup/apache.log" 2>&1 && healthy ||
    fail 'Validation failed and rollback needs local attention. See the private Apache log.'
fail 'Verification failed. Restored the original Apache configuration.'
