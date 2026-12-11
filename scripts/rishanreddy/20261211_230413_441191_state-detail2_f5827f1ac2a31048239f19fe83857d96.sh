#!/usr/bin/env bash
# PURPOSE: READ-ONLY. Summarize .forward files and stray files without printing contents.
set -u
export LC_ALL=C
shopt -s nullglob

printf '===== .forward FILES (structure only) =====\n'
for f in /home/*/.forward /root/.forward; do
    [[ -e $f ]] || continue
    printf '%s mode=%s owner=%s size=%s\n' "$f" "$(stat -c %a "$f")" "$(stat -c %U "$f")" "$(stat -c %s "$f")"
    awk '!/^[[:space:]]*(#|$)/ { n++; if ($0 ~ /\|/) pipe++; if ($0 ~ /@/) ext++; if ($0 ~ /^[[:space:]]*"?\//) file++; if ($0 ~ /^[[:space:]]*\\/) local++ }
         END { printf "  active lines=%d, pipe-to-program=%d, address-with-@=%d, write-to-file=%d, local-delivery=%d\n", n+0, pipe+0, ext+0, file+0, local+0 }' "$f"
    awk '!/^[[:space:]]*(#|$)/ && $0 ~ /@/ { d=$0; sub(/^.*@/, "", d); gsub(/[^A-Za-z0-9.-]/, "", d); print "  forwards to domain: " d }' "$f" | sort -u | head -n 3
done
printf 'Other mail-redirect files: '
ls /home/*/.procmailrc /home/*/.maildrop /home/*/.qmail /etc/procmailrc 2>/dev/null | tr '\n' ' '; printf '\n'
printf 'Aliases pointing outside the local system: %s\n' "$(awk '!/^[[:space:]]*(#|$)/ && /@/ {n++} END {print n+0}' /etc/aliases)"
printf 'Alias targets (names only, local only):\n'
awk -F: '!/^[[:space:]]*(#|$)/ && $2 !~ /@|\||\// {gsub(/[[:space:]]/,"",$2); print "  " $1 " -> " $2}' /etc/aliases

printf '\n===== STRAY FILES =====\n'
printf 'Text files under /home, /srv, /opt, /root, /var/www (path, size):\n'
find /home /srv /opt /root /var/www -xdev -type f -iname '*.txt' -printf '  %s %p\n' 2>/dev/null | grep -vE 'Forensics Question' | head -n 30
printf 'Images under /home, /srv, /opt, /root (path, size):\n'
find /home /srv /opt /root -xdev -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.gif' \) -printf '  %s %p\n' 2>/dev/null | head -n 20
printf 'pparker Desktop:\n'; ls -la /home/pparker/Desktop | awk 'NR>3 {print "  " $1, $3, $5, $9}'
printf 'manaplus.desktop launcher: '
awk -F= '$1=="Exec" {print "Exec=" $2} $1=="Name" && !n {print "Name=" $2; n=1}' /home/pparker/Desktop/manaplus.desktop 2>/dev/null | tr '\n' ' '; printf '\n'
printf 'Other launchers in /usr/share/applications for removed or prohibited software: '
ls /usr/share/applications 2>/dev/null | grep -Ei 'manaplus|aircrack|hashcat|ettercap|nmap|wireshark|john|hydra' | tr '\n' ' '; printf '\n'

printf '\n===== GNOME-WWW-BROWSER ALTERNATIVE =====\n'
update-alternatives --display gnome-www-browser 2>/dev/null | awk '/^\/usr/ {print "  " $0}'
printf '\nDetail audit 2 complete. Nothing was changed.\n'
