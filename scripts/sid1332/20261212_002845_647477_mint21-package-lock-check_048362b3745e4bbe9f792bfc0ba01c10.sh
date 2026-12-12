#!/usr/bin/env bash
# READ ONLY: identify package lock owners without command arguments; numeric score totals only.
set -uo pipefail
export LC_ALL=C
echo '=== Package manager lock owners ==='
if command -v fuser >/dev/null; then
    for file in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/cache/apt/archives/lock; do
        pids=$(fuser "$file" 2>/dev/null) || pids=''
        if [[ -z $pids ]]; then printf '%s: no open-file owner reported\n' "$file"; continue; fi
        for pid in $pids; do
            [[ $pid =~ ^[0-9]+$ ]] || continue
            printf '%s owner: ' "$file"
            ps -p "$pid" -o pid=,etime=,comm=
        done
    done
fi
echo '=== Current authentication package versions ==='
dpkg-query -W -f='${binary:Package} ${Version} ${db:Status-Status}\n' libpam0g libpam-modules libpam-modules-bin libpam-runtime
echo '=== Package database state ==='
[[ -n $(dpkg --audit 2>/dev/null) ]] && echo 'Package operations are incomplete or active.' || echo 'No pending package inconsistency reported.'
echo '=== Numeric scoring totals ==='
report=/opt/CyberPatriot/scoring-report.html
[[ ! -r $report ]] || sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
echo 'No process stopped, lock removed, or package changed.'
