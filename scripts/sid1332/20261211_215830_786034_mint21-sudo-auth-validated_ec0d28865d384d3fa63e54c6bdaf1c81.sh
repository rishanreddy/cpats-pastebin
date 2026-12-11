#!/usr/bin/env bash
# Arc Foundry Mint 21. Restore password authentication for administrative sudo.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
policy=$(visudo -c 2>&1) || fail 'Existing sudoers validation failed.'
for admin in "${admins[@]}"; do
    sudo -l -U "$admin" -u root -- /usr/bin/id >/dev/null 2>&1 ||
        fail 'An authorized admin currently lacks expected sudo permissions.'
    [[ $(passwd -S "$admin" 2>/dev/null | awk '{print $2}') == P ]] ||
        fail 'An authorized administrator needs password review first.'
done
probe() {
    runuser -u pparker -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
        /usr/bin/sudo -k -n /usr/bin/true </dev/null 2>&1
}
if ! before=$(probe); then
    if [[ $before == *'a password is required'* ]]; then
        echo 'OK      A password is already required for the pparker administrative probe.'
        exit 0
    fi
    fail 'The sudo probe failed for a reason other than requiring a password.'
fi
effective=$(sudo -l -U pparker 2>/dev/null) || fail 'Could not read effective sudo rules.'
grep -Fq '!authenticate' <<<"$effective" || fail 'No matching authenticate override was found.'
rule='^[[:blank:]]*Defaults([:>@](pparker|%sudo|%admin))?[[:blank:]]+!authenticate[[:blank:]]*(#.*)?$'
target=''
while IFS= read -r line; do
    [[ $line == *': parsed OK' ]] || continue
    file=${line%': parsed OK'}
    [[ $file == /etc/sudoers || $file =~ ^/etc/sudoers[.]d/[a-zA-Z0-9_-]+$ ]] || continue
    [[ -f $file && ! -L $file ]] || continue
    count=$(grep -Ec "$rule" "$file" || :)
    [[ $count == 0 ]] && continue
    [[ $count == 1 && -z $target ]] || fail 'Multiple standalone overrides need local review.'
    target=$file
done <<<"$policy"
[[ -n $target ]] || fail 'No unique standalone override was found. Review the exact Defaults line locally.'

backup=$(mktemp -d /root/mint21-sudo-auth.XXXXXXXX) || exit 2
cp -a "$target" "$backup/before" || fail 'Could not back up the sudoers file.'
printf '%s\n' "$target" >"$backup/policy-path"
printf 'Private sudoers backup: %s\n' "$backup"
RULE="$rule" awk '
    $0 ~ ENVIRON["RULE"] {
        if (previous ~ /\\[[:blank:]]*$/ || $0 ~ /\\[[:blank:]]*$/) exit 1
        sub(/!authenticate/, "authenticate")
        changed++
    }
    {print; previous=$0}
    END {if (changed!=1) exit 1}
' "$backup/before" >"$backup/after" || fail 'Override is not a standalone policy line.'
stage=$(mktemp "${target%/*}/.mint21-sudoers.XXXXXXXX") || exit 2
trap '[[ ! -f $stage ]] || rm -f -- "$stage"' EXIT
cp -a "$target" "$stage" && cat "$backup/after" >"$stage" ||
    fail 'Could not prepare the staged sudoers file.'
visudo -c -f "$stage" >"$backup/visudo.log" 2>&1 ||
    fail 'The candidate did not pass visudo before installation.'
cmp -s "$target" "$backup/before" || fail 'Sudoers changed during preflight.'
mv -fT "$stage" "$target" || fail 'Could not install the validated sudoers file.'
verified() {
    local result admin
    visudo -c >/dev/null 2>&1 || return 1
    for admin in "${admins[@]}"; do
        sudo -l -U "$admin" -u root -- /usr/bin/id >/dev/null 2>&1 || return 1
    done
    if result=$(probe); then return 1; fi
    [[ $result == *'a password is required'* ]]
}
if cmp -s "$target" "$backup/after" && verified; then
    echo 'OK      Ordinary pparker sudo now requires a password. All seven authorized admins retain sudo permissions.'
    exit 0
fi
if cmp -s "$target" "$backup/after"; then
    result=$(probe) && echo 'REVIEW  The probe still matched a passwordless rule.'
    if ! visudo -c >>"$backup/visudo.log" 2>&1; then echo 'REVIEW  Full sudoers validation failed.'; fi
    cp -a "$backup/before" "$stage" && mv -fT "$stage" "$target" ||
        fail 'Verification failed and rollback needs local attention.'
fi
cmp -s "$target" "$backup/before" || fail 'Sudoers has unexpected changes. See the private backup.'
fail 'Could not verify the password requirement. The original sudoers policy is in place.'
