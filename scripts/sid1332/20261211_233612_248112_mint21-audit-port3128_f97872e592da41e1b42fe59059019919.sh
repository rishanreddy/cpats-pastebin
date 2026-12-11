#!/usr/bin/env bash
# READ ONLY: identify port 3128 ownership without publishing process arguments or proxy secrets.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Port 3128 process ownership ==='
listeners=$(ss -H -lntp 'sport = :3128' 2>/dev/null)
if [[ -z $listeners ]]; then echo 'No current TCP 3128 listener.'; fi
for pid in $(grep -Eo 'pid=[0-9]+' <<<"$listeners" | cut -d= -f2 | sort -u); do
    [[ -r /proc/$pid/comm ]] || continue
    IFS= read -r name <"/proc/$pid/comm"
    [[ $name =~ ^[a-zA-Z0-9_.:()/-]+$ ]] && printf 'Process name: %s\n' "$name"
    exe=$(readlink -f "/proc/$pid/exe") || exe=''
    if [[ $exe == /usr/* || $exe == /bin/* || $exe == /sbin/* ]]; then
        [[ $exe =~ ^/[a-zA-Z0-9_.+/-]+$ ]] && printf 'Executable: %s\n' "$exe"
        record=$(dpkg-query -S "$exe" 2>/dev/null | head -n1) || record=''
        package=${record%%: /*}
        [[ -n $record ]] && printf 'Package: %s\n' "$package" || echo 'No exact package owner.'
    else
        printf 'Executable outside system directories: %q\n' "$exe" >&3
        echo 'Executable details remain on VM console.'
    fi
    grep -Eo '[a-zA-Z0-9_.@:-]+\.service' "/proc/$pid/cgroup" | sort -u
done
echo '=== Proxy package and service status ==='
for pkg in squid squid-common tinyproxy privoxy polipo cntlm 3proxy dante-server apt-cacher-ng; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) == installed ]] || continue
    dpkg-query -W -f='${binary:Package} version=${Version}\n' "$pkg"
done
for unit in squid tinyproxy privoxy cntlm apt-cacher-ng; do
    [[ $(systemctl show "$unit.service" -p LoadState --value 2>/dev/null) == loaded ]] || continue
    active=$(systemctl is-active "$unit.service" 2>/dev/null) || :
    enabled=$(systemctl is-enabled "$unit.service" 2>/dev/null) || :
    printf '%s.service active=%s enabled=%s\n' "$unit" "$active" "$enabled"
done
echo '=== Local proxy dependency indicators ==='
if apt-config dump 2>/dev/null | grep -Ei '^Acquire::.*Proxy' | grep -Eq '(localhost|127\.0\.0\.1|\[::1\]):3128'; then
    echo 'APT explicitly references local port 3128.'
else echo 'APT has no explicit local-port-3128 proxy reference.'; fi
if env | grep -Ei '^(http|https|all)_proxy=' | grep -Eq '(localhost|127\.0\.0\.1|\[::1\]):3128'; then
    echo 'Runner environment explicitly references local port 3128.'
else echo 'Runner environment has no local-port-3128 proxy reference.'; fi
echo '=== Squid configuration classification ==='
for item in /etc/squid/squid.conf /etc/squid/conf.d/*.conf; do
    [[ -f $item ]] || continue
    if grep -Eq '^[[:space:]]*http_access[[:space:]]+allow[[:space:]]+all([[:space:]]|$)' "$item"; then echo 'Unrestricted http_access allow all rule found.'; fi
    printf '\nProxy configuration %q\n' "$item" >&3
    grep -E '^[[:space:]]*(http_port|http_access|include|acl)[[:space:]]' "$item" | sed -n '1,50l' >&3
done
echo '=== Scenario proxy keyword indicators ==='
for item in /opt/CyberPatriot/README* /opt/CyberPatriot/readme*; do
    [[ -f $item ]] || continue
    for word in squid proxy caching; do
        grep -iqw "$word" "$item" && printf 'Scenario mentions keyword: %s\n' "$word"
    done
done
echo 'Audit complete. No proxy configuration or service changed.'
