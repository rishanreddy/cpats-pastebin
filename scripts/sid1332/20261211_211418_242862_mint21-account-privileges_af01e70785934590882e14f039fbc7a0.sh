#!/usr/bin/env bash
# Mint 21 Arc Foundry. Quarantine one unauthorized UID 0 identity and
# remove the listed regular user rlebeau from the local sudo group.
set -Eeuo pipefail
export LC_ALL=C
umask 077

admins='pparker tstark ppotts hhogan nfury cxavier rrichards'
staff='bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang'
authorized="root $admins $staff"

fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
has_sudo() {
    local groups
    groups=$(id -nG "$1" 2>/dev/null) || return 2
    [[ " $groups " == *' sudo '* ]]
}
check_authorized() {
    local name
    for name in $authorized; do
        getent -s files passwd "$name" >/dev/null || fail "Expected local account missing: $name"
    done
    [[ $(id -u root) == 0 ]] || fail 'Root UID is unexpected.'
    for name in $admins; do
        has_sudo "$name" || fail "Expected admin sudo membership missing: $name"
        sudo -l -U "$name" >/dev/null 2>&1 || fail "Effective sudo check failed for admin: $name"
    done
    visudo -c >/dev/null 2>&1 || fail 'Sudoers validation failed.'
}
check_services() {
    systemctl is-active --quiet apache2.service || fail 'Required Apache is inactive.'
    systemctl is-active --quiet lightdm.service || fail 'Required LightDM is inactive.'
}
extra_uid_zero() { awk -F: '$3 == "0" && $1 != "root" {print $1}' /etc/passwd; }
local_sudo_member() {
    awk -F: '$1=="sudo" && index("," $4 ",", ",rlebeau,"){found=1} END{exit !found}' /etc/group
}

(( EUID == 0 )) || fail 'Start the runner with sudo.'
grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Expected Mint 21.x.'
for tool in awk cmp cp flock getent gpasswd id mktemp sudo systemctl vipw visudo; do
    command -v "$tool" >/dev/null || fail "Required tool unavailable: $tool"
done
exec 9>/run/mint21-account-privileges.lock
flock -n 9 || fail 'Another account repair is in progress.'
for file in /etc/passwd /etc/group /etc/gshadow; do
    [[ -f $file && ! -L $file ]] || fail "Unexpected account database: $file"
done
check_authorized
check_services
staff_uid=$(id -u rlebeau)
(( staff_uid > 0 )) || fail 'rlebeau unexpectedly has UID 0. Review in person.'

alias_name=$(extra_uid_zero)
if [[ -n $alias_name ]]; then
    [[ $alias_name =~ ^[a-zA-Z_][a-zA-Z0-9_.-]*$ ]] ||
        fail 'Expected a single extra UID 0 identity with a standard login name.'
    [[ " $authorized " != *" $alias_name "* ]] ||
        fail 'Extra UID 0 identity is on the authorized list.'
    [[ -x /usr/sbin/nologin ]] || fail '/usr/sbin/nologin is unavailable.'
    quarantine_gid=$(getent -s files group nogroup | awk -F: 'NR==1 {print $3}')
    [[ $quarantine_gid =~ ^[1-9][0-9]*$ ]] || fail 'Expected a local non-root nogroup.'
    # A cron job or a service running as the login needs local review first.
    [[ ! -e /var/spool/cron/crontabs/$alias_name ]] ||
        fail 'The extra UID 0 account has a crontab. Preserve and review it locally.'
    account_reference=$(grep -RIlFw -- "$alias_name" /etc/systemd/system /etc/apache2 /etc/lightdm /etc/cron.d /etc/crontab 2>/dev/null || :)
    [[ -z $account_reference ]] ||
        fail 'A service or scheduled-task configuration references the extra UID 0 login. Review it locally.'
fi

if ! local_sudo_member && [[ -z $alias_name ]]; then
    echo 'There is only one local UID 0 identity and rlebeau is outside the local sudo group.'
    exit 0
fi

backup=$(mktemp -d /root/mint21-account-privileges.XXXXXXXX)
cp -a /etc/passwd /etc/group /etc/gshadow "$backup/"
printf 'Private backups for targeted undo: %s\n' "$backup"

if [[ -n $alias_name ]]; then
    quarantine_uid=60000
    while getent passwd "$quarantine_uid" >/dev/null; do
        (( ++quarantine_uid <= 60100 )) || fail 'No free quarantine UID found.'
    done
    printf '%s\n' "$alias_name" > "$backup/quarantined-login"
    # Verify the database is the preflight copy once vipw holds its lock.
    cmp -s "$backup/passwd" /etc/passwd || fail 'Account database changed during preflight.'
    awk -F: -v OFS=: -v name="$alias_name" -v uid="$quarantine_uid" -v gid="$quarantine_gid" '
        $1==name && $3=="0" {$2="!"; $3=uid; $4=gid; $7="/usr/sbin/nologin"; edited++}
        {print}
        END {if (edited != 1) exit 1}
    ' "$backup/passwd" > "$backup/passwd.quarantined"
    cat > "$backup/install-passwd" <<'EDITOR_SCRIPT'
#!/usr/bin/env bash
set -eu
backup=${0%/*}
cmp -s "$1" "$backup/passwd"
cat "$backup/passwd.quarantined" > "$1"
EDITOR_SCRIPT
    chmod 700 "$backup/install-passwd"
    # Keep all vipw diagnostics on the VM.
    VISUAL="$backup/install-passwd" EDITOR="$backup/install-passwd" \
        vipw </dev/null >"$backup/vipw.log" 2>&1 || fail 'vipw reported failure. See the private log.'
    cmp -s /etc/passwd "$backup/passwd.quarantined" ||
        fail 'Account database differs from the prepared quarantine.'
    [[ -z $(extra_uid_zero) && $(id -u "$alias_name") == "$quarantine_uid" ]] ||
        fail 'UID quarantine validation failed.'
    echo 'Quarantined the unauthorized UID 0 login. Root is the only local UID 0 identity.'
fi

if local_sudo_member; then
    gpasswd -d rlebeau sudo >"$backup/gpasswd.log" 2>&1 ||
        fail 'Could not remove rlebeau from sudo. See the private log.'
    local_sudo_member && fail 'rlebeau still appears in the local sudo group.'
    echo 'Removed rlebeau from the local sudo group.'
fi

check_authorized
check_services
if sudo -l -U rlebeau >/dev/null 2>&1; then
    echo 'REVIEW: rlebeau still has an effective sudo rule. Inspect sudoers locally.'
fi
echo 'Verified authorized admin sudo access and active Apache and LightDM.'
echo 'Undo the group change with sudo gpasswd -a rlebeau sudo if needed.'
echo 'To undo the quarantine, use sudo vipw and restore only the quarantined login record from the private passwd backup.'
