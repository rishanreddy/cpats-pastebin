#!/usr/bin/env bash
# READ ONLY: verify approved removals; publish only numeric scoring report totals.
set -uo pipefail
export LC_ALL=C
echo '=== Package verification ==='
failed=0
for pkg in transmission-gtk hexchat telnet netcat-openbsd tcpdump; do
    state=$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) || state=absent
    if [[ $state == installed ]]; then echo "REVIEW $pkg remains installed"; failed=1
    else printf 'OK %s state=%s\n' "$pkg" "$state"; fi
done
echo '=== Required service verification ==='
for unit in apache2.service lightdm.service; do
    if systemctl is-active --quiet "$unit"; then echo "OK $unit active"
    else echo "REVIEW $unit inactive"; failed=1; fi
done
curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo '=== Scoring totals only ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    totals=$(sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points') || totals=''
    if [[ -n $totals ]]; then printf '%s\n' "$totals"
    else echo 'Totals not found in static report; check the VM scoring page.'; fi
else echo 'Local scoring report unavailable.'; fi
exit "$failed"
