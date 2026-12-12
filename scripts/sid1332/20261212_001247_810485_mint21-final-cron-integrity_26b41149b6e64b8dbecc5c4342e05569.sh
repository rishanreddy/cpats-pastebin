#!/usr/bin/env bash
# READ ONLY: final cron integrity and safe active-job classification; no commands executed from cron.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
checked=0; modified=0; unknown=0
for file in /etc/crontab /etc/anacrontab /etc/cron.d/* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/*; do
    [[ -f $file ]] || continue
    record=$(dpkg-query -S "$file" 2>/dev/null | head -n1) || record=''
    package=${record%%: /*}
    [[ -n $record ]] || { ((unknown+=1)); continue; }
    expected=$(dpkg-query -W -f='${Conffiles}\n' "$package" 2>/dev/null | awk -v path="$file" '$1==path {print $2;exit}')
    if [[ -z $expected ]]; then
        for sums in /var/lib/dpkg/info/"$package".md5sums /var/lib/dpkg/info/"$package":*.md5sums; do
            [[ -f $sums ]] || continue
            expected=$(awk -v path="${file#/}" '$2==path {print $1;exit}' "$sums")
            [[ -n $expected ]] && break
        done
    fi
    [[ $expected =~ ^[a-f0-9]{32}$ ]] || { ((unknown+=1)); continue; }
    ((checked+=1))
    actual=$(md5sum -- "$file"); actual=${actual%% *}
    if [[ $actual != "$expected" ]]; then
        ((modified+=1))
        [[ $file =~ ^/etc/[a-zA-Z0-9_./+-]+$ ]] && printf 'Modified cron source: %s\n' "$file"
        printf '\nModified cron source %q\n' "$file" >&3
        sed -n '1,60l' "$file" >&3
    fi
done
printf 'Cron files checksummed=%s modified=%s unavailable=%s\n' "$checked" "$modified" "$unknown"
echo '=== Active main crontab classification ==='
awk '
    /^[[:space:]]*(#|$)/{next}
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ {env++;next}
    {
        cmd="";for(i=7;i<=NF;i++)cmd=cmd (i==7?"":" ") $i
        normal=($6=="root" && (cmd=="cd / && run-parts --report /etc/cron.hourly" || cmd=="test -x /usr/sbin/anacron || ( cd / && run-parts --report /etc/cron.daily )" || cmd=="test -x /usr/sbin/anacron || ( cd / && run-parts --report /etc/cron.weekly )" || cmd=="test -x /usr/sbin/anacron || ( cd / && run-parts --report /etc/cron.monthly )"))
        if(normal)standard++;else {other++;print "REVIEW nonstandard active main crontab job at line " NR}
    }
    END{printf "Standard periodic jobs=%d; other active jobs=%d; environment directives=%d\n",standard,other,env}
' /etc/crontab
echo '=== Current numeric score ==='
report=/opt/CyberPatriot/scoring-report.html
[[ ! -r $report ]] || sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
echo 'No cron jobs, files, or services changed.'
