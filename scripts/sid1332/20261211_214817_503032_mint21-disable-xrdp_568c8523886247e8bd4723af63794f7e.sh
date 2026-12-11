#!/usr/bin/env bash
# Arc Foundry Mint 21. Disable the unnecessary XRDP listener from the VM console.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
systemctl is-active --quiet apache2.service &&
    systemctl is-active --quiet lightdm.service || fail 'Expected active Apache and LightDM.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
unit=xrdp.service
before_enabled=$(systemctl is-enabled "$unit" 2>/dev/null || :)
before_active=$(systemctl is-active "$unit" 2>/dev/null || :)
case "$before_enabled:$before_active" in
    disabled:inactive|masked:inactive) echo 'OK      XRDP already inactive and disabled.'; exit 0 ;;
    enabled:active|disabled:active|enabled:inactive) ;;
    *) fail 'XRDP initial unit state is unexpected.' ;;
esac
connections=$(ss -Htnp state established 2>/dev/null) || fail 'Could not check active connections.'
if pgrep -x xrdp-chansrv >/dev/null || grep -Eq '"xrdp(-sesman)?"' <<<"$connections"; then
    fail 'An active XRDP connection or session was found.'
fi
backup=$(mktemp -d /root/mint21-xrdp.XXXXXXXX) || exit 2
printf '%s\n%s\n' "$before_enabled" "$before_active" >"$backup/state.before"
printf 'Private rollback record: %s\n' "$backup"
# Recheck before stopping rather than interrupting a newly connected user.
connections=$(ss -Htnp state established 2>/dev/null) || fail 'Could not recheck connections.'
if pgrep -x xrdp-chansrv >/dev/null || grep -Eq '"xrdp(-sesman)?"' <<<"$connections"; then
    fail 'A new XRDP connection or session was found.'
fi
if systemctl disable --now "$unit" >"$backup/systemctl.log" 2>&1 &&
    [[ $(systemctl is-active "$unit" 2>/dev/null || :) == inactive ]] &&
    [[ $(systemctl is-enabled "$unit" 2>/dev/null || :) == disabled ]] &&
    listeners=$(ss -Hltnp 2>/dev/null) && ! grep -Fq '"xrdp"' <<<"$listeners" &&
    systemctl is-active --quiet apache2.service &&
    systemctl is-active --quiet lightdm.service; then
    echo 'OK      XRDP is stopped and disabled. Apache and LightDM are active.'
    exit 0
fi
restored=1
if [[ $before_enabled == enabled ]]; then systemctl enable "$unit" >>"$backup/systemctl.log" 2>&1 || restored=0; fi
if [[ $before_active == active ]]; then systemctl start "$unit" >>"$backup/systemctl.log" 2>&1 || restored=0; fi
(( restored )) || fail 'XRDP verification failed and rollback needs local attention.'
fail 'XRDP verification failed. Restored the prior state.'
