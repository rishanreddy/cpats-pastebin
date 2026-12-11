#!/usr/bin/env bash
# Arc Foundry Mint 21. Reset hhogan's password on the local console.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
{ exec 3<>/dev/tty; } 2>/dev/null || fail 'A local interactive VM terminal is required.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
getent -s files passwd hhogan >/dev/null && [[ $(id -u hhogan) != 0 ]] &&
    sudo -l -U hhogan -u root -- /usr/bin/id >/dev/null 2>&1 ||
    fail 'The authorized hhogan administrator account could not be verified.'
[[ -f /etc/shadow && ! -L /etc/shadow ]] || fail 'Expected a regular shadow database.'
last_change() {
    awk -F: '$1=="hhogan" {print $3; n++} END {exit n!=1}' /etc/shadow
}
old_day=$(last_change) || fail 'Could not verify the hhogan password entry.'
if [[ $old_day == 0 ]]; then
    echo 'OK      hhogan already has a password change due at next login. Existing password left for local review.'
    exit 0
fi
backup=$(mktemp -d /root/mint21-hhogan.XXXXXXXX) || exit 2
awk -F: '$1=="hhogan" {print; n++} END {exit n!=1}' /etc/shadow >"$backup/hhogan.shadow" ||
    fail 'Could not save the original hhogan account entry.'
printf 'Type a new strong temporary password for hhogan when prompted. Input is hidden.\n' >&3
# Keep the entire password conversation on the controlling console.
passwd hhogan <&3 >&3 2>&3 || fail 'Password reset did not complete.'
if ! chage -d 0 hhogan >"$backup/expiry.log" 2>&1 || [[ $(last_change) != 0 ]]; then
    fail 'Password reset completed, but next-login expiry could not be verified. Use chage -d 0 hhogan locally.'
fi
sudo -l -U hhogan -u root -- /usr/bin/id >/dev/null 2>&1 ||
    fail 'Password reset completed, but existing sudo authorization needs review.'
printf 'OK      hhogan password reset locally. Must change at next login. Private recovery record: %s/hhogan.shadow\n' "$backup"
