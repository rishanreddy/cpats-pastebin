#!/usr/bin/env bash
# READ ONLY: classify remaining infrastructure listeners. No arguments or client addresses published.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Listener exposure and executable ownership ==='
for port in 53 123 631 5353; do
    data=$(ss -H -lntup "sport = :$port" 2>/dev/null)
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        address=$(awk '{print $5}' <<<"$line")
        scope=network-address
        case "$address" in 127.*|\[::1\]:*|::1:*) scope=loopback;; 0.0.0.0:*|\[::\]:*|\*:*) scope=all-interfaces;; esac
        protocol=$(awk '{print $1}' <<<"$line")
        printf 'Port %s protocol=%s scope=%s\n' "$port" "$protocol" "$scope"
    done <<<"$data"
    for pid in $(grep -Eo 'pid=[0-9]+' <<<"$data" | cut -d= -f2 | sort -u); do
        [[ -r /proc/$pid/comm ]] || continue
        IFS= read -r name <"/proc/$pid/comm"
        [[ $name =~ ^[a-zA-Z0-9_.:()/-]+$ ]] && printf 'Process: %s\n' "$name"
        exe=$(readlink -f "/proc/$pid/exe") || exe=''
        record=$(dpkg-query -S "$exe" 2>/dev/null | head -n1) || record=''
        [[ -n $record ]] && printf 'Package: %s\n' "${record%%: /*}"
        grep -Eo '[a-zA-Z0-9_.@:-]+\.service' "/proc/$pid/cgroup" | sort -u
    done
done
echo '=== Candidate service status ==='
for unit in cups.service cups.socket cups-browsed.service avahi-daemon.service avahi-daemon.socket ntp.service ntpsec.service chrony.service systemd-timesyncd.service; do
    load=$(systemctl show "$unit" -p LoadState --value 2>/dev/null)
    [[ $load == loaded ]] || continue
    active=$(systemctl is-active "$unit" 2>/dev/null) || :
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    printf '%s active=%s enabled=%s\n' "$unit" "$active" "$enabled"
done
echo '=== Time and printing indicators ==='
timedatectl show -p Timezone -p NTPSynchronized -p NTP 2>/dev/null
if command -v lpstat >/dev/null; then
    count=$(lpstat -p 2>/dev/null | awk '/^printer /{n++} END{print n+0}')
    printf 'Configured printer queues: %s\n' "$count"
fi
for item in /etc/cups/cupsd.conf /etc/cups/cups-browsed.conf /etc/avahi/avahi-daemon.conf /etc/ntp.conf /etc/chrony/chrony.conf; do
    [[ -f $item ]] || continue
    printf '\nNetwork service configuration %q\n' "$item" >&3
    grep -Eiv '^[[:space:]]*(#|;|$)' "$item" | sed -n '1,100l' >&3
done
echo '=== Wiki health ==='
curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo 'Audit complete. Configuration details remain in the VM terminal.'
