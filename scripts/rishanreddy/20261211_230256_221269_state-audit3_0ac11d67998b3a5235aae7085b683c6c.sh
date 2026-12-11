#!/usr/bin/env bash
# PURPOSE: READ-ONLY third audit. Changes nothing. Prints names, counts and states only;
# never file contents, hashes, keys, mail or process arguments.
set -u
export LC_ALL=C
shopt -s nullglob

printf '===== DEFAULT BROWSER SETTINGS =====\n'
for a in x-www-browser gnome-www-browser www-browser x-terminal-emulator editor; do
    printf '%s -> %s (%s)\n' "$a" "$(readlink -f /etc/alternatives/$a 2>/dev/null)" \
        "$(update-alternatives --query "$a" 2>/dev/null | awk '$1=="Status:" {print $2}')"
done
dpkg-query -W -f='${Package} ${db:Status-Status}\n' 2>/dev/null | awk '$2=="installed" && $1 ~ /^(firefox.*|epiphany.*|chromium.*|midori|konqueror|falkon|links2?|lynx|w3m|qutebrowser|vivaldi.*|brave.*|google-chrome.*)$/ {print "installed browser package:", $1}'
for u in pparker tstark slang; do
    printf '%s xdg-settings: %s\n' "$u" "$(runuser -u "$u" -- env -i PATH=/usr/bin:/bin HOME=/home/$u XDG_CURRENT_DESKTOP=GNOME xdg-settings get default-web-browser 2>&1 | head -n 1)"
done
for f in /usr/share/applications/defaults.list /usr/share/applications/mimeinfo.cache /etc/xdg/mimeapps.list /usr/share/applications/gnome-mimeapps.list /etc/xdg/gnome-mimeapps.list /usr/local/share/applications/mimeapps.list; do
    [[ -f $f ]] && printf '%s: http=%s html=%s\n' "$f" "$(awk -F= '$1=="x-scheme-handler/http" {print $2}' "$f" | head -n 1)" "$(awk -F= '$1=="text/html" {print $2}' "$f" | head -n 1)"
done
printf 'Per-user mimeapps overrides (user: http handler):\n'
for f in /home/*/.config/mimeapps.list /home/*/.local/share/applications/mimeapps.list; do
    [[ -f $f ]] && printf '  %s: %s\n' "$f" "$(awk -F= '$1=="x-scheme-handler/http" {print $2}' "$f" | head -n 1)"
done

printf '\n===== SET-UID AND SET-GID FILES (not owned by a standard role) =====\n'
timeout 40 find / -xdev -type f \( -perm -4000 -o -perm -2000 \) -printf '%m %u:%g %p\n' 2>/dev/null | sort -k3 |
    while read -r mode owner path; do
        pkg=$(dpkg-query -S -- "$path" 2>/dev/null | head -n 1 | cut -d: -f1)
        printf '  %s %s %s [%s]\n' "$mode" "$owner" "$path" "${pkg:-NO PACKAGE}"
    done | grep -E 'NO PACKAGE|/(find|nano|vim[^ ]*|bash|dash|sh|cp|mv|less|more|env|awk|perl[^ ]*|python[^ ]*|ruby|nmap|tee|dd|cat|tar|zip|node|php[^ ]*|gdb|strace|xxd|base64|systemctl|docker) '

printf '\n===== HOME FOLDER INVENTORY (names only) =====\n'
for d in /home/*; do
    n=${d##*/}
    for sub in Desktop Documents Downloads Music Pictures Videos Public Templates; do
        [[ -d $d/$sub ]] || continue
        c=$(find "$d/$sub" -type f 2>/dev/null | wc -l)
        (( c > 0 )) && printf '%s/%s: %s file(s)\n' "$n" "$sub" "$c"
    done
