#!/usr/bin/env bash
# Approved scope: primary MATE session screen lock, idle activation and at-most-five-minute timeout.
set -euo pipefail
export LC_ALL=C
umask 077
(( EUID == 0 )) || exit 2
user=pparker
uid=$(id -u "$user")
bus=unix:path=/run/user/$uid/bus
[[ -S /run/user/$uid/bus ]] || { echo 'Primary desktop bus unavailable; no change.'; exit 2; }
ps -u "$uid" -o comm= | grep -qx mate-session || { echo 'MATE session unavailable; no change.'; exit 2; }
as_user() { runuser -u "$user" -- env DBUS_SESSION_BUS_ADDRESS="$bus" XDG_RUNTIME_DIR="/run/user/$uid" DISPLAY=:0 "$@"; }
schemas=(org.mate.screensaver org.mate.screensaver org.mate.session org.mate.screensaver)
keys=(lock-enabled idle-activation-enabled idle-delay lock-delay)
paths=(/org/mate/screensaver/lock-enabled /org/mate/screensaver/idle-activation-enabled /org/mate/desktop/session/idle-delay /org/mate/screensaver/lock-delay)
values=(true true 5 0)
for tool in gsettings dconf mate-screensaver-command; do command -v "$tool" >/dev/null || exit 2; done
for i in 0 1 2 3; do
    [[ $(as_user gsettings writable "${schemas[i]}" "${keys[i]}") == true ]] || { echo 'Desktop policy is not writable; no change.'; exit 2; }
done
current_delay=$(as_user gsettings get org.mate.session idle-delay)
[[ $current_delay =~ ^[0-9]+$ ]] || exit 2
if (( current_delay>0 && current_delay<5 )); then values[2]=$current_delay; fi
# Confirm the user can unlock before enabling automatic locking. Authentication stays on the VM tty.
echo 'LOCAL Verify the primary login password in the VM terminal. Cancel if you do not know it.' >/dev/tty
if ! runuser -u "$user" -- env -u SUDO_UID -u SUDO_USER -u SUDO_GID \
    SUDO_PROMPT='Confirm pparker login password privately: ' /usr/bin/sudo -k -v \
    </dev/tty >/dev/tty 2>/dev/tty; then
    echo 'Primary-account authentication not verified; desktop settings unchanged.'
    exit 2
fi
echo 'Primary-account password authentication verified privately.'
backup=$(mktemp -d /root/mint21-mate-lock.XXXXXXXX)
for i in 0 1 2 3; do
    as_user dconf read "${paths[i]}" >"$backup/$i.raw"
    as_user gsettings get "${schemas[i]}" "${keys[i]}" >"$backup/$i.effective"
done
started=no
rollback() {
    local rc=$? i prior
    trap - ERR
    set +e
    for i in 0 1 2 3; do
        prior=$(<"$backup/$i.raw")
        if [[ -n $prior ]]; then as_user dconf write "${paths[i]}" "$prior" >>"$backup/rollback.log" 2>&1
        else as_user dconf reset "${paths[i]}" >>"$backup/rollback.log" 2>&1; fi
    done
    [[ $started != yes ]] || as_user mate-screensaver-command --exit >>"$backup/rollback.log" 2>&1
    echo 'Screen-lock verification failed; prior settings restoration attempted.'
    exit "$rc"
}
trap rollback ERR
# Set the timeout and lock requirement before enabling idle activation.
as_user gsettings set org.mate.session idle-delay "${values[2]}" >"$backup/change.log" 2>&1
as_user gsettings set org.mate.screensaver lock-enabled true >>"$backup/change.log" 2>&1
as_user gsettings set org.mate.screensaver lock-delay 0 >>"$backup/change.log" 2>&1
as_user gsettings set org.mate.screensaver idle-activation-enabled true >>"$backup/change.log" 2>&1
ready=no
for attempt in 1 2 3 4 5; do
    if as_user mate-screensaver-command --query >"$backup/query.log" 2>&1; then ready=yes; break; fi
    sleep 1
done
if [[ $ready == no ]]; then
    [[ -x /usr/bin/mate-screensaver ]]
    [[ $(dpkg-query -S /usr/bin/mate-screensaver) == 'mate-screensaver: /usr/bin/mate-screensaver' ]]
    as_user /usr/bin/mate-screensaver >"$backup/daemon.log" 2>&1
    started=yes
fi
as_user mate-screensaver-command --query >"$backup/query.log" 2>&1
as_user mate-screensaver-command --poke >>"$backup/query.log" 2>&1
for i in 0 1 2 3; do [[ $(as_user gsettings get "${schemas[i]}" "${keys[i]}") == "${values[i]}" ]]; done
[[ $(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' http://wiki.arcfoundry.local/) == 200 ]]
trap - ERR
printf 'OK MATE lock enabled; idle activation enabled; idle timeout=%s minutes for primary account.\n' "${values[2]}"
echo 'OK Screensaver daemon responds; wiki HTTP 200. No immediate lock command was sent.'
printf 'Root-only prior dconf values and recovery logs: %s\n' "$backup"
