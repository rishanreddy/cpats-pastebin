#!/usr/bin/env bash
# Approved scope: stop/disable/mask CUPS printing and Avahi discovery units, with hostname verification.
set -euo pipefail
export LC_ALL=C
umask 077
(( EUID == 0 )) || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || { echo 'Another batch is running.'; exit 2; }
units=(cups-browsed.service cups.service cups.socket avahi-daemon.service avahi-daemon.socket)
declare -A prior_enabled prior_active
wiki_ok() {
    local path
    systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service || return 1
    getent ahostsv4 wiki.arcfoundry.local >/dev/null || return 1
    for path in / /docs/; do
        [[ $(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path") == 200 ]] || return 1
    done
}
wiki_ok || { echo 'Actual wiki hostname preflight failed; no change.'; exit 2; }
if command -v lpstat >/dev/null; then
    printer_output=$(lpstat -p 2>/dev/null || :)
    queues=$(awk '/^printer /{n++} END{print n+0}' <<<"$printer_output")
    jobs=$(lpstat -o 2>/dev/null || :)
    [[ $queues == 0 && -z $jobs ]] || { echo 'Printer queue or job exists; no change.'; exit 2; }
fi
for unit in "${units[@]}"; do
    [[ $(systemctl show "$unit" -p LoadState --value) != not-found ]] || { echo 'Expected unit absent; no change.'; exit 2; }
    prior_enabled[$unit]=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    prior_active[$unit]=$(systemctl is-active "$unit" 2>/dev/null) || :
    case "${prior_enabled[$unit]}" in enabled|disabled|masked) ;; *) echo 'Unexpected enablement state; no change.'; exit 2;; esac
    case "${prior_active[$unit]}" in active|inactive) ;; *) echo 'Unexpected activity state; no change.'; exit 2;; esac
    [[ ! -e /etc/systemd/system/$unit || -L /etc/systemd/system/$unit ]] || { echo 'Custom local unit needs review; no change.'; exit 2; }
done
backup=$(mktemp -d /root/mint21-print-discovery.XXXXXXXX)
for unit in "${units[@]}"; do
    printf '%s\n' "${prior_enabled[$unit]}" >"$backup/$unit.enabled"
    printf '%s\n' "${prior_active[$unit]}" >"$backup/$unit.active"
    systemctl cat "$unit" >"$backup/$unit.definition"
done
rollback() {
    local rc=$? unit
    trap - ERR
    set +e
    for unit in "${units[@]}"; do systemctl unmask "$unit" >>"$backup/rollback.log" 2>&1; done
    for unit in "${units[@]}"; do
        case "${prior_enabled[$unit]}" in
            enabled) systemctl enable "$unit" >>"$backup/rollback.log" 2>&1;;
            disabled) systemctl disable "$unit" >>"$backup/rollback.log" 2>&1;;
            masked) systemctl mask "$unit" >>"$backup/rollback.log" 2>&1;;
        esac
    done
    # Restore sockets before their services.
    for unit in avahi-daemon.socket cups.socket avahi-daemon.service cups.service cups-browsed.service; do
        [[ ${prior_active[$unit]} != active ]] || systemctl start "$unit" >>"$backup/rollback.log" 2>&1
    done
    echo 'Change or verification failed; prior unit-state restoration attempted.'
    wiki_ok && echo 'Wiki hostname access verifies after recovery.'
    exit "$rc"
}
trap rollback ERR
for unit in "${units[@]}"; do
    systemctl disable --now "$unit" >>"$backup/change.log" 2>&1
done
systemctl mask "${units[@]}" >>"$backup/change.log" 2>&1
for unit in "${units[@]}"; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    if [[ $state == failed && $(systemctl show "$unit" -p MainPID --value) == 0 ]]; then
        systemctl show "$unit" -p Result -p ExecMainStatus >"$backup/$unit.stopped-result"
        systemctl reset-failed "$unit" >>"$backup/change.log" 2>&1
    fi
    enabled_now=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    active_now=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s enabled=%s active=%s\n' "$unit" "$enabled_now" "$active_now"
    [[ $enabled_now == masked && $active_now == inactive ]]
done
[[ -z $(ss -H -lntu '( sport = :631 or sport = :5353 )') ]]
wiki_ok
trap - ERR
echo 'OK Printing/discovery units masked and inactive; ports 631 and 5353 have no listeners.'
echo 'OK Wiki hostname resolves and home/docs return HTTP 200; Apache and LightDM active.'
printf 'Root-only prior state and recovery logs: %s\n' "$backup"
echo 'Undo as root: systemctl unmask cups-browsed.service cups.service cups.socket avahi-daemon.service avahi-daemon.socket'
echo 'Then: systemctl enable --now cups.socket avahi-daemon.socket cups.service avahi-daemon.service cups-browsed.service'
