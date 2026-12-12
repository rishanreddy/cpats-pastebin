#!/usr/bin/env bash
# READ ONLY: package versions and selected diagnostics from our own update logs; no PAM contents.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Current PAM package versions ==='
dpkg-query -W -f='${binary:Package} ${Version} ${db:Status-Status}\n' libpam0g libpam-modules libpam-modules-bin libpam-runtime
newest=''
for dir in /root/mint21-pam-security.*; do
    [[ -d $dir ]] || continue
    [[ -n $newest && ! $dir -nt $newest ]] || newest=$dir
done
if [[ -n $newest ]]; then
    for name in plan download-old.log download-new.log final-plan install.log rollback.log; do
        [[ -f $newest/$name ]] || continue
        printf '\n=== %s ===\n' "$name"
        stat -c 'Log bytes=%s' "$newest/$name"
        awk '
            /^(E:|W:|dpkg:|Err:)/ || /unmet dependencies|held broken|not authenticated|downgrad|held packages/ {
                if(index($0,"://")==0)print;else print "A diagnostic contains a repository URL; full line remains on VM console."
            }
        ' "$newest/$name" | sed -n '1,30l'
        printf '\nPrivate log %s\n' "$name" >&3
        tail -n 25 "$newest/$name" | sed -n '1,25l' >&3
    done
    same=yes
    while IFS= read -r -d '' original; do
        relative=${original#"$newest/pam.d/"}
        cmp -s "$original" "/etc/pam.d/$relative" || same=no
    done < <(find "$newest/pam.d" -type f -print0)
    printf '\nSaved PAM policy files unchanged: %s\n' "$same"
fi
if [[ -z $(dpkg --audit 2>/dev/null) ]]; then echo 'Package database audit clean.'; else echo 'REVIEW Package database inconsistent.'; fi
echo '=== Required service health ==='
for unit in apache2.service lightdm.service polkit.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s active=%s\n' "$unit" "$state"
done
visudo -c >/dev/null 2>&1 && echo 'Sudoers syntax validates.'
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo 'No package or configuration changed by this diagnostic.'
