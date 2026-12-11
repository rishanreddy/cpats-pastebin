#!/usr/bin/env bash
# Arc Foundry Mint 21. Persistently shut down the unneeded XRDP units.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
wiki_status() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null
}
no_remote_users() {
    local connections
    connections=$(ss -Htnp state established) || return 1
    ! pgrep -x xrdp-chansrv >/dev/null &&
        ! grep -Eq '"xrdp(-sesman)?"|(^|[[:space:]])[^[:space:]]*:3389[[:space:]]' <<<"$connections"
}
systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service &&
    [[ $(wiki_status) == 200 ]] || fail 'Expected Apache, LightDM, and wiki HTTP 200.'
no_remote_users || fail 'Live RDP activity or an unavailable connection check.'

units=(xrdp.service xrdp-sesman.service)
declare -A enabled_before active_before
backup=$(mktemp -d /root/mint21-xrdp-persistent.XXXXXXXX) || exit 2
printf 'Kernel running: %s\n' "$(uname -r)"
printf 'Private rollback record: %s/state.before\n' "$backup"
for unit in "${units[@]}"; do
    enabled_before[$unit]=$(systemctl is-enabled "$unit" 2>/dev/null || :)
    active_before[$unit]=$(systemctl is-active "$unit" 2>/dev/null || :)
    printf '%s before: %s, %s\n' "$unit" "${enabled_before[$unit]}" "${active_before[$unit]}" |
        tee -a "$backup/state.before"
    case "${enabled_before[$unit]}:${active_before[$unit]}" in
        enabled:active|enabled:inactive|disabled:active|disabled:inactive|static:active|static:inactive|indirect:active|indirect:inactive|masked:inactive) ;;
        *) fail 'Unexpected unit state. Review locally.' ;;
    esac
    link=/etc/systemd/system/$unit
    if [[ -e $link || -L $link ]]; then
        [[ -L $link && $(readlink "$link") == /dev/null ]] ||
            fail 'A local XRDP unit file prevents a safe mask.'
    fi
done
no_remote_users || fail 'RDP activity changed during preflight.'

apply_masks() {
    local unit
    # Masking prevents future activation even if a package upgrade adds an enablement link.
    for unit in "${units[@]}"; do
        if [[ ${enabled_before[$unit]} == enabled ]]; then systemctl disable "$unit" || return 1; fi
    done
    systemctl mask --now "${units[@]}"
}
verify_masks() {
    local unit listeners
    for unit in "${units[@]}"; do
        [[ $(readlink "/etc/systemd/system/$unit") == /dev/null &&
            $(systemctl is-enabled "$unit" 2>/dev/null || :) == masked &&
            $(systemctl is-active "$unit" 2>/dev/null || :) == inactive ]] || return 1
    done
    listeners=$(ss -Hltnp) || return 1
    ! awk '$4 ~ /:3389$/ || /"xrdp(-sesman)?"/ {found=1} END{exit !found}' <<<"$listeners" &&
        systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service &&
        [[ $(wiki_status) == 200 ]]
}
if apply_masks >"$backup/systemctl.log" 2>&1 && verify_masks; then
    echo 'OK      XRDP and its session manager are inactive and persistently masked. No RDP listener found.'
    echo 'OK      Apache and LightDM are active. Wiki returned HTTP 200.'
    exit 0
fi
restored=1
for unit in "${units[@]}"; do
    if [[ ${enabled_before[$unit]} != masked && $(readlink "/etc/systemd/system/$unit" 2>/dev/null) == /dev/null ]]; then
        systemctl unmask "$unit" >>"$backup/systemctl.log" 2>&1 || restored=0
    fi
done
for unit in "${units[@]}"; do
    if [[ ${enabled_before[$unit]} == enabled ]]; then systemctl enable "$unit" >>"$backup/systemctl.log" 2>&1 || restored=0; fi
    if [[ ${active_before[$unit]} == active ]]; then systemctl start "$unit" >>"$backup/systemctl.log" 2>&1 || restored=0; fi
done
(( restored )) || fail 'XRDP verification failed and restoration needs local attention.'
fail 'XRDP verification failed. Restored prior unit states.'
