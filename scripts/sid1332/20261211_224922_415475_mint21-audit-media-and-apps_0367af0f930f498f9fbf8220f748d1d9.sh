#!/usr/bin/env bash
# Arc Foundry Mint 21. Read-only media, game, and software inventory.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release ||
    { echo 'Use root on Linux Mint 21.'; exit 2; }
{ exec 3>/dev/tty; } 2>/dev/null ||
    { echo 'Run from an interactive VM terminal for private findings.'; exit 2; }
printf '\n=== Private candidate media files ===\n' >&3
roots=()
for dir in /home /root /opt /srv /var/www /var/tmp /tmp /usr/local/share /media /mnt; do
    [[ ! -d $dir || -L $dir ]] || roots+=("$dir")
done
media=0
unknown=0
while IFS= read -r -d '' file_path; do
    type=unknown
    if command -v file >/dev/null; then
        type=$(file --brief --mime-type -- "$file_path" 2>/dev/null) || type=unknown
        [[ $type =~ ^[A-Za-z0-9.+-]+/[A-Za-z0-9.+-]+$ ]] || type=unknown
    fi
    case $type in
        audio/*|video/*|application/ogg)
            ((media+=1))
            printf 'Media %s: %q\n' "$type" "$file_path" >&3 ;;
        *) if [[ $type == unknown ]]; then type='unverified'; fi
            ((unknown+=1))
            printf 'Extension match (%s): %q\n' "$type" "$file_path" >&3 ;;
    esac
done < <(
    find "${roots[@]}" -xdev \
        \( -type d \( -name .cache -o -name .git -o -name 'cpats_run_*' -o -name 'mint21-*' -o -path /opt/CyberPatriot \) -prune \) -o \
        \( -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.wav' -o -iname '*.aac' -o \
                      -iname '*.m4a' -o -iname '*.opus' -o -iname '*.ogg' -o -iname '*.oga' -o \
                      -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.webm' -o \
                      -iname '*.mov' -o -iname '*.wmv' -o -iname '*.mpg' -o -iname '*.mpeg' \) -print0 \) 2>/dev/null
)
printf 'Media with matching file type: %s. Extension-only leads: %s.\n' "$media" "$unknown"

printf '\n=== Private MIME scan for extensionless or renamed files ===\n' >&3
renamed=0
if command -v file >/dev/null; then
    # Filenames and file descriptions stay on the VM. Limit this extra scan to likely custom file locations.
    limited=()
    for dir in /home /root /opt /srv /var/tmp; do [[ ! -d $dir || -L $dir ]] || limited+=("$dir"); done
    if (( ${#limited[@]} )); then
        while IFS= read -r -d '' path; do
            case "${path,,}" in
                *.aac|*.avi|*.flac|*.m4a|*.mkv|*.mov|*.mp3|*.mp4|*.mpeg|*.mpg|*.oga|*.ogg|*.opus|*.wav|*.webm|*.wmv) continue ;;
            esac
            type=$(file --brief --mime-type -- "$path" 2>/dev/null) || continue
            case $type in audio/*|video/*|application/ogg)
                ((renamed+=1)); printf 'Media %s: %q\n' "$type" "$path" >&3 ;;
            esac
        done < <(find "${limited[@]}" -xdev \
            \( -type d \( -name .cache -o -name .git -o -name .config -o -name .local -o -name .mozilla -o -name 'mint21-*' -o -path /opt/CyberPatriot \) -prune \) -o \
            \( -type f -size +256k -print0 \) 2>/dev/null)
    fi
fi
printf 'Additional media by file type: %s.\n' "$renamed"

printf '\n=== Private installed-tool and game candidates ===\n' >&3
inventory=$(dpkg-query -W -f='${db:Status-Status}\t${Package}\t${Section}\n' 2>/dev/null) || exit 2
candidates=$(awk -F '\t' '$1=="installed" {
    if ($3 ~ /(^|\/)games$/ || $2~/^(aircrack-ng|bettercap|burpsuite|ettercap(-common|-graphical|-text-only)?|hashcat(-data)?|hydra(-gtk)?|john(-data)?|kismet|masscan|metasploit(-framework)?|nbtscan|netcat-traditional|nikto|nmap|ophcrack|reaver|sqlmap|tcpdump|testdisk|tshark|wireshark(-common|-qt)?|zenmap|snmpd|salt-minion|puppet(-agent)?|ansible|chef|nagios-nrpe-server|openvpn|steam(-installer)?|lutris|wine([0-9]+)?|dosbox|retroarch|vlc|hypnotix|celluloid|audacious|rhythmbox)$/)
        printf "%s [%s]\n",$2,$3
}' <<<"$inventory")
if [[ -n $candidates ]]; then printf '%s\n' "$candidates" >&3
else printf 'No matches for the selected package categories.\n' >&3; fi

printf '\n=== Private non-APT and per-user app leads ===\n' >&3
if command -v flatpak >/dev/null; then
    echo 'System Flatpak apps:' >&3
    flatpak list --system --app --columns=application,version 2>/dev/null | sed -n '1,80l' >&3
fi
if command -v snap >/dev/null; then
    echo 'Snap apps:' >&3
    timeout 5s snap list 2>/dev/null | sed -n '1,80l' >&3
fi
for dir in /usr/local/bin /usr/local/sbin /opt; do
    [[ -d $dir ]] || continue
    printf 'Review local entries in %s:\n' "$dir" >&3
    find "$dir" -maxdepth 1 -mindepth 1 -not -path /opt/CyberPatriot -printf '%f\n' 2>/dev/null | sed -n '1,100l' >&3
done
echo 'Per-user AppImages and user Flatpak apps:' >&3
find /home -xdev \
    \( -type d \( -name .cache -o -name .git \) -prune \) -o \
    \( -type f -iname '*.appimage' -o -type d -path '*/.local/share/flatpak/app/*' -prune \) -print 2>/dev/null |
    sed -n '1,80l' >&3

echo 'Audit complete. Candidate names and paths are displayed only in the VM terminal.'
