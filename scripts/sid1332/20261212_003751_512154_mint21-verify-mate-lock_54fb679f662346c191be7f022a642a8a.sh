#!/usr/bin/env bash
# READ ONLY: independently verify primary MATE lock settings, package-lock status and score.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
uid=$(id -u pparker)
as_user() { runuser -u pparker -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" XDG_RUNTIME_DIR="/run/user/$uid" DISPLAY=:0 "$@"; }
echo '=== MATE screen-lock verification ==='
for pair in org.mate.screensaver:lock-enabled org.mate.screensaver:idle-activation-enabled org.mate.screensaver:lock-delay org.mate.session:idle-delay; do
    schema=${pair%:*}; key=${pair#*:}
    value=$(as_user gsettings get "$schema" "$key" 2>/dev/null) || value=unavailable
    [[ $value =~ ^(true|false|[0-9]+|unavailable)$ ]] && printf '%s %s=%s\n' "$schema" "$key" "$value"
done
if as_user mate-screensaver-command --query >/dev/null 2>&1; then echo 'Screensaver daemon responds.'
else echo 'REVIEW Screensaver daemon does not respond.'; fi
echo '=== PAM package and lock state ==='
dpkg-query -W -f='${binary:Package} ${Version}\n' libpam0g libpam-modules libpam-modules-bin libpam-runtime
pids=$(fuser /var/lib/dpkg/lock-frontend 2>/dev/null) || pids=''
if [[ -n $pids ]]; then
    for pid in $pids; do [[ ! $pid =~ ^[0-9]+$ ]] || ps -p "$pid" -o pid=,etime=,comm=; done
else echo 'No open-file owner reported for the package frontend lock.'; fi
echo '=== Wiki health and numeric scoring totals ==='
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
echo 'No desktop, package, or service changed.'
