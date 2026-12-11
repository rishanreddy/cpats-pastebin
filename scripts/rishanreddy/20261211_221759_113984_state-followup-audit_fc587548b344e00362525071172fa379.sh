#!/usr/bin/env bash
# Read-only follow-up on Debian checklist candidates. Do not expose command
# arguments, credentials, mail contents or raw cron or startup entries.
set -u
export LC_ALL=C

printf '===== PROHIBITED SOFTWARE CANDIDATES =====\n'
dpkg-query -W -f='${Package} ${db:Status-Status}\n' | awk '
    $2=="installed" && $1 ~ /^(inetutils-(telnet|ftp).*|telnet.*|tnftp|ftp|rsh.*|ncat|netcat.*|nmap.*|john.*|hashcat.*|hydra.*|aircrack.*|ettercap.*|wireshark.*|tshark|dsniff|hping3|nikto|sqlmap|ophcrack.*|fcrackzip|pdfcrack|transmission.*|qbittorrent.*)$/ {print $1}
'
for dir in /usr/local/bin /usr/local/sbin /opt /srv; do
    [[ -d "$dir" ]] || continue
    timeout 4 find "$dir" -xdev -maxdepth 3 -type f \
        \( -iname '*netcat*' -o -iname 'ncat' -o -iname 'nmap' -o -iname 'john' -o -iname 'hydra' \
        -o -iname 'hashcat' -o -iname 'sqlmap*' -o -iname 'ettercap' \) -printf '%f\n' 2>/dev/null
done
if plan=$(timeout 12 apt-get -s -o Debug::NoLocking=1 remove inetutils-telnet 2>/dev/null); then
    awk '/^(Inst|Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Telnet removal simulation:", $1, $2 }' <<< "$plan"
fi

printf '\n===== NON-WORK MEDIA CANDIDATES =====\n'
timeout 15 find /home /root /opt /srv -xdev -type f \
    \( -iname '*.mp3' -o -iname '*.wav' -o -iname '*.ogg' -o -iname '*.flac' -o -iname '*.m4a' \
    -o -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.mov' -o -iname '*.wmv' \) \
    -printf '%p\n' 2>/dev/null | awk -F/ '
        { scope=$2; name=$NF; sub(/^.*\./, "", name); counts[scope "/" tolower(name)]++ }
        END { for (key in counts) print key, counts[key]; if (!NR) print "No candidate media found in those paths." }
    '
case "${PIPESTATUS[0]}" in 0) ;; *) printf 'Media scan incomplete; counts may be partial.\n';; esac

printf '\n===== STARTUP AND SCHEDULED TASK LEADS =====\n'
shopt -s nullglob
for file in /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/* /etc/rc.local \
    /etc/xdg/autostart/*.desktop /home/*/.config/autostart/*.desktop; do
    [[ -f "$file" && -r "$file" ]] || continue
    awk '
        /^[[:space:]]*(#|;|$)/ { next }
        {
            line=tolower($0)
            if (line ~ /(^|[[:space:]\/;&|=])(nc|ncat|netcat|curl|wget|socat)([[:space:];&|]|$)/ ||
                line ~ /\/dev\/tcp|base64[[:space:]].*(-d|--decode)|polling|remote.?manage/) matches++
        }
        END {
            if (matches) printf "%s: %d network or polling indicators; command omitted.\n", FILENAME, matches
        }
    ' "$file"
done
systemctl list-unit-files --type=service,timer --state=enabled --no-pager --no-legend 2>/dev/null |
    awk '$1 ~ /^[a-zA-Z0-9_.@-]+\.(service|timer)$/ && $1 ~ /poll|puppet|chef|salt|ansible|ftp|telnet|cups|avahi|rsyslog|unattended|apt-daily/ {print $1, $2}'

printf '\n===== REMAINING AUTHENTICATION AND POSTFIX POLICY =====\n'
/usr/sbin/sshd -T 2>/dev/null | awk '
    $1 ~ /^(logingracetime|maxauthtries|pubkeyauthentication|usedns|permitemptypasswords|passwordauthentication|permitrootlogin|x11forwarding)$/ &&
    $2 ~ /^(yes|no|[0-9]+)$/ { print $1,$2 }
'
awk '
    /^[[:space:]]*(#|$)/ { next }
    /pam_faillock\.so/ { count++ }
    END { printf "Active common-auth pam_faillock rules: %d\n", count+0 }
' /etc/pam.d/common-auth
for setting in smtpd_helo_required disable_vrfy_command smtpd_tls_security_level smtpd_sasl_auth_enable \
    smtpd_reject_unlisted_recipient smtpd_reject_unlisted_sender; do
    value=$(postconf -h "$setting" 2>/dev/null) || continue
    case "$value" in yes|no|none|may|encrypt) printf '%s: %s\n' "$setting" "$value" ;; esac
done
