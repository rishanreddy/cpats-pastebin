#!/usr/bin/env bash
# Read-only diagnostics. Send only selected configuration facts to the relay.
set -u
export LC_ALL=C
log=/root/mint21-checklist.7JO3oPsh/ufw.log
printf '=== Firewall ===\n'
ufw status 2>/dev/null | grep '^Status:' || :
if [[ -r $log ]]; then
    awk '
        /ERROR|Problem running|not found|failed|Invalid/ {
            if (tolower($0) ~ /wrong number|invalid syntax|invalid position|invalid rule|invalid port|invalid command|bad port/) failure["command or insertion syntax"]=1
            else if (tolower($0) ~ /iptables|ip6tables|nft|netfilter/) failure["iptables or netfilter backend"]=1
            else if (tolower($0) ~ /before[.]rules|after[.]rules|user[.]rules|restor/) failure["firewall rules load"]=1
            else if (tolower($0) ~ /permission|not permitted/) failure["permissions"]=1
            else failure["other error in private log"]=1
        }
        /Firewall is active/ {enabled=1}
        END {for (f in failure) print "UFW indicates " f; print "Enable success text:", enabled ? "yes" : "no"}
    ' "$log"
else echo 'Private log unavailable.'; fi
for mode in direct resolved; do
    if [[ $mode == direct ]]; then
        code=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null)
    else
        code=$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null)
    fi
    [[ $code =~ ^[0-9]{3}$ ]] && printf 'Wiki %s HTTP status: %s\n' "$mode" "$code"
done
printf '=== LightDM ===\n'
lightdm --show-config 2>&1 | awk '
    /^[[:blank:]]*\[/ {
        seat=($0 ~ /\[Seat:/)
        if (seat) print "Seat:", ($0 ~ /\[Seat:\*\]/ ? "wildcard" : "specific")
    }
    seat && /(^|[[:blank:]])(allow-guest|autologin-guest)[[:blank:]]*=/ {
        if (match($0,/(allow-guest|autologin-guest)[[:blank:]]*=[[:blank:]]*(true|false)/)) print substr($0,RSTART,RLENGTH)
    }
'
for file in /etc/lightdm/lightdm.conf /etc/lightdm/lightdm.conf.d/*.conf /usr/share/lightdm/lightdm.conf.d/*.conf; do
    [[ -f $file ]] || continue
    awk '/^[[:blank:]]*(allow-guest|autologin-guest)[[:blank:]]*=/ {found=1} END {exit !found}' "$file" &&
        printf 'Guest settings file: %q\n' "$file"
done
printf '=== Chromium ===\n'
for package in chromium chromium-browser; do
    dpkg-query -W -f='${Package} ${db:Status-Status} ${Version}\n' "$package" 2>/dev/null || :
done
for file in /usr/bin/chromium /usr/bin/chromium-browser; do
    if [[ -x $file ]]; then printf 'Executable: %s\n' "$file"; fi
done
for file in /usr/share/applications/chromium.desktop /usr/share/applications/chromium-browser.desktop; do
    if [[ -f $file ]]; then printf 'Desktop entry: %s\n' "$file"; fi
done
update-alternatives --list x-www-browser 2>/dev/null | grep -E '^/usr/bin/chromium(-browser)?$' || :
