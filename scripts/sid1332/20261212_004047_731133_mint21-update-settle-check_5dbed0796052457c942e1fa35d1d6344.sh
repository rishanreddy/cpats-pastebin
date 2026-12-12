#!/usr/bin/env bash
# READ ONLY: wait up to two minutes for the existing package transaction, then verify health and score.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
busy=no
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13; do
    pids=$(fuser /var/lib/dpkg/lock-frontend 2>/dev/null) || pids=''
    if [[ -z $pids ]]; then busy=no; break; fi
    busy=yes
    [[ $attempt != 13 ]] || break
    sleep 10
done
printf 'Package-manager open-file owner still present: %s\n' "$busy"
audit=$(dpkg --audit 2>/dev/null) || audit=unavailable
if [[ -z $audit ]]; then echo 'Package database audit clean.'
else echo 'Package database still reports pending operations.'; fi
echo '=== Current required service health ==='
for unit in apache2.service lightdm.service polkit.service rsyslog.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s active=%s\n' "$unit" "$state"
done
apache2ctl configtest >/dev/null 2>&1 && echo 'Apache configuration validates.'
for path in / /docs/; do curl --noproxy '*' -s -o /dev/null --max-time 10 -w "Wiki $path HTTP %{http_code}\n" "http://wiki.arcfoundry.local$path"; done
echo '=== PAM policy preservation ==='
baseline=/root/mint21-pam-security.ZFfCiRuw/pam.d
checked=0; changed=0
if [[ -d $baseline ]]; then
    while IFS= read -r -d '' original; do
        ((checked+=1)); relative=${original#"$baseline/"}
        cmp -s "$original" "/etc/pam.d/$relative" || ((changed+=1))
    done < <(find "$baseline" -type f -print0)
fi
printf 'Saved PAM policies compared=%s; changed=%s\n' "$checked" "$changed"
echo '=== Current numeric score ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    printf 'Scoring report age in seconds: %s\n' "$(( $(date -u +%s) - $(stat -c %Y "$report") ))"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
echo 'No process interrupted or package/configuration changed.'
[[ $busy == no && -z $audit ]] || exit 3
