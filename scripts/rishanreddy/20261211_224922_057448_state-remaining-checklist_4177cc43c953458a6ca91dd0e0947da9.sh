#!/usr/bin/env bash
# Read-only: look for remaining checklist gaps in normal system configuration.
set -uo pipefail
export LC_ALL=C

printf '===== LOGGING AND PRIVILEGED GROUPS =====\n'
for service in systemd-journald.service rsyslog.service; do
    printf '%s: %s\n' "$service" "$(systemctl is-active "$service" 2>/dev/null)"
done
if [[ -d /var/log/journal ]] &&
    find /var/log/journal -maxdepth 2 -name '*.journal' -type f -print -quit | grep . >/dev/null; then
    printf 'Persistent system journal exists.\n'
else
    printf 'No persistent system journal file found.\n'
fi
for group in adm systemd-journal sudo disk shadow docker lxd; do
    if entry=$(getent group "$group"); then
        awk -F: '{ printf "%s members: %s\n", $1, ($4=="" ? "none" : $4) }' <<< "$entry"
    fi
done
awk -F: '
    $3 in existing { duplicate[$3]=1 }
    { existing[$3]=1 }
    $3==0 { root_count++ }
    END { for (id in duplicate) n++; printf "UID 0 accounts: %d; duplicate UID values: %d.\n",root_count+0,n+0 }
' /etc/passwd

printf '\n===== SYSTEM FILE HARDENING =====\n'
for file in /etc/shadow /etc/gshadow /etc/sudoers /etc/ssh/sshd_config /etc/postfix/main.cf /etc/postfix/master.cf; do
    stat -c '%n %U:%G %a' -- "$file" 2>/dev/null || true
done
shopt -s nullglob
keys=(/etc/ssh/ssh_host_*_key)
weak=0
for key in "${keys[@]}"; do
    if [[ "$(stat -c '%a:%u:%g' -- "$key")" != 600:0:0 ]]; then weak=$((weak + 1)); fi
done
printf 'SSH private host keys with unexpected permissions: %d of %d.\n' "$weak" "${#keys[@]}"
for dir in /usr/local/bin /usr/local/sbin /opt; do
    [[ -d "$dir" ]] || continue
    count=$(timeout 5 find "$dir" -xdev -maxdepth 4 -type f \( -perm -4000 -o -perm -2000 \) \
        -printf '.\n' 2>/dev/null | awk 'END {print NR}')
    printf '%s set-ID files: %s.\n' "$dir" "$count"
done

printf '\n===== ENABLED LOCAL SERVICES AND DESKTOP STARTUP =====\n'
systemctl list-unit-files --state=enabled --type=service --no-legend --no-pager |
    awk '$1 ~ /^[a-zA-Z0-9_.@-]+\.service$/ {print $1}'
for file in /etc/systemd/system/*.service /etc/systemd/system/*.timer; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    printf 'Local service or timer definition: %s\n' "${file##*/}"
done

printf '\n===== CLAMAV READINESS =====\n'
for package in clamav clamav-freshclam clamav-daemon; do
    status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || status=absent
    printf '%s: %s\n' "$package" "$status"
done
if plan=$(timeout 20 apt-get -s -o Debug::NoLocking=1 --no-install-recommends install clamav clamav-freshclam 2>/dev/null); then
    awk '/^Inst [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print ($3 ~ /^\[/ ? "Would upgrade:" : "Would install:"), $2 }
         /^(Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Would remove:", $2 }' <<< "$plan"
else
    printf 'ClamAV installation simulation failed.\n'
fi
