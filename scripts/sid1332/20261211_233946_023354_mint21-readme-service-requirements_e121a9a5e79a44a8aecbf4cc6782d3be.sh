#!/usr/bin/env bash
# READ ONLY: locate scenario README and report service requirements, excluding credential lines.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
count=0
while IFS= read -r -d '' item; do
    [[ -f $item ]] || continue
    case "${item,,}" in *.desktop)
        printf '\nREADME launcher %q\n' "$item" >&3
        grep -E '^(URL|Exec)=' "$item" | sed -n '1,5l' >&3
        echo 'README launcher found; its target is displayed only on the VM.'
        continue ;;
    esac
    mime=$(file -b --mime-type -- "$item" 2>/dev/null)
    case "$mime" in text/*|application/xhtml+xml) ;; *) continue;; esac
    ((count+=1))
    printf '\n=== Scenario document %s ===\n' "$count"
    if [[ $item =~ ^/opt/CyberPatriot/[a-zA-Z0-9_./+-]+$ ]]; then printf 'Source: %s\n' "$item"; fi
    # Split HTML block elements before stripping markup. Never execute markup or scripts.
    text=$(sed -E 's/<\/?(p|br|h[1-6]|li|tr|div|ul|ol|pre)([[:space:]][^>]*)?[[:space:]]*\/?>/\n/Ig; s/<[^>]*>/ /g; s/&nbsp;|&#160;/ /g; s/&amp;/\&/g' "$item")
    printf '%s\n' "$text" | awk '
        {gsub(/[[:space:]]+/," ");sub(/^ /,"");sub(/ $/,""); line=tolower($0)}
        line ~ /(password|passphrase|credential|token|secret|private key|unique.*id|team.*id)/ {next}
        line ~ /(service|server|proxy|squid|critical|required|polling|network monitoring)/ && length($0)>0 && length($0)<=1400 {print}
    ' | head -n 45
    if grep -Eiq 'squid|proxy|caching' <<<"$text"; then
        echo 'Proxy-related wording present; review before any shutdown.'
    else echo 'No squid/proxy/caching wording in this scenario document.'; fi
done < <(find /opt/CyberPatriot /home/pparker/Desktop -maxdepth 3 -type f -iname '*readme*' -print0 2>/dev/null)
printf '\nScenario text documents examined: %s\n' "$count"
echo 'No service changed.'
