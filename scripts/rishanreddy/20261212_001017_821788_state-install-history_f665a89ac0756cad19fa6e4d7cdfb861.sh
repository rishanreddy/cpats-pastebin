#!/usr/bin/env bash
# READ-ONLY. What was installed after the base image, and anything installed outside apt.
set -u
export LC_ALL=C
shopt -s nullglob

printf '===== APT HISTORY: COMMANDS AND PACKAGE NAMES INSTALLED (names only) =====\n'
for f in /var/log/apt/history.log /var/log/apt/history.log.*.gz; do
    [[ -f $f ]] || continue
    printf -- '--- %s ---\n' "$f"
    case $f in *.gz) reader='zcat' ;; *) reader='cat' ;; esac
    $reader "$f" 2>/dev/null | awk '
        /^Start-Date:/ { date=$2 " " $3 }
        /^Commandline:/ { sub(/^Commandline: /, ""); cmd=$0 }
        /^Install:/ {
            line=$0; sub(/^Install: /, "", line)
            n=gsub(/\), /, ")\n", line)
            split(line, parts, "\n")
            names=""
            for (i in parts) { p=parts[i]; sub(/:[a-z0-9]+ .*/, "", p); sub(/ .*/, "", p); if (parts[i] !~ /automatic/) names=names " " p }
            printf "%s | %s\n   manually requested:%s\n", date, cmd, names
        }
        /^(Remove|Purge):/ { printf "   REMOVED in that run: %s\n", substr($0, 1, 160) }
    ' | cut -c1-400
done

printf '\n===== DPKG.LOG: NEWEST INSTALL DATES (name only, newest 40) =====\n'
zcat -f /var/log/dpkg.log* 2>/dev/null | awk '$3=="install" {print $1, $2, $4}' | sort | tail -n 40 | sed 's/:amd64//; s/:all//'

printf '\n===== NON-APT SOFTWARE =====\n'
for c in pip pip3 pipx snap flatpak npm gem cargo go; do command -v "$c" >/dev/null && printf 'tool present: %s\n' "$c"; done
command -v pip3 >/dev/null && { printf 'pip3 list (outside dist-packages owned by dpkg shown anyway):\n'; pip3 list 2>/dev/null | head -n 40 | sed 's/^/  /'; }
command -v snap >/dev/null && snap list 2>/dev/null | sed 's/^/  /'
command -v flatpak >/dev/null && flatpak list 2>/dev/null | sed 's/^/  /'
ls -la /usr/local/lib/python3*/dist-packages /usr/local/lib/python3*/site-packages /home/*/.local/lib 2>/dev/null | head -n 20
ls -la /home/*/.local/bin /home/*/bin /usr/local/bin /usr/local/sbin /opt 2>/dev/null | grep -v '^total' | head -n 30
find / -xdev -type f \( -iname '*.AppImage' -o -iname '*.run' -o -iname '*.bin' \) -not -path '/proc/*' -not -path '/usr/lib/*' -not -path '/usr/share/*' -not -path '/boot/*' -not -path '/var/lib/*' -not -path '/root/afa-*' -printf '  %s %p\n' 2>/dev/null | head -n 10

printf '\n===== FULL MANUAL PACKAGE LIST, NON-LIBRARY (names only) =====\n'
apt-mark showmanual | grep -vE '^(lib|linux-|python3-|fonts-|gir1|xserver|firmware|task-|hunspell|hyphen|mythes|ibus|gnome-|mate-|gstreamer|gvfs|pulse|ca-cert|locales)' | tr '\n' ' ' | fold -s -w 120 | sed 's/^/  /'
printf '\n\nDone. Nothing was changed.\n'
