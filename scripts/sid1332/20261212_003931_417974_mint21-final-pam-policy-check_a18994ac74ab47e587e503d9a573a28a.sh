#!/usr/bin/env bash
# READ ONLY: confirm current PAM packages and saved policy preservation, plus selected passed score labels.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
echo '=== Current PAM package versions ==='
dpkg-query -W -f='${binary:Package} ${Version} ${db:Status-Status}\n' libpam0g libpam-modules libpam-modules-bin libpam-runtime
baseline=/root/mint21-pam-security.ZFfCiRuw/pam.d
checked=0; changed=0
if [[ -d $baseline ]]; then
    while IFS= read -r -d '' file; do
        ((checked+=1))
        relative=${file#"$baseline/"}
        if ! cmp -s "$file" "/etc/pam.d/$relative"; then
            ((changed+=1))
            [[ $relative =~ ^[a-zA-Z0-9_.+-]+$ ]] && printf 'PAM policy differs: %s\n' "$relative"
        fi
    done < <(find "$baseline" -type f -print0)
fi
printf 'Pre-update PAM policy files compared=%s; changed=%s\n' "$checked" "$changed"
echo '=== Authentication module presence ==='
for pair in common-auth:pam_faillock common-password:pam_pwquality common-password:pam_pwhistory; do
    file=${pair%:*}; module=${pair#*:}
    if grep -Ev '^[[:space:]]*(#|$)' "/etc/pam.d/$file" | grep -q "$module.so"; then printf '%s present in %s\n' "$module" "$file"
    else printf 'REVIEW %s missing from %s\n' "$module" "$file"; fi
done
visudo -c >/dev/null 2>&1 && echo 'Sudoers syntax validates.'
sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1 && echo 'Primary administrator root policy verifies.'
[[ -z $(dpkg --audit 2>/dev/null) ]] && echo 'Package database audit clean.' || echo 'Package database reports pending operations.'
echo '=== Package manager activity ==='
pids=$(fuser /var/lib/dpkg/lock-frontend 2>/dev/null) || pids=''
for pid in $pids; do
    [[ $pid =~ ^[0-9]+$ ]] || continue
    ps -p "$pid" -o pid=,etime=,comm=
    ps --ppid "$pid" -o pid=,etime=,comm=
done
echo '=== Selected passed scoring labels ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    sed -E 's/<\/[lL][iI]>/\n/g; s/<[bB][rR][^>]*>/\n/g; s/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" |
        awk '{gsub(/[[:space:]]+/," ");sub(/^ /,"");sub(/ $/,"")} length($0)<220 && /[0-9]+ pts$/ && /[Pp][Aa][Mm]|[Ss]creen|[Ll]ock|[Uu]pdated/ && !/[Tt]eam|[Uu]nique/ {print}'
fi
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo 'No package or authentication policy changed by this check.'
