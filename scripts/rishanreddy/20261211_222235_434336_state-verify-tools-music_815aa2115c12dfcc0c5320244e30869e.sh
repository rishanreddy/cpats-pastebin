#!/usr/bin/env bash
# Read-only: verify the package and Music cleanup, and classify the /opt audio.
set -uo pipefail
export LC_ALL=C

failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
backup=/root/afa-state-tools-music.V8MUVlEw

printf '===== PACKAGE AND QUARANTINE VERIFICATION =====\n'
for package in aircrack-ng hashcat hashcat-data; do
    status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || status=absent
    case "$status" in
        absent|not-installed|config-files) printf '%s is not installed.\n' "$package" ;;
        *) fail "$package has unexpected status: $status" ;;
    esac
done
if (cd -- "$backup" && sha256sum -c SHA256SUMS >/dev/null 2>&1); then
    printf 'Private archive and rollback package checksums match.\n'
else
    fail 'The private archive or rollback package checksums could not be confirmed.'
fi
count=0
if [[ -r "$backup/quarantined.paths0" ]]; then
    while IFS= read -r -d '' relative; do
        full="/$relative"
        if [[ -e "$full" || -L "$full" ]]; then fail 'A quarantined file exists at its original path.'; fi
        count=$((count + 1))
    done < "$backup/quarantined.paths0"
fi
if [[ "$count" == 11 ]]; then printf 'Verified all 11 original Music paths are absent.\n'
else fail 'The expected 11 quarantine records were not found.'; fi
for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then printf '%s is active.\n' "$service"
    else fail "$service is not active."; fi
done
printf 'Verification failures: %d\n' "$failures"

printf '\n===== /OPT AUDIO CONTEXT =====\n'
declare -A total
while IFS= read -r -d '' path; do
    parent="${path%/*}"
    case "${parent,,}" in
        *cyberpatriot*|*ccsclient*|*/scoring*) area=competition-directory ;;
        *chromium*|*firefox*|*vmware*) area=application-directory ;;
        */music|*/media|*/audio) area=media-directory ;;
        /opt) area=opt-root ;;
        *) area=unclassified-directory ;;
    esac
    owner=$(stat -c '%u' -- "$path")
    if [[ "$owner" == 0 ]]; then ownership=root-owned; else ownership=other-owner; fi
    format=$(file -b --mime-type -- "$path" 2>/dev/null || true)
    case "$format" in audio/*) format=audio ;; *) format=unconfirmed ;; esac
    key="$area $ownership $format"
    total["$key"]=$(( ${total["$key"]:-0} + 1 ))
done < <(timeout 15 find /opt -xdev -type f -iname '*.wav' -print0 2>/dev/null)
for key in "${!total[@]}"; do printf '%s: %d\n' "$key" "${total[$key]}"; done
(( failures == 0 ))
