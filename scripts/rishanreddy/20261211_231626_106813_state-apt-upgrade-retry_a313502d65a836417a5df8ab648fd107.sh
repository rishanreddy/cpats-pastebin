#!/usr/bin/env bash
# Approved: a plain `apt-get upgrade` (no dist-upgrade, no new installs, no removals)
# from the already-verified official bookworm/bookworm-security sources.
# A temporary service guard prevents any package's maintainer script from
# stopping or restarting postfix, ssh, gdm, or the CCS client during the run.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 NEEDRESTART_MODE=l
umask 077

guard=/usr/sbin/policy-rc.d
canary=afa-upgrade-guard-canary.service
guard_installed=false
guard_temp=''
backup=''
attempted=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ "$guard_installed" == true ]]; then
        if [[ -n "$backup" ]] && cmp -s -- "$guard" "$backup/policy-rc.d.staged"; then
            rm -f -- "$guard" || { printf 'Could not remove the temporary service guard.\n' >&2; status=1; }
        else
            printf 'The service guard path changed concurrently; remove it manually on the VM: %s\n' "$guard" >&2
            status=1
        fi
    fi
    [[ -n "$guard_temp" ]] && rm -f -- "$guard_temp"
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_core() {
    local s p l
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
        systemctl is-active --quiet "$s" || fail "$s is not active."
    done
    for p in 22 25; do
        l=$(ss -H -ltn "sport = :$p"); [[ -n $l ]] || fail "TCP $p is not listening."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ ! -e $guard && ! -L $guard ]] || fail 'A service policy hook already exists; review before upgrading.'
check_core
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
for u in apt-daily.service apt-daily-upgrade.service; do
    systemctl is-active --quiet "$u" && fail "$u is currently running; retry after it finishes."
done
fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 && fail 'The dpkg lock is held by another process; retry later.'
grep -E '^[[:space:]]*deb[[:space:]].*[[:space:]]bookworm-security[[:space:]]' /etc/apt/sources.list >/dev/null ||
    fail 'The official security source is missing.'
avail=$(df -Pk /var /root | awk 'NR>1 {print $4}' | sort -n | head -n1)
(( avail > 2097152 )) || fail 'Less than 2 GiB free; refusing to proceed.'

backup=$(mktemp -d /root/afa-state-apt-upgrade.XXXXXXXX)
printf 'Private backup: %s\n' "$backup"
dpkg --get-selections > "$backup/selections.before"
apt-mark showmanual > "$backup/manual.before"
cp -a /etc/apt/sources.list "$backup/sources.list.before"
dpkg-query -W -f='${Package} ${Version}\n' > "$backup/versions.before"

printf '\n===== REFRESH OFFICIAL INDEXES =====\n'
timeout 180 apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 \
    -o APT::Update::Error-Mode=any update > "$backup/apt-update.log" 2>&1 || fail 'Index refresh failed. No packages were changed.'

printf '\n===== SIMULATE =====\n'
dpkg-query -W -f='${Package}\n' > "$backup/installed-names.txt"
plan=$(timeout 60 apt-get -s -o Debug::NoLocking=1 upgrade 2>"$backup/plan.stderr") || fail 'Upgrade simulation failed.'
printf '%s\n' "$plan" > "$backup/plan.txt"
awk '
    NR==FNR { installed[$0]=1; next }
    /^Remv / { bad=1 }
    /^Inst [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ {
        pkg=$2; sub(/:[a-z0-9-]+$/, "", pkg)
        if (!(pkg in installed)) bad=1
        count++
    }
    END { if (!count) exit 2; exit bad }
' "$backup/installed-names.txt" "$backup/plan.txt"
rc=$?
if (( rc == 2 )); then fail 'Nothing to upgrade. No packages were changed.'; fi
(( rc == 0 )) || fail 'The plan includes a removal or a package not already installed; refusing.'
count=$(grep -c '^Inst ' "$backup/plan.txt")
printf 'Packages to upgrade: %s. No removals, no new installs.\n' "$count"

printf '\n===== INSTALL THE TEMPORARY SERVICE GUARD =====\n'
{
    printf '#!/bin/sh\n'
    printf 'if [ "$(date -u +%%s)" -ge %s ]; then exit 0; fi\n' "$(( $(date -u +%s) + 2400 ))"
    cat <<'POLICY'
case "${1##*/}" in
    postfix|postfix.service|postfix@*.service|postfix-resolvconf.*|ssh.service|sshd.service|sshd|ssh|gdm.service|gdm3|display-manager.service|ccsclient.service|afa-upgrade-guard-canary.service)
        case "${2:-}" in
            start|stop|restart|try-restart|force-reload|'(start)'|'(stop)'|'(restart)') exit 101 ;;
        esac ;;
esac
exit 0
POLICY
} > "$backup/policy-rc.d.staged"
guard_temp=$(mktemp /usr/sbin/.afa-upgrade-policy.XXXXXXXX)
install -o root -g root -m 755 "$backup/policy-rc.d.staged" "$guard_temp"
ln -- "$guard_temp" "$guard" || fail 'The service policy path appeared during setup.'
guard_installed=true
rm -f -- "$guard_temp"; guard_temp=''
status=0
"$guard" postfix.service stop || status=$?
[[ "$status" == 101 ]] || fail 'The guard does not deny a protected-service stop.'
deb-systemd-invoke stop "$canary" > "$backup/guard-probe.log" 2>&1 ||
    fail 'The systemd helper did not honor the guard for the dummy unit.'
grep -Ei '(returned 101|denied execution).*afa-upgrade-guard-canary\.service' "$backup/guard-probe.log" >/dev/null ||
    fail 'The dummy-unit probe did not confirm the guard.'

printf '\n===== UPGRADE (guarded, ~%s packages) =====\n' "$count"
attempted=true
timeout 1800 apt-get -o DPkg::Lock::Timeout=180 -o Acquire::Retries=2 -o Acquire::http::Timeout=25 \
    -o Acquire::https::Timeout=25 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    --no-install-recommends -y upgrade > "$backup/apt-upgrade.log" 2>&1 || fail 'The upgrade did not complete. Check the private log.'

printf '\n===== VERIFY =====\n'
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations after the upgrade.'
remaining=$(timeout 30 apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst ')
printf 'Packages still eligible for upgrade (normally the held-back kernel only): %s\n' "$remaining"
systemctl daemon-reload || true
check_core
printf 'Required services are active after the upgrade: postfix, ssh, gdm, ccsclient, UFW.\n'
printf '%s packages upgraded. No removals, no new installs. Private pre-upgrade state: %s\n' "$count" "$backup"
printf 'Note: this batch has no single-command rollback given its size; the saved selection/version lists let a specific package be identified and downgraded individually if needed.\n'
