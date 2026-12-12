#!/usr/bin/env bash
# READ-ONLY, fast (no apt, no dpkg --verify). Never prints hashes or keys.
set -u
export LC_ALL=C
shopt -s nullglob

echo "===== SSHD EFFECTIVE (security keys) ====="
sshd -T 2>/dev/null | grep -Ei '^(permitrootlogin|permitemptypasswords|passwordauthentication|pubkeyauthentication|x11forwarding|maxauthtries|logingracetime|clientaliveinterval|clientalivecountmax|ignorerhosts|hostbasedauthentication|allowtcpforwarding|permituserenvironment|usepam|loglevel|banner|maxsessions|strictmodes|allowusers|denyusers|protocol|kbdinteractiveauthentication|gatewayports|tcpkeepalive|allowagentforwarding) ' | sed 's/^/  /'

echo; echo "===== ACCOUNTS ====="
echo "UID 0 accounts: $(awk -F: '$3==0{print $1}' /etc/passwd | tr '\n' ' ')"
echo "Empty-password accounts: $(awk -F: '$2==""{print $1}' /etc/shadow | tr '\n' ' ')"
echo "Accounts with a usable password (not locked), name only:"; awk -F: '$2!~/^[!*]/ && $2!=""{print "  " $1}' /etc/shadow | tr '\n' ' '; echo
echo "Login shells for UID>=1000 or <1000 with real shell:"; awk -F: '($3>=1000||$3==0) || ($7!~/(nologin|false|sync)$/){print "  " $1 " uid=" $3 " shell=" $7}' /etc/passwd
echo "Duplicate UIDs: $(cut -d: -f3 /etc/passwd | sort | uniq -d | tr '\n' ' ')"
echo "sudo group: $(getent group sudo | cut -d: -f4)"; echo "admin group: $(getent group admin | cut -d: -f4)"
echo "Other privileged groups:"; for g in adm shadow disk docker lxd root staff wheel video kmem; do m=$(getent group $g | cut -d: -f4); [[ -n $m ]] && echo "  $g: $m"; done

echo; echo "===== SUDOERS ====="
grep -RhsE 'NOPASSWD|!authenticate|^[^#]*ALL' /etc/sudoers /etc/sudoers.d/ 2>/dev/null | grep -v '^#' | sed 's/^/  /'
ls -l /etc/sudoers.d 2>/dev/null | sed 's/^/  /'
grep -Ehs '^[^#]*(Defaults)' /etc/sudoers /etc/sudoers.d/* | sed 's/^/  /'

echo; echo "===== FILE PERMISSIONS ====="
stat -c '  %n %a %U:%G' /etc/passwd /etc/shadow /etc/group /etc/gshadow /etc/sudoers /etc/ssh/sshd_config /etc/ssh/ssh_host_*_key /etc/crontab /etc/fstab /etc/gdm3/daemon.conf /boot/grub/grub.cfg /etc/postfix/main.cf /etc/postfix/master.cf 2>/dev/null
echo "Home directory modes:"; stat -c '  %n %a %U' /home/* /root 2>/dev/null
echo "Group/world-writable files in /etc:"; find /etc -xdev \( -perm -0002 -o -perm -0020 \) ! -type l 2>/dev/null | head -n 20 | sed 's/^/  /'
echo "World-writable dirs without sticky (excluding /proc,/sys):"; find / -xdev -type d -perm -0002 ! -perm -1000 2>/dev/null | head -n 15 | sed 's/^/  /'
echo "Files with no owner/group:"; find / -xdev \( -nouser -o -nogroup \) 2>/dev/null | head -n 10 | sed 's/^/  /'

echo; echo "===== LOGIN DEFS / UMASK ====="
grep -E '^(UMASK|PASS_|ENCRYPT_METHOD|LOG_|SU_|FAILLOG|DEFAULT_HOME|USERGROUPS_ENAB|HOME_MODE|SHA_CRYPT)' /etc/login.defs | sed 's/^/  /'
grep -Hs 'umask' /etc/profile /etc/bash.bashrc /etc/profile.d/* /etc/pam.d/common-session* /etc/pam.d/common-session-noninteractive 2>/dev/null | sed 's/^/  /'
echo "TMOUT: $(grep -RhsE 'TMOUT' /etc/profile /etc/profile.d /etc/bash.bashrc | head -n 3 | tr '\n' ' ')"
echo "adduser.conf DIR_MODE: $(grep -E '^DIR_MODE' /etc/adduser.conf)"

echo; echo "===== PAM EXTRA ====="
grep -Hv '^#' /etc/pam.d/su /etc/pam.d/sudo /etc/security/pwquality.conf 2>/dev/null | grep -v ':$' | sed 's/^/  /' | head -n 50
grep -Hs 'pam_' /etc/pam.d/common-password /etc/pam.d/common-account /etc/pam.d/common-session | grep -v ':#' | sed 's/^/  /'

echo; echo "===== GDM / GREETER / SCREEN LOCK ====="
grep -Hv '^#' /etc/gdm3/greeter.dconf-defaults 2>/dev/null | grep -v ':$' | sed 's/^/  /'
ls /etc/dconf/db 2>/dev/null | sed 's/^/  dconf db: /'
for u in /home/*; do n=${u##*/}; f=$u/.config/dconf/user; [[ -e $f ]] && echo "  dconf user db present for $n"; done
echo "Autologin-related lines:"; grep -Ei 'automatic|timed' /etc/gdm3/daemon.conf | sed 's/^/  /'

