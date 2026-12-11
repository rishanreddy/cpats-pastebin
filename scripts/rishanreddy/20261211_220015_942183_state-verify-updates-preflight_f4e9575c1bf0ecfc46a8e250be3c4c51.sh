#!/usr/bin/env bash
# Read-only: verify automatic security updates and simulate targeted package upgrades.
set -uo pipefail
export LC_ALL=C

printf '===== VERIFY AUTOMATIC SECURITY UPDATES =====\n'
failures=0
if [[ "$(dpkg-query -W -f='${db:Status-Status}' unattended-upgrades 2>/dev/null)" == installed ]]; then
    printf 'Unattended-upgrades is installed.\n'
else
    printf 'FAIL: unattended-upgrades is not installed.\n'
    failures=$((failures + 1))
fi
if apt-config dump | awk '
    /^APT::Periodic::Enable[[:space:]]+"0";/ { disabled=1 }
    /^APT::Periodic::Update-Package-Lists[[:space:]]+"1";/ { lists=1 }
    /^APT::Periodic::Unattended-Upgrade[[:space:]]+"1";/ { upgrade=1 }
    /^Unattended-Upgrade::Automatic-Reboot[[:space:]]+"false";/ { no_reboot=1 }
    /^Unattended-Upgrade::Origins-Pattern::[[:space:]]/ {
        origins++
        if ($0 ~ /"origin=Debian,codename=bookworm-security,label=Debian-Security";$/) correct++
    }
    /^Unattended-Upgrade::Allowed-Origins::[[:space:]]/ { extras++ }
    END { exit !(lists && upgrade && no_reboot && origins==1 && correct==1 && !disabled && !extras) }
'; then
    printf 'Daily index and security-only upgrade settings are effective; automatic reboot is off.\n'
else
    printf 'FAIL: Effective APT settings differ from the approved policy.\n'
    failures=$((failures + 1))
fi
for timer in apt-daily.timer apt-daily-upgrade.timer; do
    if systemctl is-enabled --quiet "$timer" && systemctl is-active --quiet "$timer"; then
        printf '%s is active and enabled.\n' "$timer"
    else
        printf 'FAIL: %s is not active and enabled.\n' "$timer"
        failures=$((failures + 1))
    fi
done
for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
    if ! systemctl is-active --quiet "$service"; then
        printf 'FAIL: %s is not active.\n' "$service"
        failures=$((failures + 1))
    fi
done
printf 'Verification failures: %d\n' "$failures"

for package in sudo openssh-server postfix; do
    printf '\n===== SIMULATE UPGRADE: %s =====\n' "$package"
    if plan=$(timeout 15 apt-get -s -o Debug::NoLocking=1 --no-install-recommends --only-upgrade install "$package" 2>/dev/null); then
        awk '
            /^(Inst|Remv|Purg) [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print $1, $2; count++ }
            END { if (!count) print "No package changes proposed." }
        ' <<< "$plan"
    else
        printf 'Simulation failed.\n'
    fi
done
ps -eo comm= | awk '$1 ~ /^chromium(-browser)?$/ { n++ } END { printf "\nChromium processes: %d\n", n+0 }'
(( failures == 0 ))
