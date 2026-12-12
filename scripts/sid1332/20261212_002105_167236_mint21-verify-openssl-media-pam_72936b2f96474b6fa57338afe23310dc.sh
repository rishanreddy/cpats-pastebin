#!/usr/bin/env bash
# READ ONLY: independent OpenSSL verification, media-match classification and PAM update plan.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== OpenSSL independent verification ==='
dpkg-query -W -f='${binary:Package} ${Version}\n' openssl libssl3
openssl version
apache2ctl configtest >/dev/null 2>&1 && echo 'Apache configuration validates.'
for path in / /docs/; do curl --noproxy '*' -s -o /dev/null --max-time 10 -w "Wiki $path HTTP %{http_code}\n" "http://wiki.arcfoundry.local$path"; done
curl -s -o /dev/null --max-time 20 -w 'GitHub HTTPS HTTP %{http_code}\n' https://raw.githubusercontent.com/rishanreddy/cpats-pastebin/main/runner.sh
echo '=== Checklist media-match classification ==='
scoring=0; recovery=0; other=0
while IFS= read -r -d '' file; do
    case "$file" in
        /opt/CyberPatriot/*) ((scoring+=1)); continue;;
        /root/mint21-*/*|/root/afa-*/*) ((recovery+=1)); continue;;
    esac
    ((other+=1))
    printf 'Media filename lead %q\n' "$file" >&3
    file -b --mime-type -- "$file" >&3
done < <(find /home /root /opt /srv -xdev -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.wav' -o -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.mov' -o -iname '*.wmv' \) -print0 2>/dev/null)
printf 'Matches in scoring resources=%s; recovery directories=%s; other locations=%s\n' "$scoring" "$recovery" "$other"
echo 'Scoring resources are preserved.'
echo '=== PAM-only security update simulation ==='
for pkg in libpam0g libpam-modules libpam-modules-bin libpam-runtime; do
    dpkg-query -W -f='${binary:Package} installed=${Version}\n' "$pkg"
done
plan=$(apt-get -s -o Debug::NoLocking=1 --only-upgrade --no-remove install libpam0g=1.4.0-11ubuntu2.8 libpam-modules=1.4.0-11ubuntu2.8 libpam-modules-bin=1.4.0-11ubuntu2.8 libpam-runtime=1.4.0-11ubuntu2.8 2>&1)
rc=$?
printf 'PAM simulation exit: %s\n' "$rc"
awk '/^(Inst|Conf|Remv|Purg) /{print}' <<<"$plan"
echo '=== Numeric scoring totals ==='
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
echo 'No files, packages, services or scoring resources changed.'
