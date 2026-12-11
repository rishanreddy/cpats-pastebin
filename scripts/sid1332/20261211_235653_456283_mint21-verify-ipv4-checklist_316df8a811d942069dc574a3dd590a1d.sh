#!/usr/bin/env bash
# READ ONLY: compare requested sysctls, persistent rules and network dependency counts.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
echo '=== Requested live values ==='
keys=(
 net.ipv4.conf.all.accept_redirects
 net.ipv4.ip_forward
 net.ipv4.conf.all.send_redirects
 net.ipv4.conf.default.send_redirects
 net.ipv4.conf.all.rp_filter
 net.ipv4.conf.all.accept_source_route
 net.ipv4.tcp_max_syn_backlog
 net.ipv4.tcp_synack_retries
 net.ipv4.tcp_syn_retries
 net.ipv4.tcp_syncookies
 net.ipv6.conf.all.disable_ipv6
 net.ipv6.conf.default.disable_ipv6
 net.ipv6.conf.lo.disable_ipv6
)
for key in "${keys[@]}"; do
    value=$(sysctl -n "$key" 2>/dev/null) || value=unavailable
    [[ $value =~ ^[0-9]+$ ]] || value=unavailable
    printf '%s = %s\n' "$key" "$value"
done
echo '=== Per-interface effective policy ==='
for file in /proc/sys/net/ipv4/conf/*/{accept_redirects,send_redirects,rp_filter,accept_source_route}; do
    [[ -r $file ]] || continue
    key=${file#/proc/sys/}; key=${key//\//.}
    value=$(<"$file")
    [[ $key =~ ^[a-zA-Z0-9_.-]+$ && $value =~ ^[0-9]+$ ]] && printf '%s = %s\n' "$key" "$value"
done
echo '=== Persistent matching configuration ==='
for file in /usr/lib/sysctl.d/*.conf /lib/sysctl.d/*.conf /usr/local/lib/sysctl.d/*.conf /run/sysctl.d/*.conf /etc/sysctl.d/*.conf /etc/sysctl.conf /etc/ufw/sysctl.conf; do
    [[ -f $file && $file =~ ^/[a-zA-Z0-9_./+-]+$ ]] || continue
    awk -F= -v file="$file" '
        /^[[:space:]]*(#|;|$)/{next}
        {key=$1;val=$2;gsub(/[[:space:]]/,"",key);sub(/^-/ ,"",key);gsub(/\//,".",key);sub(/[;#].*/,"",val);gsub(/[[:space:]]/,"",val)}
        val~/^[0-9]+$/ && (key~/^net\.ipv4\.(ip_forward|tcp_max_syn_backlog|tcp_synack_retries|tcp_syn_retries|tcp_syncookies)$/ || key~/^net\.ipv4\.conf\.[a-zA-Z0-9_*.-]+\.(accept_redirects|send_redirects|rp_filter|accept_source_route)$/ || key~/^net\.ipv6\.conf\.[a-zA-Z0-9_*.-]+\.disable_ipv6$/) {print file ": " key "=" val}
    ' "$file"
done
echo '=== Network dependency counts, no addresses ==='
printf 'Non-loopback interface count: '
ip -o link show 2>/dev/null | awk -F': ' '$2!="lo"{n++} END{print n+0}'
printf 'IPv4 default route count: '
ip -4 route show default 2>/dev/null | awk 'END{print NR+0}'
printf 'IPv6 default route count: '
ip -6 route show default 2>/dev/null | awk 'END{print NR+0}'
printf 'Global IPv6 address count: '
ip -o -6 address show scope global 2>/dev/null | awk 'END{print NR+0}'
printf 'Established IPv6 TCP connection count: '
ss -H -6 -tn state established 2>/dev/null | awk 'END{print NR+0}'
printf 'IPv6 listening socket count: '
ss -H -6 -lntu 2>/dev/null | awk 'END{print NR+0}'
echo '=== Wiki hostname verification ==='
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo 'No sysctl values were applied or reloaded.'

echo '=== Numeric scoring totals ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
