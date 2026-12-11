#!/usr/bin/env bash
# Arc Foundry Mint 21. Read-only audit of remaining Apache, firewall, and startup settings.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || exit 2

echo '=== Apache configuration ==='
includes=$(apache2ctl -t -D DUMP_INCLUDES 2>/dev/null) ||
    { echo 'REVIEW  Apache include configuration could not be read.'; exit 1; }
mapfile -t files < <(awk '$NF ~ /^\/etc\/apache2\/[a-zA-Z0-9._\/-]+$/ && !seen[$NF]++ {print $NF}' <<<"$includes")
if (( ${#files[@]} )); then
    awk '
    /^[[:space:]]*(#|$)/ {next}
    tolower($1)=="traceenable" && tolower($2)~/^(on|off|extended)$/ {trace[tolower($2)]++}
    tolower($1)=="options" {
        for(i=2;i<=NF;i++) {
            option=tolower($i)
            if(option~/^(indexes|\+indexes|all|\+all)$/) indexes++
            if(option=="-indexes") exclusions++
        }
    }
    tolower($1)=="allowoverride" && tolower($2)!="none" {override++}
    END {
        printf "TraceEnable directives: off=%d on=%d extended=%d\n",trace["off"],trace["on"],trace["extended"]
        printf "Options entries allowing directory indexes: %d; explicitly disabling indexes: %d\n",indexes,exclusions
        printf "AllowOverride entries requiring review: %d\n",override
    }' "${files[@]}"
else echo 'REVIEW  No standard Apache include paths were detected.'; fi
[[ ! -d /var/www ]] ||
    printf 'World-writable files and directories under /var/www: %s\n' \
        "$(find /var/www -xdev \( -type f -o -type d \) -perm -0002 -printf . 2>/dev/null | wc -c)"
if command -v curl >/dev/null; then
    code=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null)
    [[ $code =~ ^[0-9]{3}$ ]] && printf 'Wiki HTTP response: %s\n' "$code"
fi

echo '=== Firewall and SSH ==='
ufw_state=$(ufw status 2>/dev/null) || ufw_state=''
grep '^Status:' <<<"$ufw_state" || :
added=$(ufw show added 2>/dev/null) || added=''
printf 'Exact SSH port 22 allow rules: %s\n' "$(awk '$0=="ufw allow 22/tcp"{n++} END{print n+0}' <<<"$added")"
printf 'SSH service state: %s\n' "$(systemctl is-active ssh.service 2>/dev/null || :)"

echo '=== Scheduled tasks and services ==='
for name in cron rsyslog; do
    printf '%s state: %s\n' "$name" "$(systemctl is-active "$name.service" 2>/dev/null || :)"
done
for unit in openvpn.service snmpd.service salt-minion.service puppet.service cups.service cups-browsed.service avahi-daemon.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null || :)
    [[ $state != active ]] || printf 'Active service for review: %s\n' "$unit"
done
printf 'Active system crontab job lines: %s\n' \
    "$(awk '!/^[[:space:]]*($|#)/ && ($1~/^@/ || NF>=7) && $1 !~ /=/ {n++} END{print n+0}' /etc/crontab 2>/dev/null)"
for dir in /etc/cron.d /var/spool/cron/crontabs; do
    [[ ! -d $dir ]] || printf 'Regular files in %s: %s\n' "$dir" "$(find "$dir" -maxdepth 1 -type f -printf . 2>/dev/null | wc -c)"
done
if { exec 3>/dev/tty; } 2>/dev/null; then
    echo 'Private review: cron file ownership and applicable Apache directory, status, and override settings' >&3
    for file in /etc/cron.d/* /var/spool/cron/crontabs/*; do
        [[ -f $file ]] || continue
        ownership=$(dpkg-query -S "$file" 2>/dev/null) || ownership='no package owner'
        printf '%q  %s\n' "$file" "${ownership%%:*}" >&3
    done
    for file in "${files[@]}"; do
        awk '
            /^[[:space:]]*#/ {next}
            tolower($1) ~ /^(options|allowoverride|traceenable)$/ {printf "%s:%d %s\n",FILENAME,FNR,$0}
            tolower($1)=="<location" && tolower($0)~/server-(status|info)/ {printf "%s:%d %s\n",FILENAME,FNR,$0}
        ' "$file" 2>/dev/null | sed -n '1,60l' >&3
    done
fi
echo 'Audit complete.'
