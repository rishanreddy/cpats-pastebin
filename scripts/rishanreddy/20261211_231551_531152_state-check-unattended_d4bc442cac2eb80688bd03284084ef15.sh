#!/usr/bin/env bash
# READ-ONLY. Status of the running unattended-upgrades job.
set -u
export LC_ALL=C
printf 'unattended-upgrades.service: active=%s sub=%s\n' \
    "$(systemctl is-active unattended-upgrades.service)" "$(systemctl show -p SubState --value unattended-upgrades.service)"
printf 'Main PID: %s\n' "$(systemctl show -p MainPID --value unattended-upgrades.service)"
ps -eo pid,etimes,comm | awk '$3 ~ /^(unattended-upgr|apt|dpkg)/ {print "  pid="$1, "running-seconds="$2, "comm="$3}'
printf 'dpkg lock held: '
if fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1; then echo yes; else echo no; fi
printf 'dpkg --audit: '; [ -z "$(dpkg --audit 2>&1)" ] && echo clean || echo 'has pending work'
