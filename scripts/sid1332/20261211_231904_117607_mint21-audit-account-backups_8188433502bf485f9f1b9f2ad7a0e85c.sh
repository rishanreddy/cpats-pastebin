#!/usr/bin/env bash
# READ ONLY: account backup metadata, never account-file contents or hashes.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
shopt -s nullglob
echo '=== Verify approved group change ==='
if id -nG rlebeau | tr ' ' '\n' | grep -qx adm; then
    echo 'rlebeau still has adm membership.'
else
    echo 'rlebeau is absent from adm.'
fi
echo '=== Account backup protection ==='
for item in /etc/shadow- /etc/gshadow- /etc/passwd- /etc/group- /etc/security/opasswd \
    /var/backups/shadow* /var/backups/gshadow* /var/backups/passwd* /var/backups/group*; do
    [[ -f $item && ! -L $item ]] || continue
    # Restrict the published path to conventional account-backup names.
    [[ $item =~ ^/[a-zA-Z0-9_./+-]+$ ]] || continue
    stat -Lc '%n owner=%U:%G mode=%a' "$item"
done
echo '=== Recovery directory protection ==='
count=0; exposed=0
for item in /root/afa-*; do
    [[ -d $item ]] || continue
    ((count+=1))
    mode=$(stat -Lc '%a' "$item")
    if (( 8#$mode & 0077 )); then ((exposed+=1)); fi
done
printf 'Recovery directories checked: %s; group/other access: %s\n' "$count" "$exposed"
echo '=== Root home traversal protection ==='
stat -Lc '%n owner=%U:%G mode=%a' /root
echo '=== Wiki availability ==='
curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