done
printf 'Files in those folders (path, size):\n'
find /home -xdev -type f \( -path '*/Desktop/*' -o -path '*/Documents/*' -o -path '*/Downloads/*' -o -path '*/Music/*' -o -path '*/Pictures/*' -o -path '*/Videos/*' -o -path '*/Public/*' \) \
    -printf '  %s %p\n' 2>/dev/null | grep -vE 'Forensics Question|CyberPatriot|SetUniqueId|README' | head -n 60
printf 'Extensions seen anywhere under /home and /srv and /opt (count):\n'
find /home /srv /opt -xdev -type f 2>/dev/null | awk -F. 'NF>1 {e=tolower($NF); if (length(e)<=5) c[e]++} END {for (e in c) print "  ." e, c[e]}' |
    grep -E '\.(mp3|mp4|wav|ogg|flac|m4a|aac|wma|avi|mkv|mov|wmv|webm|flv|jpg|jpeg|png|gif|bmp|iso|zip|rar|7z|tar|gz|exe|msi|pdf|docx?|xlsx?|txt|csv|sh|py|bak|torrent|apk|deb|dmg) ' | sort

printf '\n===== POSTFIX SERVICES AND MAP FILES =====\n'
awk '!/^[[:space:]]*(#|$)/ && !/^[[:space:]]/ {printf "  %s type=%s private=%s unpriv=%s chroot=%s cmd=%s\n", $1,$2,$3,$4,$5,$8}' /etc/postfix/master.cf
awk '/^[[:space:]]+-o/ {n++} END {printf "  master.cf option overrides: %d\n", n+0}' /etc/postfix/master.cf
ls /etc/postfix/ 2>/dev/null | sed 's/^/  file: /'
for p in transport_maps virtual_alias_maps canonical_maps sender_canonical_maps recipient_bcc_maps sender_bcc_maps always_bcc local_recipient_maps header_checks body_checks smtpd_milters non_smtpd_milters mail_owner default_privs; do
    v=$(postconf -h "$p" 2>/dev/null); [[ -n $v ]] && printf '  %s is set\n' "$p"
done
ls -la /var/mail /var/spool/mail 2>/dev/null | awk 'NR>3 {print "  mail:", $1, $3, $9}' | head -n 20
printf 'Dot-forward files: %s\n' "$(ls /home/*/.forward 2>/dev/null | wc -l)"

printf '\n===== PAM AND LOGIN HOOKS =====\n'
grep -nE 'pam_permit|pam_rootok|pam_succeed_if|nullok|trust|pam_exec|pam_script' /etc/pam.d/* 2>/dev/null | grep -vE ':[0-9]+:[[:space:]]*#' | sed -E 's/[[:space:]]+/ /g' | cut -c1-140
printf 'ld.so.preload: %s\n' "$([[ -s /etc/ld.so.preload ]] && echo PRESENT || echo absent)"
printf 'profile.d scripts: '; ls /etc/profile.d | tr '\n' ' '; printf '\n'
for f in /etc/profile /etc/bash.bashrc /etc/environment /etc/profile.d/* /home/*/.bashrc /home/*/.profile /root/.bashrc /root/.profile; do
    [[ -f $f ]] || continue
    c=$(grep -cEi '(nc|ncat|netcat|curl|wget|socat|/dev/tcp|base64|chmod [0-9]*[+]?s|nohup|alias sudo|alias su|LD_PRELOAD)' "$f")
    (( c > 0 )) && printf '  %s: %s suspicious-looking line(s)\n' "$f" "$c"
done
printf 'Local systemd units outside packages:\n'
for f in /etc/systemd/system/*.service /etc/systemd/system/*.timer /etc/systemd/system/*.socket /usr/local/lib/systemd/system/*; do
    [[ -f $f ]] && printf '  %s\n' "$f"
done
printf 'Files in /etc not owned by any package and modified in the last 40 days (names only):\n'
find /etc -xdev -type f -mtime -40 2>/dev/null | while read -r f; do dpkg-query -S -- "$f" >/dev/null 2>&1 || printf '  %s\n' "$f"; done | head -n 40
printf '\nThird audit complete. Nothing was changed.\n'
