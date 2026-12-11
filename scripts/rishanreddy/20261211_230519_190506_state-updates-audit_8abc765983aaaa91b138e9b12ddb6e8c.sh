#!/usr/bin/env bash
# PURPOSE: READ-ONLY. What updates are still pending, and how would a full upgrade behave?
set -u
export LC_ALL=C

printf '===== PENDING UPGRADES (simulation) =====\n'
plan=$(timeout 60 apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null)
printf 'Upgrade count: %s; new installs: %s; removals: %s\n' \
    "$(grep -c '^Inst ' <<< "$plan")" "$(grep -c '^Inst .*\[\]' <<< "$plan")" "$(grep -c '^Remv ' <<< "$plan")"
awk '/^Inst / { name=$2; cur=$3; gsub(/[\[\]]/, "", cur); new=$4; gsub(/^\(/, "", new); src=$5; gsub(/[()]/, "", src); printf "  %s %s -> %s\n", name, cur, new }' <<< "$plan" | head -n 120
printf 'Held-back packages (apt upgrade would not touch):\n'
awk '/^The following packages have been kept back:/ {k=1; next} k && /^[[:space:]]/ {print} !/^[[:space:]]/ {k=0}' <<< "$(timeout 60 apt-get -s upgrade 2>/dev/null)" | head -n 10
printf '\n===== FULL-UPGRADE (dist-upgrade) SIMULATION =====\n'
full=$(timeout 60 apt-get -s -o Debug::NoLocking=1 dist-upgrade 2>/dev/null)
printf 'Upgrades: %s; new installs: %s; removals: %s\n' \
    "$(grep -c '^Inst ' <<< "$full")" "$(grep '^Inst ' <<< "$full" | grep -vc '\[')" "$(grep -c '^Remv ' <<< "$full")"
grep -E '^(Remv|Inst linux-image|Inst linux-headers)' <<< "$full" | cut -c1-100 | head -n 20

printf '\n===== PACKAGES THAT AFFECT REQUIRED SERVICES =====\n'
for p in postfix gdm3 libc6 systemd linux-image-amd64 openssh-server openssl sudo chromium libpam0g libpam-modules apt dpkg bash; do
    printf '  %s installed=%s candidate=%s\n' "$p" "$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null)" "$(apt-cache policy "$p" 2>/dev/null | awk '$1=="Candidate:" {print $2}')"
done
printf 'Running kernel: %s; installed image packages: %s\n' "$(uname -r)" "$(dpkg-query -W -f='${Package} ' 'linux-image-*' 2>/dev/null | tr -s ' ')"

printf '\n===== MISC =====\n'
printf 'default-display-manager: %s\n' "$(cat /etc/X11/default-display-manager 2>/dev/null)"
printf 'display-manager.service -> %s\n' "$(readlink -f /etc/systemd/system/display-manager.service)"
for s in nftables.service firewalld.service iptables.service netfilter-persistent.service; do
    printf '  %s: enabled=%s active=%s\n' "$s" "$(systemctl is-enabled "$s" 2>/dev/null)" "$(systemctl is-active "$s" 2>/dev/null)"
done
dpkg-query -W -f='${Package} ${db:Status-Status}\n' 2>/dev/null | awk '$2=="installed" && $1 ~ /^(gufw|firewalld|nftables|iptables-persistent|netfilter-persistent|shorewall|fail2ban|ufw)$/ {print "  firewall package:", $1}'
printf 'Disk free on / and /root: %s\n' "$(df -Pk / | awk 'NR==2 {printf "%d MiB", $4/1024}')"
printf '\nUpdates audit complete. Nothing was changed.\n'
