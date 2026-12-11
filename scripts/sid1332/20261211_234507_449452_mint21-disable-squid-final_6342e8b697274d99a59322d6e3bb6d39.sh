#!/usr/bin/env bash
# Approved scope: stop, disable and mask unused squid.service; preserve its package/configuration.
set -euo pipefail
export LC_ALL=C
umask 077
(( EUID == 0 )) || { echo 'Root required.'; exit 2; }
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || { echo 'Another batch is running.'; exit 2; }
unit=squid.service
[[ $(systemctl show "$unit" -p LoadState --value) != not-found ]] || { echo 'Squid service absent.'; exit 0; }
prior_enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
prior_active=$(systemctl is-active "$unit" 2>/dev/null) || :
case "$prior_enabled" in enabled|disabled|masked) ;; *) echo 'Unexpected enablement state; leaving pending.'; exit 2;; esac
case "$prior_active" in active|inactive) ;; *) echo 'Unexpected activity state; leaving pending.'; exit 2;; esac
if [[ -e /etc/systemd/system/squid.service && ! -L /etc/systemd/system/squid.service ]]; then
    echo 'Local custom Squid unit needs review; no change.'; exit 2
fi
if [[ $(systemctl show squid.socket -p LoadState --value 2>/dev/null) != not-found ]]; then
    echo 'Squid socket unit needs separate review; no change.'; exit 2
fi
connections=$(ss -H -tn state established '( sport = :3128 or dport = :3128 )')
[[ -z $connections ]] || { echo 'Active proxy connections found; no change.'; exit 2; }
if apt-config dump | grep -Ei '^Acquire::.*Proxy' | grep -Eq '(localhost|127\.0\.0\.1|\[::1\]):3128'; then
    echo 'APT references the local proxy; leaving pending.'; exit 2
fi
wiki_ok() {
    local path
    systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service || return 1
    for path in / /docs/; do
        [[ $(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path") == 200 ]] || return 1
    done
}
wiki_ok || { echo 'Required-service preflight failed; no change.'; exit 2; }
if [[ $prior_enabled == masked && $prior_active == inactive && -z $(ss -H -lnt 'sport = :3128') ]]; then
    echo 'Squid is already masked and inactive; wiki and desktop verify.'; exit 0
fi
backup=$(mktemp -d /root/mint21-squid-service.XXXXXXXX)
printf '%s\n' "$prior_enabled" >"$backup/enabled.before"
printf '%s\n' "$prior_active" >"$backup/active.before"
systemctl cat "$unit" >"$backup/unit.before"
for item in /etc/squid /etc/default/squid; do
    [[ ! -e $item ]] || cp -a -- "$item" "$backup/"
done
changed=no
rollback() {
    local rc=$?
    trap - ERR
    set +e
    if [[ $changed == yes ]]; then
        systemctl unmask "$unit" >>"$backup/rollback.log" 2>&1
        case "$prior_enabled" in
            enabled) systemctl enable "$unit" >>"$backup/rollback.log" 2>&1 ;;
            disabled) systemctl disable "$unit" >>"$backup/rollback.log" 2>&1 ;;
            masked) systemctl mask "$unit" >>"$backup/rollback.log" 2>&1 ;;
        esac
        if [[ $prior_active == active ]]; then systemctl start "$unit" >>"$backup/rollback.log" 2>&1; fi
    fi
    echo 'Change or verification failed; recovery attempted. Review root-only rollback.log.'
    exit "$rc"
}
trap rollback ERR
changed=yes
systemctl disable --now "$unit" >"$backup/change.log" 2>&1
systemctl mask "$unit" >>"$backup/change.log" 2>&1
for attempt in {1..30}; do
    enabled_now=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    active_now=$(systemctl is-active "$unit" 2>/dev/null) || :
    listening_now=$(ss -H -lnt 'sport = :3128')
    main_pid=$(systemctl show "$unit" -p MainPID --value)
    control_pid=$(systemctl show "$unit" -p ControlPID --value)
    if [[ $enabled_now == masked && ( $active_now == inactive || $active_now == failed ) &&
          -z $listening_now && $main_pid == 0 && $control_pid == 0 ]]; then break; fi
    sleep 1
done
if [[ $enabled_now == masked && $active_now == failed && -z $listening_now &&
      $main_pid == 0 && $control_pid == 0 ]]; then
    systemctl show "$unit" -p Result -p ExecMainStatus -p ExecMainCode >"$backup/stopped-result.before-reset"
    systemctl reset-failed "$unit" >>"$backup/change.log" 2>&1
    active_now=$(systemctl is-active "$unit" 2>/dev/null) || :
fi
port_state=present
[[ -n $listening_now ]] || port_state=absent
printf 'Verification: Squid enabled=%s active=%s TCP3128=%s\n' "$enabled_now" "$active_now" "$port_state"
[[ $enabled_now == masked ]]
[[ $active_now == inactive ]]
[[ -z $listening_now ]]
echo 'Squid state verified; checking critical services.'
wiki_ok
trap - ERR
echo 'OK Squid stopped, disabled and persistently masked; TCP 3128 listener absent.'
echo 'OK Wiki home and docs HTTP 200; Apache and LightDM active.'
printf 'Prior service state and configuration saved privately in %s\n' "$backup"
echo 'Undo as root: systemctl unmask squid.service && systemctl enable --now squid.service'
