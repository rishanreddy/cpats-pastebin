#!/usr/bin/env bash
# Read-only: summarize policy and package candidates for the next batches.
# Neither password hashes nor raw configuration, browser profiles or job commands
# are read into the public output.
set -u
export LC_ALL=C

printf '===== ACCOUNTS AND PASSWORD POLICY =====\n'
passwd -S root | awk '{ print $1, "status=" $2 }'
passwd -S hhogan | awk '{ print $1, "status=" $2, "last-change=" $3 }'
awk '$1 ~ /^PASS_(MAX_DAYS|MIN_DAYS|WARN_AGE)$/ && $2 ~ /^[0-9]+$/ { print $1, $2 }' /etc/login.defs
for file in /etc/pam.d/common-auth /etc/pam.d/common-password; do
    awk '
        /^[[:space:]]*#/ { next }
        {
            for (i=1; i<=NF; i++) {
                if ($i ~ /^(pam_(unix|pwquality|pwhistory|passwdqc)\.so|nullok|use_authtok|yescrypt|sha512|enforce_for_root)$/ ||
                    $i ~ /^(minlen|remember|retry|[duloc]credit|difok)=-?[0-9]+$/) {
                    print FILENAME, FNR, $i
                }
            }
        }
    ' "$file"
done

printf '\n===== GDM LOGIN POLICY =====\n'
for file in /etc/pam.d/gdm-password /etc/pam.d/gdm-autologin; do
    awk '
        /^[[:space:]]*#/ { next }
        $1=="auth" && $3=="pam_succeed_if.so" && $5=="!=" {
            if ($4=="uid" && $6=="0") uid++
            if ($4=="user" && $6=="root") name++
        }
        END { printf "%s: deny-UID-zero=%d, deny-root-by-name=%d\n", FILENAME, uid+0, name+0 }
    ' "$file"
done
for file in /etc/gdm3/daemon.conf /etc/gdm3/custom.conf /run/gdm/custom.conf /run/gdm3/custom.conf; do
    [[ -r "$file" ]] || continue
    awk -F= '
        $1 ~ /^[[:space:]]*(AutomaticLogin|TimedLogin)(Enable)?[[:space:]]*$/ {
            key=$1; value=$2
            gsub(/[[:space:]]/, "", key); gsub(/[[:space:]]/, "", value)
            if (value !~ /^(root|pparker|true|false|yes|no|0|1)$/) value="custom"
            print FILENAME, key "=" value
        }
    ' "$file"
done

printf '\n===== SELECTED EFFECTIVE SSH SETTINGS =====\n'
if command -v sshd >/dev/null; then
    sshd -T 2>/dev/null | awk '
        $1 ~ /^(permitrootlogin|permitemptypasswords|passwordauthentication|x11forwarding|usepam|maxauthtries)$/ &&
        $2 ~ /^(yes|no|prohibit-password|without-password|forced-commands-only|[0-9]+)$/ { print $1, $2 }
    '
fi

printf '\n===== SELECTED INSTALLED PACKAGES AND UPDATES =====\n'
dpkg-query -W -f='${Package} ${db:Status-Status}\n' |
    awk '$2=="installed" && $1 ~ /^(nmap|ncat|netcat.*|ettercap.*|john|hydra.*|wireshark.*|telnet.*|inetutils-telnet.*|vsftpd|proftpd.*|freeciv.*|supertux.*|wesnoth.*|aisleriot|transmission.*|qbittorrent.*|libpam-pwquality|libpam-pwhistory|unattended-upgrades)$/ { print $1 }'
apt-cache policy sudo openssh-server postfix chromium |
    awk '/^(sudo|openssh-server|postfix|chromium):$/ || /^[[:space:]]*(Installed|Candidate):[[:space:]]+[a-zA-Z0-9:.+~()_-]+$/'
ps -eo comm= | awk '$1 ~ /^chromium(-browser)?$/ { count++ } END { printf "Chromium processes: %d\n", count+0 }'

printf '\n===== MEDIA CANDIDATES IN USER HOME FOLDERS =====\n'
timeout 12 find /home -xdev -type f \( -iname '*.mp3' -o -iname '*.mp4' -o -iname '*.flac' -o -iname '*.m4a' -o -iname '*.mkv' -o -iname '*.avi' \) \
    -printf '%f\n' 2>/dev/null |
    awk '{ ext=tolower($0); sub(/^.*\./, "", ext); counts[ext]++ }
         END { for (ext in counts) print ext, counts[ext]; if (!NR) print "No candidate media matched." }'
case "${PIPESTATUS[0]}" in
    0) ;;
    *) printf 'Media search was incomplete; counts may be partial.\n' ;;
esac
