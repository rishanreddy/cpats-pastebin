#!/usr/bin/env bash
# READ ONLY. Report metadata and authorized-account memberships, never credentials.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
shopt -s nullglob
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Sensitive file metadata ==='
for item in /etc/passwd /etc/group /etc/gshadow /etc/shadow /etc/sudoers /etc/crontab /etc/anacrontab /etc/ld.so.preload; do
    [[ -e $item ]] && stat -Lc '%n owner=%U:%G mode=%a' "$item"
done
echo '=== Privileged group membership ==='
for group in root disk shadow docker lxd lxc libvirt kvm adm sudo admin; do
    entry=$(getent group "$group") || continue
    IFS=: read -r name ignored gid members <<<"$entry"
    printf '%s gid=%s members=%s\n' "$name" "$gid" "${members:-none}"
done
echo '=== Scheduled-job and startup file permissions ==='
count=0
while IFS= read -r -d '' item; do
    meta=$(stat -Lc '%u:%a' "$item") || continue
    uid=${meta%:*}; mode=${meta#*:}
    if (( uid!=0 || (8#$mode & 0022) )); then
        ((count+=1))
        if [[ $item =~ ^/[a-zA-Z0-9_./+-]+$ ]]; then
            stat -Lc '%n owner=%U:%G mode=%a' "$item"
        else
            printf 'Review path: %q\n' "$item" >&3
        fi
    fi
done < <(find /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/cron.weekly /etc/cron.monthly /etc/systemd/system /usr/local/bin /usr/local/sbin -xdev \( -type f -o -type d \) -print0 2>/dev/null)
printf 'Locations with non-root ownership or group/other write access: %s\n' "$count"
echo '=== Effective service identity ==='
systemctl show apache2.service -p User -p Group -p NoNewPrivileges -p FragmentPath
echo '=== Apache optional handlers ==='
apache2ctl -M 2>/dev/null | awk '/(cgi|dav|proxy|info|status|userdir|include)_module/ {print}'
echo '=== Private startup command review ==='
for item in /etc/crontab /etc/cron.d/*; do
    [[ -f $item ]] || continue
    printf '\n%q\n' "$item" >&3
    awk '!/^[[:space:]]*($|#)/' "$item" | sed -n '1,30l' >&3
done
echo 'Audit complete. Startup command contents remain in the VM terminal.'
