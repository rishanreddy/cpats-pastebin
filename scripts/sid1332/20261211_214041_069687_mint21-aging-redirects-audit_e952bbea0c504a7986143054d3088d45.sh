#!/usr/bin/env bash
# Arc Foundry Mint 21. Apply safe aging and redirect settings; audit other findings.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
backup=$(mktemp -d /root/mint21-aging-and-audit.XXXXXXXX) || exit 2
printf 'Private recovery and audit files: %s\n' "$backup"
users='pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang'

aging() {
    local name fields last min max warn inactive expires day updated=0 skipped=0 prior
    day=$(( $(date -u +%s) / 86400 ))
    for name in $users; do
        fields=$(awk -F: -v name="$name" '$1==name {print $3 ":" $4 ":" $5 ":" $6 ":" $7 ":" $8; n++} END{exit n!=1}' /etc/shadow) ||
            { ((skipped++)); continue; }
        IFS=: read -r last min max warn inactive expires <<<"$fields"
        if [[ $min == 10 && $max == 90 && $warn == 7 ]]; then continue; fi
        if [[ ! $last =~ ^[1-9][0-9]{0,6}$ || ! $min =~ ^([0-9]{1,6})?$ ||
              ! $max =~ ^([0-9]{1,6})?$ || ! $warn =~ ^([0-9]{1,6})?$ ||
              ( -n $expires && ! $expires =~ ^[0-9]{1,7}$ ) ]]; then
            ((skipped++)); continue
        fi
        if (( day < last || day - last >= 83 )) ||
            [[ -n $expires && $expires -le $day ]]; then
            ((skipped++)); continue
        fi
        # Avoid extending stricter existing policies and changing an already due password.
        if [[ -n $max ]] && (( max < 90 )); then ((skipped++)); continue; fi
        prior="${min:--1}:${max:--1}:${warn:--1}"
        printf '%s:%s\n' "$name" "$prior" >>"$backup/aging.before"
        if chage -m 10 -M 90 -W 7 "$name" >>"$backup/chage.log" 2>&1 &&
            awk -F: -v name="$name" '$1==name && $4==10 && $5==90 && $6==7 {done=1} END {exit !done}' /etc/shadow; then
            ((updated++))
        else
            chage -m "${min:--1}" -M "${max:--1}" -W "${warn:--1}" "$name" >>"$backup/chage.log" 2>&1 || :
            ((skipped++))
        fi
    done
    printf 'Password aging: %s updated and verified, %s need individual review.\n' "$updated" "$skipped"
}
redirects() {
    local file desired key value fwd
    desired=/etc/sysctl.d/99-mint21-no-redirects.conf
    if [[ $(sysctl -n net.ipv4.ip_forward 2>/dev/null) != 0 ]] ||
        [[ -e /proc/sys/net/ipv6/conf/all/forwarding && $(</proc/sys/net/ipv6/conf/all/forwarding) != 0 ]]; then
        echo 'REVIEW: Forwarding is enabled or unreadable. Redirect settings left for review.'
        return
    fi
    for fwd in /proc/sys/net/ipv{4,6}/conf/*/forwarding; do
        if [[ $(<"$fwd") != 0 ]]; then echo 'REVIEW: Per-interface forwarding enabled.'; return; fi
    done
    : >"$backup/redirects.before"
    : >"$backup/redirects.desired"
    for file in /proc/sys/net/ipv{4,6}/conf/*/accept_redirects; do
        key=${file#/proc/sys/}
        [[ $key =~ ^net/ipv[46]/conf/[a-zA-Z0-9_.-]+/accept_redirects$ ]] ||
            { echo 'REVIEW: Unexpected interface name.'; return; }
        value=$(<"$file")
        [[ $value == 0 || $value == 1 ]] || { echo 'REVIEW: Unexpected redirect setting.'; return; }
        printf '%s = %s\n' "$key" "$value" >>"$backup/redirects.before"
        printf '%s = 0\n' "$key" >>"$backup/redirects.desired"
    done
    [[ -s $backup/redirects.desired ]] || return
    if [[ -e $desired || -L $desired ]]; then
        [[ -f $desired && ! -L $desired ]] && cmp -s "$desired" "$backup/redirects.desired" ||
            { echo 'REVIEW: Existing managed redirect file differs.'; return; }
    fi
    if sysctl -p "$backup/redirects.desired" >"$backup/sysctl.log" 2>&1; then
        for file in /proc/sys/net/ipv{4,6}/conf/*/accept_redirects; do
            if [[ $(<"$file") != 0 ]]; then
                sysctl -p "$backup/redirects.before" >>"$backup/sysctl.log" 2>&1 || :
                echo 'REVIEW: Redirect verification failed.'
                return
            fi
        done
        if [[ -f $desired ]] || install -m 0644 "$backup/redirects.desired" "$desired"; then
            echo 'Verified ICMP redirect acceptance is disabled on current interfaces and defaults.'
            return
        fi
    fi
    sysctl -p "$backup/redirects.before" >>"$backup/sysctl.log" 2>&1 || :
    echo 'REVIEW: Could not apply and persist redirect settings. See the private log.'
}
audit() {
    local owners pid exe candidate path source='' count=0 pkg
    local -a argv
    owners=$(ss -H -lntp '( sport = :11762 )' 2>/dev/null) || owners=''
    while [[ $owners =~ pid=([0-9]+), ]]; do
        pid=${BASH_REMATCH[1]}; owners=${owners#*"pid=$pid,"}
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
        [[ ${exe##*/} =~ ^python[0-9.]*$ ]] || continue
        ((count++))
        printf 'Python port 11762 PID: %s\n' "$pid"
        printf '\nProcess cgroup for PID %s:\n' "$pid"
        cat "/proc/$pid/cgroup" 2>/dev/null
        argv=()
        { mapfile -d '' -t argv <"/proc/$pid/cmdline"; } 2>/dev/null || continue
        for candidate in "${argv[@]:1}"; do
            [[ -n $candidate && $candidate != -* && $candidate != *$'\n'* ]] || continue
            if [[ $candidate == /* ]]; then path="/proc/$pid/root$candidate"
            else path="/proc/$pid/cwd/$candidate"; fi
            path=$(readlink -e -- "$path" 2>/dev/null) || continue
            case $path in /proc/*|/sys/*|/dev/*|/etc/shadow*|*/.ssh/*|*.key|*.pem) continue ;; esac
            [[ -f $path && $(stat -c %s -- "$path") -lt 1048576 ]] || continue
            if grep -Iq 'HISTFILE' "$path"; then
                source=$path
                printf 'Matching entry point: %q\n' "$source"
                printf 'Entry point SHA256: '
                sha256sum -- "$source" | cut -d' ' -f1
                echo 'Service, cron, or autostart files referencing the entry point:'
                grep -rIlF -- "$source" /etc/systemd/system /lib/systemd/system /etc/cron.d /etc/crontab /etc/xdg/autostart 2>/dev/null || :
                break
            fi
        done
    done
    (( count )) || echo 'No live Python listener on port 11762 was identified.'
    echo 'Unlisted local login records (name, UID, shell):'
    awk -F: -v users=" $users " '$3>=1000 && $3<65534 && !index(users," " $1 " ") {print $1, $3, $7}' /etc/passwd
    echo 'Audio and video candidates under home directories:'
    find /home -xdev -type f \( -iname '*.mp3' -o -iname '*.wav' -o -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.flac' -o -iname '*.avi' \) \
        -not -path '*/.cache/*' -printf '%p\n' 2>/dev/null
    echo 'Installed tool or agent candidates:'
    for pkg in ettercap-common hydra john ophcrack wireshark aircrack-ng nmap netcat-traditional freeciv-client-gtk3 puppet-agent salt-minion ansible; do
        [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) == installed ]] && printf '%s\n' "$pkg"
    done
    echo 'Installed password-policy packages:'
    dpkg-query -W -f='${Package} ${db:Status-Status}\n' libpam-pwquality libpam-modules 2>/dev/null || :
}
aging
redirects
audit >"$backup/audit.txt" 2>"$backup/audit.stderr"
if { exec 3>/dev/tty; } 2>/dev/null; then
    echo 'Private VM audit (share only the entries needed to identify the requested fixes):' >&3
    sed -n '1,75l' "$backup/audit.txt" >&3
fi
printf 'Audit details are local to the VM at %s/audit.txt.\n' "$backup"
exit 0
