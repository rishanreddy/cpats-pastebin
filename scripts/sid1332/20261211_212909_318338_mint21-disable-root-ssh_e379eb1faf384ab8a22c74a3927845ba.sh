#!/usr/bin/env bash
# Arc Foundry Mint 21. Set the global sshd PermitRootLogin policy to no.
set -Eeuo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }

(( EUID == 0 )) || fail 'Run with sudo from the VM console.'
grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Expected Linux Mint 21.x.'
exec 9>/run/mint21-root-ssh.lock
flock -n 9 || fail 'Another SSH policy repair is running.'
config=/etc/ssh/sshd_config
sshd=/usr/sbin/sshd
[[ -x $sshd && -f $config && ! -L $config ]] || fail 'Expected the installed sshd and regular sshd_config.'
systemctl is-active --quiet ssh.service || fail 'SSH service is inactive.'
[[ -z $(systemctl show -p DropInPaths --value ssh.service) ]] ||
    fail 'SSH service overrides need local review.'
launch=$(systemctl show -p ExecStart --value ssh.service)
[[ $launch == *'argv[]=/usr/sbin/sshd -D $SSHD_OPTS ;'* || $launch == *'argv[]=/usr/sbin/sshd -D ;'* ]] ||
    fail 'Custom SSH service command needs local review.'
if [[ -f /etc/default/ssh ]]; then
    awk '
        /^[[:space:]]*(#|$)/ {next}
        /^[[:space:]]*SSHD_OPTS[[:space:]]*=[[:space:]]*(""|\047\047)?[[:space:]]*$/ {next}
        {unexpected=1}
        END {exit unexpected}
    ' /etc/default/ssh || fail 'Custom SSH startup options need local review.'
fi

# Require the standard include layout so every potentially active Match
# directive is accounted for. A conditional override needs separate review.
awk '
    {sub(/#.*/, ""); gsub(/=/, " ")}
    tolower($1) == "match" {bad=1}
    tolower($1) == "include" && (NF != 2 || $2 != "/etc/ssh/sshd_config.d/*.conf") {bad=1}
    END {exit bad}
' "$config" || fail 'Custom includes or Match sections need local review.'
for fragment in /etc/ssh/sshd_config.d/*.conf; do
    [[ -f $fragment && ! -L $fragment ]] || fail 'Unexpected SSH drop-in file type.'
    awk '{gsub(/=/, " ")} tolower($1) ~ /^(match|include)$/ {bad=1} END {exit bad}' "$fragment" ||
        fail 'Nested SSH includes or Match sections need local review.'
done

effective() { "$sshd" -T -f "$1" 2>/dev/null; }
root_is_disabled() { grep -Fxq 'permitrootlogin no' <<<"$1"; }
before=$(effective "$config") || fail 'Current SSH configuration does not validate.'
if root_is_disabled "$before"; then
    echo 'Configured SSH policy already prohibits root login.'
    exit 0
fi
backup=$(mktemp -d /root/mint21-root-ssh.XXXXXXXX)
cp -a -- "$config" "$backup/sshd_config"
printf 'Private backup: %s/sshd_config\n' "$backup"
stage=$(mktemp /etc/ssh/.mint21-root-ssh.XXXXXXXX)
trap '[[ ! -f $stage ]] || rm -f -- "$stage"' EXIT
cp -a -- "$backup/sshd_config" "$stage"
{
    printf 'PermitRootLogin no\n'
    cat "$backup/sshd_config"
} >"$stage"
"$sshd" -t -f "$stage" >"$backup/validate.log" 2>&1 || fail 'Staged SSH configuration failed validation.'
after=$(effective "$stage") || fail 'Could not read staged SSH policy.'
root_is_disabled "$after" || fail 'The staged policy does not prohibit root login.'
normalize() { awk '$1 != "permitrootlogin"' <<<"$1"; }
[[ $(normalize "$before") == "$(normalize "$after")" ]] ||
    fail 'Another effective SSH setting was changed.'
cmp -s "$config" "$backup/sshd_config" || fail 'SSH configuration changed during preflight.'
cp -a -- "$stage" "$backup/installed"
mv -fT -- "$stage" "$config"

if systemctl reload ssh.service >"$backup/reload.log" 2>&1 &&
    systemctl is-active --quiet ssh.service &&
    current=$(effective "$config") &&
    [[ $current == "$after" ]]; then
    echo 'Verified ssh.service is active after reload and PermitRootLogin is no.'
    exit 0
fi
cmp -s "$config" "$backup/installed" ||
    fail 'SSH configuration changed during reload. Review privately before restoring the backup.'
cp -a -- "$backup/sshd_config" "$stage"
mv -fT -- "$stage" "$config"
"$sshd" -t -f "$config" >>"$backup/reload.log" 2>&1 &&
    systemctl reload-or-restart ssh.service >>"$backup/reload.log" 2>&1 ||
    fail 'Restored the original file. Service recovery needs local review.'
fail 'Reload or verification failed. Restored the original SSH policy.'
