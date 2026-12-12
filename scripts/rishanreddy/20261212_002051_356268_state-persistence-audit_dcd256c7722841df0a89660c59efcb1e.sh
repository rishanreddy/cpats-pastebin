#!/usr/bin/env bash
# READ-ONLY. Hunt for secondary persistence/backdoor hooks. Prints names, owners and
# indicator counts only. Never prints file contents, keys, hashes or process arguments.
set -u
export LC_ALL=C
shopt -s nullglob

owned() { dpkg-query -S -- "$1" >/dev/null 2>&1; }
indicators() { # count network/exec-style indicators in a file without printing it
    grep -cEi '(^|[^[:alnum:]_])(nc|ncat|netcat|socat|curl|wget|bash -i|/dev/tcp|mkfifo|base64 -d|python[0-9.]* -c|perl -e|nohup|chmod [0-7]*[+]?s|useradd|usermod|authorized_keys)([^[:alnum:]_]|$)' "$1" 2>/dev/null
}
scan_dir() { # scan_dir LABEL DIR...
    local label="$1" f n; shift
    printf '%s\n' "--- $label ---"
    for d in "$@"; do
        [[ -d $d ]] || continue
        for f in "$d"/*; do
            [[ -f $f || -L $f ]] || continue
            n=$(indicators "$f")
            printf '  %s [%s, %s, indicators=%s]\n' "$f" "$(owned "$f" && echo package-owned || echo NOT-package-owned)" "$(stat -Lc '%U %a' -- "$f" 2>/dev/null)" "${n:-0}"
        done
    done
}

printf '===== SCHEDULED JOBS BEYOND CRON =====\n'
printf 'at jobs queued: %s\n' "$(atq 2>/dev/null | wc -l)"
ls -la /var/spool/cron/atjobs 2>/dev/null | awk 'NR>3 {print "  atjob:", $9, $3}'
for f in /etc/anacrontab /etc/at.allow /etc/at.deny /etc/cron.allow /etc/cron.deny; do [[ -e $f ]] && printf '  present: %s\n' "$f"; done
scan_dir 'cron.d and cron.* (indicator counts)' /etc/cron.d /etc/cron.hourly /etc/cron.daily /etc/cron.weekly /etc/cron.monthly
printf 'systemd timers (all, names only):\n'
systemctl list-unit-files --type=timer --no-legend --no-pager 2>/dev/null | awk '{print "  " $1, $2}'

printf '\n===== EVENT-DRIVEN HOOKS =====\n'
scan_dir 'NetworkManager dispatcher' /etc/NetworkManager/dispatcher.d /etc/NetworkManager/dispatcher.d/pre-up.d /etc/NetworkManager/dispatcher.d/pre-down.d
scan_dir 'ifupdown hooks' /etc/network/if-up.d /etc/network/if-pre-up.d /etc/network/if-down.d /etc/network/if-post-down.d
scan_dir 'udev rules (custom)' /etc/udev/rules.d
scan_dir 'MOTD / login banner scripts' /etc/update-motd.d
scan_dir 'profile.d' /etc/profile.d
scan_dir 'init.d' /etc/init.d
scan_dir 'PM/ACPI/logrotate/exim-style postinst hooks' /etc/pm/sleep.d /etc/acpi/events /etc/logrotate.d
for f in /etc/rc.local /etc/ssh/sshrc /etc/bash.bashrc /etc/profile /etc/environment; do
    [[ -f $f ]] && printf '  %s: %s indicator line(s), %s\n' "$f" "$(indicators "$f")" "$(owned "$f" && echo package-owned || echo NOT-package-owned)"
done
printf 'APT and dpkg hooks with commands:\n'
grep -RIlE '(Pre|Post)-Invoke|DPkg::(Pre|Post)|APT::Update::Post' /etc/apt/apt.conf.d 2>/dev/null | while read -r f; do
    printf '  %s [%s, indicators=%s]\n' "$f" "$(owned "$f" && echo package-owned || echo NOT-package-owned)" "$(indicators "$f")"
done
ls /etc/dpkg/dpkg.cfg.d /etc/dpkg/dpkg.cfg 2>/dev/null | sed 's/^/  dpkg cfg: /'

printf '\n===== SYSTEMD EXTRAS =====\n'
printf 'System drop-in overrides (override.conf and *.d):\n'
find /etc/systemd/system -mindepth 2 -maxdepth 2 -name '*.conf' -printf '  %p [%u]\n' 2>/dev/null | head -n 30
for f in $(find /etc/systemd/system -maxdepth 1 -type f \( -name '*.service' -o -name '*.timer' -o -name '*.socket' -o -name '*.path' \) 2>/dev/null); do
    printf '  local unit file: %s [indicators=%s]\n' "$f" "$(indicators "$f")"
done
printf 'Units with ExecStart/ExecStartPost outside /usr and /lib (names only):\n'
grep -lE '^Exec(Start|StartPre|StartPost|Stop)[^=]*=[-@+!]*/(tmp|var/tmp|home|opt|srv|dev/shm|root)' /etc/systemd/system/*.service /etc/systemd/system/*/*.conf /usr/lib/systemd/system/*.service 2>/dev/null | sed 's/^/  /'
printf 'Per-user systemd units and user timers:\n'
ls /home/*/.config/systemd/user/* /root/.config/systemd/user/* /etc/systemd/user/*.service /etc/systemd/user/*.timer 2>/dev/null | while read -r f; do
    printf '  %s [%s, indicators=%s]\n' "$f" "$(owned "$f" && echo package-owned || echo NOT-package-owned)" "$(indicators "$f")"
done
printf 'Boot-time module loads: '; ls /etc/modules-load.d 2>/dev/null | tr '\n' ' '; printf '\n'
printf 'Loaded kernel modules not usually present on a desktop VM (names only): '
lsmod | awk 'NR>1 {print $1}' | grep -Ei '(rootkit|diamorphine|reptile|hide|keylog|netfilter_hook|sniff)' | tr '\n' ' '; printf '\n'

printf '\n===== USER-LEVEL PERSISTENCE =====\n'
for d in /home/* /root; do
    u=${d##*/}
    for f in "$d/.bashrc" "$d/.profile" "$d/.bash_profile" "$d/.bash_login" "$d/.bash_logout" "$d/.xprofile" "$d/.xsession" "$d/.xinitrc" "$d/.pam_environment" "$d/.ssh/rc" "$d/.config/autostart"/*; do
        [[ -f $f ]] || continue
        n=$(indicators "$f")
        (( n > 0 )) && printf '  %s: %s indicator line(s)\n' "$f" "$n"
    done
    [[ -d $d/.config/autostart ]] && ls "$d/.config/autostart" | sed "s|^|  $u autostart: |"
    [[ -f $d/.ssh/authorized_keys ]] && printf '  %s has authorized_keys (%s lines)\n' "$u" "$(awk '!/^[[:space:]]*(#|$)/' "$d/.ssh/authorized_keys" | wc -l)"
    crontab -l -u "$u" 2>/dev/null | awk '!/^[[:space:]]*(#|$)/ {n++} END {if (n) printf "  crontab for '"$u"': %d active line(s)\n", n}'
done

printf '\n===== RUNNING PROCESSES THAT ARE NOT PACKAGE-OWNED (names/paths only) =====\n'
for p in /proc/[0-9]*; do
    exe=$(readlink "$p/exe" 2>/dev/null) || continue
    [[ -n $exe ]] || continue
    case $exe in /usr/*|/lib/*|/bin/*|/sbin/*|/opt/CyberPatriot/*) ;; *) printf '  pid %s exe=%s user=%s\n' "${p#/proc/}" "$exe" "$(stat -c %U "$p" 2>/dev/null)" ;; esac
    if [[ $exe == /usr/* && ! -e $exe ]]; then printf '  pid %s exe deleted: %s\n' "${p#/proc/}" "$exe"; fi
done | sort -u | head -n 30
printf 'Processes whose binary was deleted after start (often upgrade leftovers; names only):\n'
for p in /proc/[0-9]*; do
    exe=$(readlink "$p/exe" 2>/dev/null) || continue
    [[ $exe == *' (deleted)' ]] && printf '  %s %s\n' "$(cat "$p/comm" 2>/dev/null)" "${exe% (deleted)}"
done | sort | uniq -c | head -n 25

printf '\n===== NETWORK LISTENERS (process names only) =====\n'
ss -H -tulnp 2>/dev/null | awk '{ proc="-"; if (match($0, /\(\("[^"]+"/)) proc=substr($0,RSTART+3,RLENGTH-4); print $1, $5, proc }' | sort -u

printf '\nPersistence audit complete. Nothing was changed.\n'
