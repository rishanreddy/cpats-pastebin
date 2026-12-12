#!/usr/bin/env bash
# READ ONLY: classify apt lock holder without exposing arguments, and query desktop locking settings.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
echo '=== Package-lock activity classification ==='
pids=$(fuser /var/lib/dpkg/lock-frontend 2>/dev/null) || pids=''
for pid in $pids; do
    [[ $pid =~ ^[0-9]+$ && -r /proc/$pid/cmdline ]] || continue
    ps -p "$pid" -o pid=,ppid=,etime=,comm=
    args=(); mapfile -d '' -t args <"/proc/$pid/cmdline"
    for arg in "${args[@]}"; do
        case "$arg" in install|upgrade|dist-upgrade|full-upgrade|--download-only|--no-download|--only-upgrade)
            printf 'Recognized apt operation/flag: %s\n' "$arg";;
            libpam0g=*|libpam-modules=*|libpam-modules-bin=*|libpam-runtime=*) echo 'PAM package target present.';;
        esac
    done
    output=$(readlink "/proc/$pid/fd/1" 2>/dev/null) || output=''
    case "$output" in
        /root/mint21-pam-security.*/download-new.log) echo 'Lock holder writes to a PAM batch download log.';;
        /root/mint21-pam-security.*/install.log) echo 'Lock holder writes to a PAM batch install log.';;
        /dev/pts/*) echo 'Lock holder writes to an interactive VM terminal.';;
        *) echo 'Lock holder output is not one of our recognized PAM log paths.';;
    esac
    echo 'Immediate child process names:'
    ps --ppid "$pid" -o pid=,ppid=,etime=,comm=
done
echo '=== Active desktop session process names ==='
ps -eo comm= | awk '$1~/^(cinnamon|cinnamon-session|mate-session|xfce4-session|gnome-shell)$/ {print}' | sort -u
echo '=== Desktop locking settings for primary account ==='
uid=$(id -u pparker)
if command -v gsettings >/dev/null; then
    schemas=$(runuser -u pparker -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" gsettings list-schemas 2>/dev/null)
    for pair in \
        org.cinnamon.desktop.screensaver:lock-enabled \
        org.cinnamon.desktop.screensaver:idle-activation-enabled \
        org.cinnamon.desktop.session:idle-delay \
        org.cinnamon.desktop.lockdown:disable-lock-screen \
        org.mate.screensaver:lock-enabled \
        org.mate.screensaver:idle-activation-enabled \
        org.mate.session:idle-delay \
        org.mate.lockdown:disable-lock-screen \
        org.gnome.desktop.screensaver:lock-enabled \
        org.gnome.desktop.session:idle-delay \
        org.gnome.desktop.lockdown:disable-lock-screen; do
        schema=${pair%:*}; key=${pair#*:}
        grep -Fxq "$schema" <<<"$schemas" || continue
        value=$(runuser -u pparker -- env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" gsettings get "$schema" "$key" 2>/dev/null) || continue
        [[ $value =~ ^(true|false|[0-9]+|uint32[[:space:]][0-9]+)$ ]] && printf '%s %s=%s\n' "$schema" "$key" "$value"
    done
fi
echo '=== Current PAM versions ==='
dpkg-query -W -f='${binary:Package} ${Version}\n' libpam0g libpam-modules libpam-modules-bin libpam-runtime
echo 'No processes stopped or desktop settings changed.'
