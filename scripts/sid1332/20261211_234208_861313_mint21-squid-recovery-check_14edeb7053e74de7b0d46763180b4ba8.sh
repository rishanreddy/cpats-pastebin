#!/usr/bin/env bash
# READ ONLY: inspect our own service-change logs and current service health.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
echo '=== Squid current state ==='
systemctl show squid.service -p LoadState -p ActiveState -p SubState -p UnitFileState -p Result -p ExecMainStatus -p FragmentPath
listeners=$(ss -H -lnt 'sport = :3128')
[[ -z $listeners ]] && echo 'TCP 3128 listener absent.' || echo 'TCP 3128 listener present.'
echo '=== Our saved systemctl command output ==='
newest=''
for dir in /root/mint21-squid-service.*; do
    [[ -d $dir ]] || continue
    [[ -n $newest && ! $dir -nt $newest ]] || newest=$dir
done
if [[ -n $newest ]]; then
    for name in enabled.before active.before change.log rollback.log; do
        [[ -f $newest/$name ]] || continue
        printf '\n%s\n' "$name"
        # These files contain only states and output from our systemctl commands, not daemon logs.
        sed -n '1,40l' "$newest/$name"
    done
else echo 'No saved change directory found.'; fi
echo '=== Critical service health ==='
for unit in apache2.service lightdm.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s %s\n' "$unit" "$state"
done
for path in / /docs/; do
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w "Wiki $path HTTP %{http_code}\n" "http://wiki.arcfoundry.local$path"
done
