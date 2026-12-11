#!/usr/bin/env bash
# Read-only: simulate removing prohibited packages and classify audio candidates.
set -uo pipefail
export LC_ALL=C

printf '===== PROHIBITED TOOL PACKAGE PLAN =====\n'
for package in aircrack-ng hashcat hashcat-data inetutils-telnet; do
    dpkg-query -W -f='${Package} ${db:Status-Status} ${Version}\n' "$package" 2>/dev/null || true
done
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 remove aircrack-ng hashcat hashcat-data 2>/dev/null); then
    awk '/^(Inst|Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {print $1,$2; n++}
         END {if (!n) print "No package changes proposed."}' <<< "$plan"
else
    printf 'Package removal simulation failed.\n'
fi
ps -eo comm= | awk '$1 ~ /^(aircrack-ng|airmon-ng|airodump-ng|aireplay-ng|hashcat)$/ { n++ }
    END { printf "Running tool processes: %d\n", n+0 }'

printf '\n===== AUDIO CANDIDATE OWNERSHIP AND LOCATION =====\n'
declare -A totals
while IFS= read -r -d '' path; do
    case "$path" in
        /home/*/Music/*) area=home-Music ;;
        /home/*/.cache/*) area=home-cache ;;
        /home/*/.local/share/*) area=home-app-data ;;
        /home/*/Downloads/*) area=home-Downloads ;;
        /home/*) area=home-other ;;
        /opt/*) area=opt ;;
        /root/*) area=root ;;
        /srv/*) area=srv ;;
    esac
    if dpkg-query -S -- "$path" >/dev/null 2>&1; then
        ownership=package-owned
    else
        ownership=no-registered-package
    fi
    type=$(file -b --mime-type -- "$path" 2>/dev/null || true)
    case "$type" in
        audio/*|application/ogg) type=audio ;;
        *) type=unconfirmed ;;
    esac
    key="$area $ownership $type"
    totals["$key"]=$(( ${totals["$key"]:-0} + 1 ))
done < <(timeout 15 find /home /root /opt /srv -xdev -type f \
    \( -iname '*.mp3' -o -iname '*.wav' -o -iname '*.ogg' -o -iname '*.flac' -o -iname '*.m4a' \) \
    -print0 2>/dev/null)
for key in "${!totals[@]}"; do printf '%s: %d\n' "$key" "${totals[$key]}"; done
