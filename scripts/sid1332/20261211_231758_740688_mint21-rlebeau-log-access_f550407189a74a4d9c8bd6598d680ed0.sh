#!/usr/bin/env bash
# Approved scope: remove rlebeau's supplementary adm membership only.
set -euo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
user=rlebeau
gid=$(getent group adm | cut -d: -f3)
[[ $gid == 4 ]] || { echo 'Unexpected adm group; leaving pending.'; exit 2; }
[[ $(id -g "$user") != "$gid" ]] || { echo 'adm is primary group; leaving pending.'; exit 2; }
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
for admin in "${admins[@]}"; do
    id -nG "$admin" | tr ' ' '\n' | grep -qx sudo || { echo 'Admin preflight failed.'; exit 2; }
done
wiki() {
    [[ $(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w '%{http_code}' http://wiki.arcfoundry.local/) == 200 ]]
}
wiki || { echo 'Wiki preflight failed.'; exit 2; }
if ! id -G "$user" | tr ' ' '\n' | grep -qx "$gid"; then
    echo 'Already absent from adm.'; exit 0
fi
umask 077
backup=$(mktemp -d /root/afa-adm-recovery.XXXXXXXX)
chmod 700 "$backup"
cp -a /etc/group /etc/gshadow "$backup/"
chmod 600 "$backup/group" "$backup/gshadow"
changed=no
rollback() {
    rc=$?
    if [[ $changed == yes ]]; then
        gpasswd -a "$user" adm >/dev/null || echo 'Rollback needs local administrator review.'
    fi
    echo 'Verification failed; prior membership restored when possible.'
    exit "$rc"
}
trap rollback ERR
gpasswd -d "$user" adm >/dev/null
changed=yes
if id -G "$user" | tr ' ' '\n' | grep -qx "$gid"; then false; fi
for admin in "${admins[@]}"; do
    id -nG "$admin" | tr ' ' '\n' | grep -qx sudo
done
wiki
trap - ERR
echo 'rlebeau supplementary adm membership removed.'
echo 'All seven authorized administrators retain sudo membership; wiki HTTP 200.'
echo 'Existing rlebeau sessions retain old groups until logout; no sessions terminated.'
echo 'Undo as root: gpasswd -a rlebeau adm'
echo 'Root-only recovery records saved under /root/afa-adm-recovery.*.'
