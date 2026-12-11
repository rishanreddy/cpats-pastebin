#!/usr/bin/env bash
# READ ONLY: independently verify approved service changes and numeric score totals.
set -uo pipefail
export LC_ALL=C
failed=0
echo '=== Service persistence ==='
for unit in cups-browsed.service cups.service cups.socket avahi-daemon.service avahi-daemon.socket squid.service; do
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    active=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s enabled=%s active=%s\n' "$unit" "$enabled" "$active"
    [[ $enabled == masked && $active == inactive ]] || failed=1
done
listeners=$(ss -H -lntu '( sport = :631 or sport = :5353 or sport = :3128 )')
if [[ -z $listeners ]]; then echo 'OK No listeners on 631, 5353, or 3128.'
else echo 'REVIEW A removed-service port has a listener.'; failed=1; fi
echo '=== Critical services and actual hostname access ==='
for unit in apache2.service lightdm.service; do
    if systemctl is-active --quiet "$unit"; then echo "OK $unit active"
    else echo "REVIEW $unit inactive"; failed=1; fi
done
for path in / /docs/; do
    code=$(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path")
    printf 'Wiki %s HTTP %s\n' "$path" "$code"
    [[ $code == 200 ]] || failed=1
done
echo '=== Numeric scoring totals ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
exit "$failed"
