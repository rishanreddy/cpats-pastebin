#!/usr/bin/env bash
# READ ONLY: browser extension counts and listener ports. No profile contents published.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Chromium profile extension inventory ==='
profiles=0; manifests=0
for root in /home/*/.config/chromium /home/*/.config/chromium-browser /root/.config/chromium /root/.config/chromium-browser; do
    [[ -d $root ]] || continue
    for profile in "$root/Default" "$root"/Profile\ *; do
        [[ -d $profile ]] || continue
        ((profiles+=1)); count=0
        for manifest in "$profile"/Extensions/*/*/manifest.json; do
            [[ -f $manifest ]] || continue
            ((count+=1)); ((manifests+=1))
            printf '\nExtension manifest %q\n' "$manifest" >&3
            # Values remain local; never execute extension code or display browser preferences.
            grep -E '"(name|version|update_url|permissions|host_permissions)"[[:space:]]*:' "$manifest" | cut -c 1-300 | sed -n '1,12l' >&3
        done
        printf 'Profile %s: extension version manifests=%s\n' "$profiles" "$count"
    done
done
printf 'Profiles examined: %s; total extension version manifests: %s\n' "$profiles" "$manifests"
echo '=== External extension registration metadata ==='
external=0
for manifest in /usr/share/chromium/extensions/*.json /usr/share/chromium-browser/extensions/*.json /etc/chromium/extensions/*.json /etc/chromium-browser/extensions/*.json; do
    [[ -f $manifest ]] || continue
    ((external+=1))
    record=$(dpkg-query -S "$manifest" 2>/dev/null | head -n1) || record=''
    owner=${record%%: /*}; [[ -n $record ]] || owner=unowned
    printf 'External registration %s: package=%s\n' "$external" "$owner"
    printf 'External registration path %q\n' "$manifest" >&3
done
printf 'External registration files: %s\n' "$external"
echo '=== Listening Internet ports, without addresses or process arguments ==='
ss -H -lntu 2>/dev/null | awk '{n=split($5,a,":"); p=a[n]; if(p~/^[0-9]+$/) print $1 " port=" p}' | sort -u
echo '=== Socket activation unit names ==='
systemctl list-sockets --all --no-legend --no-pager 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i~/^[a-zA-Z0-9_.@:-]+\.(socket|service)$/) print $i}' | sort -u
echo '=== Disabled remote access verification ==='
for unit in ssh.service ssh.socket xrdp.service xrdp-sesman.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s active=%s\n' "$unit" "$state"
done
echo 'Audit complete. Browser profile and extension details remain in the VM terminal.'
