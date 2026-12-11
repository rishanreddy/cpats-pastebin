#!/usr/bin/env bash
# READ ONLY: classify privileged-file package aliases and Apache status access.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Privileged files with missing exact package ownership ==='
while IFS= read -r -d '' item; do
    dpkg-query -S "$item" >/dev/null 2>&1 && continue
    alias_path=''
    case "$item" in
        /usr/bin/*|/usr/sbin/*|/usr/lib/*) alias_path=${item#/usr} ;;
    esac
    package=''
    if [[ -n $alias_path ]]; then package=$(dpkg-query -S "$alias_path" 2>/dev/null) || package=''; fi
    if [[ $item == /usr/* && $item =~ ^/[a-zA-Z0-9_./+-]+$ ]]; then
        printf 'Path: %s; ' "$item"
        stat -Lc 'owner=%U:%G mode=%a' "$item"
        if [[ -n $package ]]; then
            printf 'Alternate package record: %s\n' "$package"
        else
            echo 'No alternate package record.'
            file -b -- "$item" | head -c 200; echo
        fi
    else
        printf 'Private privileged file: %q\n' "$item" >&3
        echo 'Additional privileged file outside system-path report; see VM console.'
    fi
done < <(find /usr /opt /home -xdev -type f \( -perm -4000 -o -perm -2000 \) -not -path '/opt/CyberPatriot/*' -print0 2>/dev/null)
echo '=== Apache status configuration ==='
for item in /etc/apache2/mods-enabled/status.conf /etc/apache2/mods-enabled/info.conf; do
    [[ -f $item ]] || continue
    awk '/^[[:space:]]*(<\/?Location|Require[[:space:]]|SetHandler[[:space:]]|ExtendedStatus[[:space:]])/ {print}' "$item"
done
addr=$(ip -o -4 addr show scope global 2>/dev/null | awk 'NR==1{sub(/\/.*/,"",$4);print $4}')
for target in 127.0.0.1 "$addr"; do
    [[ $target =~ ^[0-9.]+$ ]] || continue
    location=network; [[ $target == 127.0.0.1 ]] && location=loopback
    for endpoint in /server-status /server-info; do
        code=$(curl --globoff --noproxy '*' -s -o /dev/null --max-time 5 -w '%{http_code}' -H 'Host: wiki.arcfoundry.local' "http://$target$endpoint")
        rc=$?
        printf '%s %s: HTTP %s, curl exit %s\n' "$location" "$endpoint" "$code" "$rc"
    done
done
echo 'Audit complete.'
