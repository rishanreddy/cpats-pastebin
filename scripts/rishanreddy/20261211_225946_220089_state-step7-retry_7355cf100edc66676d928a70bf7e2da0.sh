#!/usr/bin/env bash
# Approved step 7 retry: stop and disable cups-browsed and avahi (service first, then socket).
# Rolls back only this change if verification fails. Prints diagnostics, never file contents.
set -uo pipefail
export LC_ALL=C
umask 077
units=(avahi-daemon.service avahi-daemon.socket cups-browsed.service)
present=()
backup=''
fail() { printf 'ERROR: %s\n' "$*" >&2; }

check_core() {
    local s p l
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do systemctl is-active --quiet "$s" || { fail "$s is not active."; return 1; }; done
    for p in 22 25; do l=$(ss -H -ltn "sport = :$p"); [[ -n $l ]] || { fail "TCP $p is not listening."; return 1; }; done
    ufw status | grep -Fx 'Status: active' >/dev/null || { fail 'UFW is not active.'; return 1; }
}

restore() {
    local u en ac
    while read -r u en ac; do
        [[ $en == enabled ]] && systemctl enable "$u" >/dev/null 2>&1
        [[ $ac == active ]] && systemctl start "$u" >/dev/null 2>&1
    done < "$backup/unit-states"
}

diagnose() {
    local u
    printf 'Diagnostics (state only):\n'
    for u in "${present[@]}"; do
        printf '  %s: enabled=%s active=%s triggered-by=%s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null)" \
            "$(systemctl is-active "$u" 2>/dev/null)" "$(systemctl show -p TriggeredBy --value "$u" 2>/dev/null)"
    done
    ss -H -xlnp 2>/dev/null | awk '/avahi/ {print "  unix listener:", $5, "owner process:", ($0 ~ /users:/ ? "present" : "none")}'
    ss -H -ulnp 2>/dev/null | grep -E '"(avahi-daemon|cups-browsed)"' | awk '{print "  udp listener:", $4}'
}

(( EUID == 0 )) || { fail 'Run through the root runner.'; exit 1; }
check_core || { fail 'Required services are not healthy; nothing was changed.'; exit 1; }
backup=$(mktemp -d /root/afa-state-step7.XXXXXXXX)
printf 'Private backup directory: %s\n' "$backup"
: > "$backup/unit-states"
for u in "${units[@]}"; do
    if systemctl cat "$u" >/dev/null 2>&1; then
        present+=("$u")
        printf '%s %s %s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null || true)" "$(systemctl is-active "$u" 2>/dev/null || true)" >> "$backup/unit-states"
    fi
done
printf 'Units found: %s\n' "${present[*]:-none}"

# Stop the services before their socket, then disable everything.
for u in avahi-daemon.service avahi-daemon.socket cups-browsed.service; do
    [[ " ${present[*]} " == *" $u "* ]] && systemctl stop "$u" >> "$backup/units.log" 2>&1
done
for u in "${present[@]}"; do systemctl disable "$u" >> "$backup/units.log" 2>&1; done
sleep 4

bad=0
for u in "${present[@]}"; do
    if systemctl is-active --quiet "$u"; then fail "$u is still active."; bad=1; fi
    if [[ "$(systemctl is-enabled "$u" 2>/dev/null || true)" == enabled ]]; then fail "$u is still enabled."; bad=1; fi
done
l=$(ss -H -ulnp | grep -E '"(avahi-daemon|cups-browsed)"' || true)
[[ -z $l ]] || { fail 'An avahi or cups-browsed UDP listener remains.'; bad=1; }
check_core || bad=1

if (( bad )); then
    diagnose
    printf 'Rolling back only this change.\n'
    restore
    check_core && printf 'Original service state restored; core services are healthy.\n'
    exit 1
fi
printf 'Stopped and disabled: %s. The local print service (cups) is unchanged.\n' "${present[*]}"
diagnose
