#!/usr/bin/env bash
# Remove a legacy admin-group grant or a standalone direct grant on Arc Foundry.
set -Eeuo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }

(( EUID == 0 )) || fail 'Run as root.'
grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Expected Mint 21.x.'
exec 9>/run/mint21-account-privileges.lock
flock -n 9 || fail 'Another account repair is in progress.'
groups=$(id -nG rlebeau 2>/dev/null) || fail 'Expected local user rlebeau.'
[[ " $groups " != *' sudo '* ]] || fail 'Apply the sudo-group fix first.'
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
systemctl is-active --quiet apache2.service || fail 'Required Apache is inactive.'
if ! sudo -l -U rlebeau >/dev/null 2>&1; then
    visudo -c >/dev/null 2>&1 || fail 'Current sudoers policy does not validate.'
    echo 'No active sudo grant for rlebeau was listed.'
    exit 0
fi

policy=$(visudo -c 2>&1) || fail 'Current sudoers policy does not validate.'
for admin in "${admins[@]}"; do
    sudo -l -U "$admin" >/dev/null 2>&1 || fail 'An authorized admin is missing working sudo policy.'
done
# Require rlebeau to be the sole principal on one logical line. The leading
# uppercase host pattern avoids matching aliases, multi-user rules, or Defaults.
rule='^[[:blank:]]*rlebeau[[:blank:]]+ALL[[:blank:]]*=[[:blank:]]*[^[:blank:]].*$'
target=''
legacy_admin=0
while IFS= read -r diagnostic; do
    [[ $diagnostic == *': parsed OK' ]] || continue
    file=${diagnostic%': parsed OK'}
    [[ $file == /etc/sudoers || $file =~ ^/etc/sudoers[.]d/[a-zA-Z0-9_-]+$ ]] || continue
    [[ -f $file && ! -L $file ]] || continue
    if grep -Eq '^[[:blank:]]*%admin[[:blank:]]+ALL[[:blank:]]*=' "$file"; then legacy_admin=1; fi
    hits=$(grep -Ec "$rule" "$file" || :)
    [[ $hits == 0 ]] && continue
    [[ $hits == 1 && -z $target ]] || fail 'Multiple explicit grants need local review.'
    target=$file
done <<<"$policy"
if (( legacy_admin )) && awk -F: '$1=="admin" && index("," $4 ",", ",rlebeau,") {found=1} END{exit !found}' /etc/group; then
    group_backup=$(mktemp -d /root/mint21-admin-group.XXXXXXXX)
    cp -a /etc/group /etc/gshadow "$group_backup/"
    printf 'Private group backup: %s\n' "$group_backup"
    gpasswd -d rlebeau admin >"$group_backup/gpasswd.log" 2>&1 ||
        fail 'Could not remove the admin-group grant. See the private log.'
    if ! sudo -l -U rlebeau >/dev/null 2>&1; then
        for admin in "${admins[@]}"; do
            sudo -l -U "$admin" >/dev/null 2>&1 || fail 'Authorized admin sudo verification failed.'
        done
        echo 'Removed rlebeau from the admin group and verified no sudo grant remains.'
        echo 'Undo the group change with sudo gpasswd -a rlebeau admin if needed.'
        exit 0
    fi
    echo 'Removed rlebeau from the admin group. Another grant remains.'
fi
if [[ -z $target ]]; then
    if [[ -t 0 || -w /dev/tty ]]; then
        sudo -l -U rlebeau 2>/dev/null >/dev/tty || :
    fi
    fail 'Effective grant is indirect or uses a different host specification. Review the local terminal.'
fi

backup=$(mktemp -d /root/mint21-sudoers-rlebeau.XXXXXXXX)
cp -a "$target" "$backup/original"
printf '%s\n' "$target" > "$backup/policy-path"
RULE="$rule" awk '
    $0 ~ ENVIRON["RULE"] {
        if (previous ~ /\\[[:blank:]]*$/ || $0 ~ /\\[[:blank:]]*$/) exit 1
        print "# Disabled unauthorized rlebeau sudo grant: " $0
        changed++
        previous=$0
        next
    }
    {print; previous=$0}
    END {if (changed != 1) exit 1}
' "$backup/original" > "$backup/revised" || fail 'The apparent grant is not a standalone line.'
printf 'Private sudoers backup: %s\n' "$backup"
cat > "$backup/editor" <<'EDITOR_SCRIPT'
#!/usr/bin/env bash
set -eu
dir=${0%/*}
cmp -s "$1" "$dir/original"
cat "$dir/revised" > "$1"
EDITOR_SCRIPT
chmod 700 "$backup/editor"
SUDO_EDITOR="$backup/editor" VISUAL="$backup/editor" EDITOR="$backup/editor" \
    timeout 15s visudo -f "$target" </dev/null >"$backup/visudo.log" 2>&1 ||
    fail 'visudo failed to apply the edit. See its private log.'
cmp -s "$target" "$backup/revised" || fail 'visudo did not install the expected edit.'
visudo -c >/dev/null 2>&1 || fail 'Full policy validation failed. Restore the single edited rule with visudo from the private backup.'
for admin in "${admins[@]}"; do
    sudo -l -U "$admin" >/dev/null 2>&1 ||
        fail 'Admin sudo validation failed. Restore the single edited rule with visudo from the private backup.'
done
sudo -l -U rlebeau >/dev/null 2>&1 &&
    fail 'An additional grant remains. Inspect sudo -l -U rlebeau locally.'
echo 'Confirmed rlebeau has no listed sudo privileges and authorized administrators have effective sudo privileges.'
