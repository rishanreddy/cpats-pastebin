#!/usr/bin/env bash
# Read-only audit of root execution paths and Apache diagnostics. Details stay on VM console.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || { echo 'Run as root.'; exit 2; }
{ exec 3>/dev/tty; } 2>/dev/null || { echo 'Run in an interactive VM terminal.'; exit 2; }
echo '=== Apache diagnostics ==='
for path in /server-status /server-status?auto /server-info; do
    response=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS --max-time 5 -w '\n%{http_code}' "http://wiki.arcfoundry.local$path" 2>/dev/null) || continue
    code=${response##*$'\n'}
    body=${response%$'\n'*}
    [[ $code =~ ^[0-9]{3}$ ]] || continue
    diagnostic=no
    if grep -Eiq 'Apache Server Status|Server Information|Total Accesses:|BusyWorkers:' <<<"$body"; then diagnostic=yes; fi
    printf 'Loopback %s HTTP %s, diagnostic content: %s\n' "$path" "$code" "$diagnostic"
done
# Repeat against the VM network address to distinguish loopback-only access.
while IFS= read -r addr; do
    [[ $addr =~ ^[0-9.]+$ && $addr != 127.* ]] || continue
    for path in /server-status?auto /server-info; do
        response=$(curl --noproxy '*' -H 'Host: wiki.arcfoundry.local' -sS --max-time 5 \
            -w '\n%{http_code}' "http://$addr$path" 2>/dev/null) || continue
        code=${response##*$'\n'}; body=${response%$'\n'*}
        [[ $code =~ ^[0-9]{3}$ ]] || continue
        diagnostic=no
        if grep -Eiq 'Apache Server Status|Server Information|Total Accesses:|BusyWorkers:' <<<"$body"; then diagnostic=yes; fi
        printf 'Network-address %s HTTP %s, diagnostic content: %s\n' "$path" "$code" "$diagnostic"
    done
    break
done < <(ip -o -4 addr show scope global 2>/dev/null | awk '{sub(/\/.*/,"",$4);print $4}')

echo '=== Root execution file metadata ==='
risky=0
for item in /etc/crontab /etc/cron.d /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly \
    /etc/rc.local /etc/sudoers /etc/sudoers.d /etc/systemd/system \
    /usr/local/bin /usr/local/sbin /usr/libexec; do
    [[ -e $item ]] || continue
    metadata=$(stat -Lc '%u:%a' "$item" 2>/dev/null) || continue
    uid=${metadata%:*}; mode=${metadata#*:}
    [[ $mode =~ ^[0-7]{3,4}$ ]] || continue
    if (( uid!=0 || (8#$mode & 0022) )); then
        ((risky+=1))
        printf 'Review ownership or write permissions: %q %s\n' "$item" "$metadata" >&3
    fi
done
printf 'Privileged execution locations needing ownership/write review: %s\n' "$risky"

echo '=== Private cron and startup review ===' >&3
for item in /etc/crontab /etc/cron.d/* /etc/rc.local; do
    [[ -f $item && ! -L $item ]] || continue
    printf '\nFile %q\n' "$item" >&3
    # Skip comment lines and the previously quarantined backdoor.
    awk '!/^[[:space:]]*($|#)/' "$item" | sed -n '1,40l' >&3
done
printf '\nEnabled timers and custom startup services:\n' >&3
systemctl list-timers --all --no-pager 2>/dev/null | sed -n '1,50l' >&3
for item in /etc/systemd/system/*.service; do
    [[ -f $item && ! -L $item ]] || continue
    printf 'Custom service %q\n' "$item" >&3
    awk '/^[[:space:]]*(User|Group|ExecStart|ExecStartPre|ExecStartPost|EnvironmentFile)[[:space:]]*=/' "$item" |
        sed -n '1,20l' >&3
done

printf '\n=== Private setuid and capability review ===\n' >&3
privileged=0
while IFS= read -r -d '' item; do
    owner=$(dpkg-query -S "$item" 2>/dev/null) || owner=''
    if [[ -z $owner ]]; then
        ((privileged+=1))
        printf 'Setuid/setgid entry without exact package ownership: %q\n' "$item" >&3
    fi
done < <(find /usr /opt /home -xdev -type f \( -perm -4000 -o -perm -2000 \) -not -path /opt/CyberPatriot/'*' -print0 2>/dev/null)
printf 'Setuid/setgid files needing package-ownership review: %s\n' "$privileged"
if command -v getcap >/dev/null; then
    getcap -r /usr /opt /home 2>/dev/null | sed -n '1,60l' >&3
fi
printf '\nInteractive system identities below UID 1000:\n' >&3
awk -F: '$3>0 && $3<1000 && $7 !~ /(nologin|false|sync|halt|shutdown)$/ {print $1,$3,$7}' /etc/passwd >&3
echo 'Audit complete. Review detailed findings in the VM terminal.'
