#!/usr/bin/env bash
# PURPOSE: READ-ONLY broad audit for the next batch. Changes nothing.
# Never prints hashes, keys, mail, passwords, file contents or process arguments.
set -u
export LC_ALL=C
shopt -s nullglob

safe_val() { # print a value only if it is short and made of ordinary characters
    local v="$1"
    if [[ ${#v} -le 90 && "$v" =~ ^[A-Za-z0-9_.,:/@\[\]\ \$=+-]*$ ]]; then printf '%s' "$v"; else printf '(custom value omitted)'; fi
}

printf '===== POSTFIX NON-DEFAULT SETTINGS =====\n'
postconf -n 2>/dev/null | while IFS= read -r line; do
    name="${line%% =*}"; value="${line#*= }"
    case "$name" in *passw*|*secret*|*key*|*sasl_password*) printf '%s = (omitted)\n' "$name" ;;
        *) printf '%s = %s\n' "$name" "$(safe_val "$value")" ;; esac
done
printf 'Mail queue: '; postqueue -p 2>/dev/null | tail -n 1
printf 'Alias entries: %s; pipe/file targets: %s\n' \
    "$(awk '!/^[[:space:]]*(#|$)/ {n++} END {print n+0}' /etc/aliases 2>/dev/null)" \
    "$(awk '!/^[[:space:]]*(#|$)/ && /[|\/]/ {n++} END {print n+0}' /etc/aliases 2>/dev/null)"
for f in /etc/postfix/main.cf /etc/postfix/master.cf /etc/aliases /etc/aliases.db /etc/postfix/sasl_passwd; do
    [[ -e "$f" ]] && stat -c '%n %U:%G %a' -- "$f"
done

printf '\n===== PASSWORD AND LOGIN POLICY =====\n'
awk '$1 ~ /^(ENCRYPT_METHOD|UMASK|PASS_MAX_DAYS|PASS_MIN_DAYS|PASS_WARN_AGE|PASS_MIN_LEN|LOGIN_RETRIES|LOGIN_TIMEOUT|FAILLOG_ENAB|LOG_UNKFAIL_ENAB|SYSLOG_SU_ENAB|SYSLOG_SG_ENAB|SU_WHEEL_ONLY|DEFAULT_HOME|USERGROUPS_ENAB)$/ {print $1, $2}' /etc/login.defs
awk '!/^[[:space:]]*(#|$)/' /etc/security/pwquality.conf 2>/dev/null
awk '!/^[[:space:]]*(#|$)/ && /^password/ { out=""; for (i=2;i<=NF;i++) out=out " " $i; print "common-password:" out }' /etc/pam.d/common-password
awk '!/^[[:space:]]*(#|$)/ { out=""; for (i=1;i<=NF;i++) out=out " " $i; print "common-auth:" out }' /etc/pam.d/common-auth
awk '!/^[[:space:]]*(#|$)/' /etc/security/faillock.conf 2>/dev/null
printf 'Accounts with an empty password field: '
awk -F: '$2=="" {printf "%s ", $1; n++} END {if(!n) printf "none"; print ""}' /etc/shadow
printf 'Accounts whose maximum age is not 90 (UID>=1000):\n'
awk -F: 'NR==FNR { if ($3>=1000 && $3<65534) u[$1]=1; next } ($1 in u) && $5!=90 {print "  " $1 " max=" $5}' /etc/passwd /etc/shadow

printf '\n===== ACCOUNTS, GROUPS, KEYS =====\n'
printf 'System accounts (UID<1000, not root) with an interactive shell:\n'
awk -F: '$3<1000 && $3>0 && $7 !~ /(nologin|false|sync|shutdown|halt)$/ && $7!="" {print "  " $1 " " $7}' /etc/passwd
printf 'Regular accounts with unusual shells:\n'
awk -F: '$3>=1000 && $3<65534 && $7 !~ /(\/bash|\/sh|\/zsh|\/dash)$/ {print "  " $1 " " $7}' /etc/passwd
getent group sudo adm lpadmin sambashare docker | awk -F: '{print $1 " members: " ($4==""?"none":$4)}'
for f in /home/*/.ssh/authorized_keys /root/.ssh/authorized_keys; do
    [[ -f "$f" ]] && printf '%s: %s key line(s), mode %s\n' "$f" "$(awk '!/^[[:space:]]*(#|$)/ {n++} END{print n+0}' "$f")" "$(stat -c %a "$f")"
done
for f in /home/*/.forward /home/*/.rhosts /home/*/.netrc /etc/hosts.equiv /root/.rhosts; do
    [[ -e "$f" ]] && printf 'Present: %s\n' "$f"
done
printf 'Home directory modes:\n'
stat -c '  %a %U %n' /home/* 2>/dev/null
printf 'sudoers.d files:\n'
for f in /etc/sudoers.d/*; do
    [[ -f "$f" ]] && printf '  %s (NOPASSWD lines: %s)\n' "${f##*/}" "$(grep -c NOPASSWD "$f" 2>/dev/null)"
done
printf 'NOPASSWD lines in /etc/sudoers: %s\n' "$(grep -c NOPASSWD /etc/sudoers 2>/dev/null)"

