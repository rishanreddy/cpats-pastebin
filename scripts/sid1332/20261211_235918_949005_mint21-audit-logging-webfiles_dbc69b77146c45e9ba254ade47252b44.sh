#!/usr/bin/env bash
# READ ONLY: logging configuration and web-file metadata; never log contents or document contents.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Logging services ==='
for unit in rsyslog.service systemd-journald.service auditd.service; do
    load=$(systemctl show "$unit" -p LoadState --value 2>/dev/null)
    [[ $load == loaded ]] || continue
    active=$(systemctl is-active "$unit" 2>/dev/null) || :
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    printf '%s active=%s enabled=%s\n' "$unit" "$active" "$enabled"
done
echo '=== Journal storage and rate settings ==='
for file in /etc/systemd/journald.conf /etc/systemd/journald.conf.d/*.conf /usr/lib/systemd/journald.conf.d/*.conf; do
    [[ -f $file ]] || continue
    awk -F= -v source="${file##*/}" '
        /^[[:space:]]*(#|;|$)/{next}
        {key=$1;val=$2;gsub(/[[:space:]]/,"",key);sub(/[;#].*/,"",val);gsub(/[[:space:]]/,"",val)}
        key~/^(Storage|ForwardToSyslog|MaxLevelStore|MaxLevelSyslog|RateLimitIntervalSec|RateLimitBurst|SystemMaxUse|RuntimeMaxUse|MaxRetentionSec)$/ && val~/^[a-zA-Z0-9.]+$/ {print source ": " key "=" val}
    ' "$file"
done
[[ ! -d /var/log/journal ]] || stat -Lc '/var/log/journal owner=%U:%G mode=%a' /var/log/journal
echo '=== Authentication log metadata ==='
for file in /var/log/auth.log /var/log/syslog /var/log/audit/audit.log; do
    [[ -f $file ]] && stat -Lc '%n owner=%U:%G mode=%a bytes=%s' "$file"
done
if command -v rsyslogd >/dev/null; then
    if rsyslogd -N1 >/dev/null 2>&1; then echo 'rsyslog configuration validates.'
    else echo 'REVIEW rsyslog configuration validation failed.'; fi
fi
echo '=== Web content metadata review ==='
nonroot=0; groupwrite=0; otherwrite=0; files=0
while IFS= read -r -d '' file; do
    ((files+=1))
    metadata=$(stat -Lc '%u:%a' "$file") || continue
    uid=${metadata%:*}; mode=${metadata#*:}
    [[ $mode =~ ^[0-7]{3,4}$ ]] || continue
    if (( uid!=0 )); then ((nonroot+=1)); fi
    if (( 8#$mode & 0020 )); then ((groupwrite+=1)); fi
    if (( 8#$mode & 0002 )); then ((otherwrite+=1)); fi
    if (( uid!=0 || (8#$mode & 0022) )); then
        printf 'Web path needing ownership/write review: %q\n' "$file" >&3
        stat -Lc 'owner=%U:%G mode=%a' "$file" >&3
    fi
done < <(find /var/www -xdev \( -type f -o -type d \) -print0 2>/dev/null)
printf 'Web files/directories=%s; non-root-owned=%s; group-writable=%s; world-writable=%s\n' "$files" "$nonroot" "$groupwrite" "$otherwrite"
echo '=== Apache executable-content configuration ==='
for file in /etc/apache2/apache2.conf /etc/apache2/sites-enabled/*.conf /etc/apache2/conf-enabled/*.conf; do
    [[ -f $file ]] || continue
    printf '\nApache configuration %q\n' "$file" >&3
    grep -Ei '^[[:space:]]*(DocumentRoot|Alias|ScriptAlias|Options|AllowOverride|SetHandler|AddHandler|Require)[[:space:]]' "$file" | sed -n '1,40l' >&3
done
echo '=== Wiki hostname health ==='
for path in / /docs/; do
    curl --noproxy '*' -s -o /dev/null --max-time 10 -w "Wiki $path HTTP %{http_code}\n" "http://wiki.arcfoundry.local$path"
done
echo 'Audit complete. No logging or web configuration changed.'
