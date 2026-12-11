#!/usr/bin/env bash
# PURPOSE: READ-ONLY whole-filesystem scan for unowned media, tools and credential-like files.
# Prints paths and sizes only. Never prints file contents.
set -u
export LC_ALL=C

owned() { dpkg-query -S -- "$1" >/dev/null 2>&1; }

printf '===== MEDIA FILES NOT OWNED BY A PACKAGE (entire filesystem) =====\n'
timeout 90 find / -xdev \( -path /proc -o -path /sys -o -path /root/afa-\* -o -path /opt/CyberPatriot -o -path /var/lib/dpkg -o -path /usr/share/doc \) -prune -o \
    -type f \( -iname '*.mp3' -o -iname '*.mp4' -o -iname '*.m4a' -o -iname '*.m4v' -o -iname '*.wav' -o -iname '*.ogg' -o -iname '*.oga' -o -iname '*.ogv' \
    -o -iname '*.flac' -o -iname '*.aac' -o -iname '*.wma' -o -iname '*.wmv' -o -iname '*.avi' -o -iname '*.mkv' -o -iname '*.mov' -o -iname '*.webm' \
    -o -iname '*.flv' -o -iname '*.mpg' -o -iname '*.mpeg' -o -iname '*.3gp' -o -iname '*.opus' -o -iname '*.mid' -o -iname '*.midi' -o -iname '*.aiff' \) \
    -print 2>/dev/null | head -n 400 | while IFS= read -r f; do
        owned "$f" || printf '  %s %s\n' "$(stat -c '%s %U' -- "$f")" "$f"
    done | head -n 60
printf '(end of unowned media list)\n'

printf '\n===== BINARIES AND TOOLS OUTSIDE PACKAGE PATHS =====\n'
for d in /usr/local /opt /srv /tmp /var/tmp /var/www /mnt /media /home /root; do
    [[ -d $d ]] || continue
    timeout 15 find "$d" -xdev -path /root/afa-\* -prune -o -path /opt/CyberPatriot -prune -o -type f -perm -u+x ! -name '*.desktop' ! -path '*/.mozilla/*' ! -path '*/.config/chromium/*' ! -path '*/.cache/*' ! -path '*/Downloads/*' \
        -printf '  %m %U %p\n' 2>/dev/null | head -n 15
done
printf 'Hacking-tool names anywhere on disk:\n'
timeout 60 find / -xdev \( -path /proc -o -path /sys -o -path /root/afa-\* \) -prune -o -type f \
    \( -iname 'nmap' -o -iname 'ncat' -o -iname 'nc' -o -iname 'netcat' -o -iname 'john' -o -iname 'hydra' -o -iname 'hashcat*' -o -iname 'aircrack*' -o -iname 'airodump*' \
    -o -iname 'ettercap*' -o -iname 'sqlmap*' -o -iname 'nikto*' -o -iname 'msfconsole' -o -iname 'metasploit*' -o -iname 'wireshark' -o -iname 'tshark' -o -iname 'tcpdump' \
    -o -iname 'ophcrack*' -o -iname 'medusa' -o -iname 'crunch' -o -iname 'cewl' -o -iname 'dirb' -o -iname 'gobuster' -o -iname 'masscan' -o -iname 'socat' -o -iname 'hping3' \
    -o -iname 'responder*' -o -iname 'mimikatz*' -o -iname 'linpeas*' -o -iname 'pspy*' -o -iname 'nbtscan' -o -iname 'snmpwalk' -o -iname 'fcrackzip' -o -iname 'pdfcrack' \) \
    -printf '  %m %u %p\n' 2>/dev/null | head -n 20

printf '\n===== CREDENTIAL-LIKE FILE NAMES =====\n'
timeout 40 find /home /root /srv /opt /var/www /tmp /var/tmp /etc -xdev \( -path /root/afa-\* -o -path /opt/CyberPatriot -o -path '*/.config/chromium/*' -o -path '*/.mozilla/*' -o -path /etc/ssl -o -path /etc/ssh \) -prune -o -type f \
    \( -iname '*passw*' -o -iname '*credential*' -o -iname '*secret*' -o -iname '*.kdbx' -o -iname 'id_rsa*' -o -iname 'id_ed25519*' -o -iname '*.pem' -o -iname '*.key' -o -iname '.netrc' -o -iname '*.pfx' \) \
    -printf '  %m %u %s %p\n' 2>/dev/null | grep -vE '/etc/(pam\.d|security|postfix/sasl|ca-certificates|X11|pki|apparmor)' | head -n 25

printf '\n===== FILES MODIFIED IN THE LAST 3 DAYS OUTSIDE EXPECTED AREAS (names only) =====\n'
timeout 40 find / -xdev \( -path /proc -o -path /sys -o -path /run -o -path /var/lib -o -path /var/cache -o -path /var/log -o -path /root -o -path /home/pparker/.config -o -path /home/pparker/.cache -o -path /home/pparker/.mozilla -o -path /tmp -o -path /usr -o -path /var/spool -o -path /etc -o -path /boot \) -prune -o -type f -mtime -3 -printf '  %TY-%Tm-%Td %p\n' 2>/dev/null | head -n 25
printf '\nFilesystem scan complete. Nothing was changed.\n'