printf '\n===== PERMISSIONS =====\n'
printf 'World-writable files under /etc /usr /var/lib /var/spool:\n'
timeout 20 find /etc /usr /var/lib /var/spool -xdev -type f -perm -0002 -printf '  %m %u:%g %p\n' 2>/dev/null | head -n 40
printf 'World-writable directories without sticky bit (system paths):\n'
timeout 20 find /etc /usr /var -xdev -type d -perm -0002 ! -perm -1000 -printf '  %m %p\n' 2>/dev/null | head -n 20
printf 'Files with no owner or group:\n'
timeout 20 find /etc /usr /var /home /opt -xdev \( -nouser -o -nogroup \) -printf '  %u:%g %p\n' 2>/dev/null | head -n 20
stat -c '%n %U:%G %a' /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/sudoers /etc/crontab /etc/ssh/sshd_config /etc/hosts /etc/fstab 2>/dev/null

printf '\n===== NETWORK, STARTUP, SCHEDULED =====\n'
ss -H -tulpn 2>/dev/null | awk '{ proc="-"; if (match($0, /\(\("[^"]+"/)) { proc=substr($0,RSTART+3,RLENGTH-4) } print $1, $5, proc }' | sort -u
printf 'Cron files (names only):\n'
for f in /etc/cron.d/* /etc/cron.daily/* /etc/cron.hourly/* /etc/cron.weekly/* /etc/cron.monthly/* /var/spool/cron/crontabs/*; do
    [[ -f "$f" ]] && printf '  %s %s\n' "$f" "$(dpkg-query -S "$f" >/dev/null 2>&1 && echo package-owned || echo NOT-package-owned)"
done
printf 'User crontabs with active lines:\n'
for f in /var/spool/cron/crontabs/*; do
    [[ -f "$f" ]] && printf '  %s: %s\n' "${f##*/}" "$(awk '!/^[[:space:]]*(#|$)/ {n++} END{print n+0}' "$f")"
done
printf 'Autostart entries (names only):\n'
ls /etc/xdg/autostart/ /home/*/.config/autostart/ 2>/dev/null | sed 's/^/  /'
printf 'GDM daemon settings:\n'
awk -F= '/^[[:space:]]*(AutomaticLoginEnable|AutomaticLogin|TimedLoginEnable|TimedLogin|AllowRoot|DisallowTCP|WaylandEnable)[[:space:]]*=/ {gsub(/[[:space:]]/,"",$1); gsub(/[[:space:]]/,"",$2); print "  " $1 "=" $2}' /etc/gdm3/daemon.conf /etc/gdm3/custom.conf 2>/dev/null

printf '\n===== SOFTWARE =====\n'
printf 'Installed packages worth a look:\n'
dpkg-query -W -f='${Package} ${db:Status-Status}\n' | awk '$2=="installed" && $1 ~ /^(socat|tcpdump|nmap|zenmap|masscan|medusa|nikto|sqlmap|wapiti|kismet|reaver|crunch|cewl|yersinia|dsniff|proxychains.*|tor|openvpn|x11vnc|tightvnc.*|xrdp|rsh.*|talk.*|finger.*|nfs-.*|snmpd|rpcbind|bind9|dovecot.*|exim4.*|samba.*|smbclient|vsftpd|proftpd.*|pure-ftpd|apache2|nginx|lighttpd|mariadb-server|mysql-server|cups|cups-browsed|avahi-daemon|bluez|wireshark.*|tshark|john|ophcrack.*|fcrackzip|pdfcrack|hydra.*|ncat|netcat.*|telnet.*|inetutils-.*|ftp|tnftp|gnome-games|aisleriot|gnome-mines|gnome-sudoku|freeciv.*|supertuxkart|0ad|minetest|transmission.*|deluge.*|qbittorrent.*|rhythmbox|vlc|clamav.*|rkhunter|chkrootkit|lynis|fail2ban)$/ {print "  " $1}'
printf 'Manually installed packages: %s\n' "$(apt-mark showmanual | wc -l)"
apt-mark showmanual | tr '\n' ' ' | fold -s -w 110 | sed 's/^/  /'
printf '\nScripts and unusual binaries in user, temp and optional areas:\n'
timeout 15 find /home /root /tmp /var/tmp /opt /srv /usr/local -xdev -type f \( -name '*.sh' -o -name '*.py' -o -name '*.pl' -o -name '*.rb' -o -name '*.elf' -o -name '*.exe' \) -printf '  %m %u %p\n' 2>/dev/null | head -n 40
printf 'Hidden files directly in home folders (names only):\n'
for d in /home/*; do
    for f in "$d"/.[!.]*; do
        case "${f##*/}" in .bash*|.profile|.cache|.config|.local|.mozilla|.ssh|.gnupg|.dbus|.xsession-errors*|.ICEauthority|.Xauthority|.sudo_as_admin_successful|.lesshst|.viminfo|.face*|.pki) ;; *) printf '  %s\n' "$f" ;; esac
    done
done | head -n 30
printf '\nBroad audit complete. Nothing was changed.\n'