echo; echo "===== LISTENING AND SERVICES ====="
ss -tulnp 2>/dev/null | awk 'NR==1 || /LISTEN|UNCONN/' | awk '{print "  " $1, $5, $7}' | head -n 25
systemctl list-unit-files --state=enabled --type=service --no-legend 2>/dev/null | awk '{print $1}' | tr '\n' ' '; echo

echo; echo "===== INSTALLED PACKAGES: SUSPICIOUS NAMES ====="
dpkg-query -W -f='${Package} ${db:Status-Abbrev}\n' 2>/dev/null | awk '$2 ~ /^ii/ {print $1}' | grep -Ei '^(john|nmap|wireshark|tshark|ettercap|dsniff|hydra|medusa|nikto|sqlmap|metasploit|netcat|nc$|ncat|socat|tcpdump|aircrack|hashcat|kismet|wifite|reaver|crack|freeciv|minetest|supertux|wesnoth|0ad|zangband|nethack|games|steam|transmission|deluge|qbittorrent|ftp|vsftpd|proftpd|telnet|rsh|talk|finger|rpcbind|nfs-|samba|smbd|snmp|bind9|apache2|nginx|lighttpd|tor|openvpn|x11vnc|tightvnc|xrdp|remmina|anydesk|teamviewer|portmap|yersinia|ophcrack|nbtscan|masscan|fcrackzip|netdiscover)' | tr '\n' ' '; echo
echo "Games/Games category via /usr/games:"; ls /usr/games 2>/dev/null | head -n 20 | tr '\n' ' '; echo

echo; echo "===== SUSPICIOUS FILES BY NAME/TYPE IN HOMES ====="
find /home /root /opt /srv /usr/local /var/tmp -xdev -type f \( -iname '*.mp3' -o -iname '*.mp4' -o -iname '*.avi' -o -iname '*.mkv' -o -iname '*.flac' -o -iname '*.wav' -o -iname '*.m4a' -o -iname '*.wma' -o -iname '*.mov' -o -iname '*.exe' -o -iname '*.pcap' -o -iname '*password*' -o -iname '*passwd*' -o -iname '*secret*' -o -iname '*creds*' -o -iname '*.pwd' -o -iname '*.kdbx' -o -iname '*.torrent' -o -iname '*.rar' -o -iname '*.7z' \) 2>/dev/null | head -n 30 | sed 's/^/  /'

echo; echo "===== SUID/SGID OUTSIDE USUAL ====="
find / -xdev -type f \( -perm -4000 -o -perm -2000 \) 2>/dev/null | grep -vE '^/usr/(bin/(chfn|chsh|gpasswd|newgrp|passwd|su|sudo|mount|umount|expiry|chage|wall|write|ssh-agent|crontab|dotlockfile|bsd-write|pkexec|mlocate|plocate|at|fusermount3|Xorg\.wrap|unix_chkpwd)|lib/(dbus-1\.0/dbus-daemon-launch-helper|openssh/ssh-keysign|polkit-1/polkit-agent-helper-1|eject/dmcrypt-get-device|xorg/Xorg\.wrap)|sbin/(pam_extrausers_chkpwd|unix_chkpwd|postdrop|postqueue)|libexec/.*)|^/bin/|^/sbin/' | sed 's/^/  /'

echo; echo "===== POSTFIX KEY SETTINGS ====="
postconf -n 2>/dev/null | grep -E '^(smtpd_(recipient|relay|client|helo|sender)_restrictions|smtpd_sasl|smtpd_tls|smtp_tls|mynetworks|inet_interfaces|disable_vrfy|smtpd_banner|mydestination|relay_domains|local_recipient|smtpd_helo_required|smtpd_delay|message_size|home_mailbox|alias_maps|always_bcc|recipient_bcc|sender_bcc|smtpd_use_tls|mail_owner|default_privs|setgid_group)' | sed 's/^/  /'
ls -l /etc/aliases 2>/dev/null | sed 's/^/  /'; grep -Ev '^(#|$)' /etc/aliases | sed 's/^/  alias: /' | head -n 20

echo; echo "===== CRON / AT PERMISSIONS ====="
ls -l /etc/cron.allow /etc/cron.deny /etc/at.allow /etc/at.deny 2>/dev/null | sed 's/^/  /'
stat -c '  %n %a' /etc/cron.d /etc/cron.daily /etc/crontab /var/spool/cron/crontabs 2>/dev/null
echo "User crontabs:"; ls /var/spool/cron/crontabs 2>/dev/null | sed 's/^/  /'

echo; echo "===== LOGGING ====="
systemctl is-active rsyslog systemd-journald auditd 2>/dev/null | paste -sd' '
grep -E '^Storage|^ForwardTo' /etc/systemd/journald.conf 2>/dev/null | sed 's/^/  /'
echo; echo "Audit 6 complete. Nothing was changed."
