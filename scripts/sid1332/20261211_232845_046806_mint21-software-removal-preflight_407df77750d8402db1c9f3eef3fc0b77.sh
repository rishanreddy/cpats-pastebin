#!/usr/bin/env bash
# READ ONLY: removal simulations and local-only scenario excerpts. No package changes.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Candidate removal plans ==='
for pkg in transmission-gtk hexchat telnet netcat-openbsd tcpdump gamemode-daemon; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) == installed ]] || continue
    printf '\nPackage %s\n' "$pkg"
    dpkg-query -W -f='Installed version: ${Version}\n' "$pkg"
    plan=$(apt-get -s -o Debug::NoLocking=1 remove "$pkg" 2>&1)
    rc=$?
    printf 'Simulation exit: %s\n' "$rc"
    awk '/^(Remv|Inst|Conf) /{print}' <<<"$plan"
    if (( rc != 0 )); then echo 'Simulation failed; review locally.'; printf '%s\n' "$plan" | sed -n '1,50l' >&3; fi
    version=$(dpkg-query -W -f='${Version}' "$pkg")
    if apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= show "$pkg=$version" 2>/dev/null | grep -q '^Filename: '; then
        echo 'Installed version has an indexed archive filename.'
    else echo 'Installed version has no indexed archive filename; recovery package must be checked.'; fi
done
echo '=== Scenario text review on VM only ==='
readmes=0
for item in /opt/CyberPatriot/README* /opt/CyberPatriot/readme* /home/pparker/Desktop/README* /home/pparker/Desktop/readme*; do
    [[ -f $item && ${item##*.} != desktop ]] || continue
    ((readmes+=1))
    printf '\nScenario candidate %q\n' "$item" >&3
    grep -Ei 'torrent|peer.to.peer|prohibit|unauthori[sz]ed|hacking|polling|transmission|hexchat|telnet|netcat|tcpdump|required|critical' "$item" | cut -c 1-800 | sed -n '1,45l' >&3
done
printf 'Scenario text candidates examined locally: %s\n' "$readmes"
echo '=== Autostart safety: no changes ==='
echo 'CyberPatriot SetUniqueIdAuto launcher remains enabled.'
echo 'Preflight complete. No software removed.'
