#!/usr/bin/env bash
# Approved: upgrade the inspected Debian 12 Postfix package without stopping SMTP.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 NEEDRESTART_MODE=l
umask 077

old=3.7.5-2
new=3.7.11-0+deb12u1
old_sha=6359476f0945e339cd50e9e1fa976cca8ad612291740f4b0b2ec954f26d12e92
new_sha=a097fa379fb22c5dcb2b95446ec355fbea8aa338c185eb37685f8db87d68b305
guard=/usr/sbin/policy-rc.d
canary=afa-postfix-guard-canary.service
backup=''
guard_temp=''
guard_installed=false
attempted=false
verified=false
old_archive=''
network=(-o Acquire::Retries=1 -o Acquire::https::Timeout=25 -o Acquire::AllowInsecureRepositories=false
         -o Acquire::AllowDowngradeToInsecureRepositories=false -o APT::Get::AllowUnauthenticated=false
         -o APT::Update::Error-Mode=any)
install_opts=(-o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef
              -o Dpkg::Options::=--force-confold --no-install-recommends --no-remove)

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

plan_is_postfix_only() {
    awk '
        /^(Remv|Purg) / { bad=1 }
        /^Inst / { if ($2!="postfix" || $3 !~ /^\[/) bad=1; else postfix++ }
        END { exit !(postfix==1 && !bad) }
    '
}

cleanup() {
    local status=$? plan current file temp
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ "$attempted" == true && "$verified" == false ]]; then
        current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' postfix 2>/dev/null)
        if [[ "$current" != "installed $old" ]]; then
            if cmp -s "$guard" "$backup/policy-rc.d.staged" &&
                plan=$(apt-get -s --no-install-recommends --no-remove --allow-downgrades install "$old_archive" \
                    2>"$backup/rollback-plan.stderr") &&
                plan_is_postfix_only <<< "$plan" &&
                apt-get "${network[@]}" "${install_opts[@]}" --allow-downgrades -y install "$old_archive" \
                    > "$backup/rollback.log" 2>&1; then
                printf 'Restored the original Postfix package under the service guard.\n' >&2
            else
                printf 'Package rollback needs review; the original archive and private logs are available.\n' >&2
            fi
        fi
        for file in main.cf master.cf; do
            if ! cmp -s "/etc/postfix/$file" "$backup/config/$file"; then
                temp=$(mktemp /etc/postfix/.afa-postfix-restore.XXXXXXXX)
                if [[ -z "$temp" ]] || ! cp -a -- "$backup/config/$file" "$temp" ||
                    ! mv -fT -- "$temp" "/etc/postfix/$file"; then
                    printf 'Could not restore the saved Postfix file: %s\n' "$file" >&2
                    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
                fi
            fi
        done
        if postfix check >>"$backup/rollback.log" 2>&1 && systemctl is-active --quiet postfix@-.service; then
            systemctl reload postfix@-.service >>"$backup/rollback.log" 2>&1 ||
                printf 'Restored Postfix config needs a reload check.\n' >&2
        fi
    fi
    if [[ "$guard_installed" == true ]]; then
        if cmp -s -- "$guard" "$backup/policy-rc.d.staged"; then
            if ! rm -f -- "$guard"; then printf 'Could not remove the temporary Postfix service guard.\n' >&2; status=1; fi
        else
            printf 'The service guard path changed concurrently; review it on the VM.\n' >&2
            status=1
        fi
    fi
    if [[ -n "$guard_temp" ]]; then rm -f -- "$guard_temp"; fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

smtp_addresses() {
    ss -H -ltn 'sport = :25' | awk '$1=="LISTEN" {print $4} $2=="LISTEN" {print $5}' | sort -u
}

smtp_banner() {
    timeout 8 bash -c '
        exec 3<>/dev/tcp/127.0.0.1/25 || exit 1
        IFS= read -r line <&3 || exit 1
        [[ "$line" == "220 "* || "$line" == "220-"* ]]
    ' >/dev/null 2>&1
}

smtp_master() {
    local pid started
    pid=$(ss -H -ltnp 'sport = :25' | awk '
        {
            if (!match($0, /"master",pid=[0-9]+/)) { bad=1; next }
            owner=substr($0, RSTART, RLENGTH)
            sub(/^.*pid=/, "", owner)
            if (pid && owner!=pid) bad=1
            pid=owner
        }
        END { if (bad || !pid) exit 1; print pid }
    ') || return 1
    started=$(awk '$2=="(master)" {print $22}' "/proc/$pid/stat" 2>/dev/null) || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ && "$started" =~ ^[0-9]+$ ]] || return 1
    printf '%s:%s\n' "$pid" "$started"
}

check_services() {
    local service
    for service in postfix@-.service ssh.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
}

save_config_state() {
    local setting
    for setting in mynetworks smtpd_relay_restrictions disable_vrfy_command inet_interfaces inet_protocols \
        smtpd_sasl_auth_enable smtpd_tls_security_level; do
        postconf -h "$setting"
    done
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ "$(dpkg --print-architecture)" == amd64 ]] || fail 'Only the audited amd64 package is approved.'
[[ ! -e "$guard" && ! -L "$guard" ]] || fail 'A service policy hook already exists; review before upgrading.'
[[ "$(dpkg-query -W -f='${db:Status-Status} ${Version}' postfix)" == "installed $old" ]] ||
    fail 'Postfix does not match the reviewed starting version.'
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
if systemctl is-active --quiet apt-daily-upgrade.service; then fail 'An unattended upgrade is already running.'; fi
check_services
master=$(smtp_master) || fail 'Could not identify the Postfix process that owns SMTP port 25.'
listeners=$(smtp_addresses)
[[ -n "$listeners" ]] && smtp_banner || fail 'SMTP TCP 25 did not respond before staging.'

printf '\n===== BACK UP POSTFIX CONFIGURATION AND VERIFIED PACKAGE ARCHIVES =====\n'
backup=$(mktemp -d /root/afa-state-postfix-upgrade.XXXXXXXX)
mkdir "$backup/packages" "$backup/snapshot-lists" "$backup/snapshot-lists/partial"
for file in main.cf master.cf; do
    [[ -f "/etc/postfix/$file" && ! -L "/etc/postfix/$file" ]] || fail "Unexpected Postfix configuration: $file"
done
cp -a /etc/postfix "$backup/config"
save_config_state > "$backup/postfix-policy.before"
printf 'Private backup: %s\n' "$backup"
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
[[ -r "$keyring" ]] || fail 'Official Debian archive keyring is missing.'
printf 'deb [signed-by=%s] https://snapshot.debian.org/archive/debian/20230611/ bookworm main\n' "$keyring" > "$backup/snapshot.list"
snapshot_opts=(
    -o "Dir::Etc::sourcelist=$backup/snapshot.list" -o Dir::Etc::sourceparts=-
    -o "Dir::State::lists=$backup/snapshot-lists"
    -o "Dir::Cache::pkgcache=$backup/snapshot-pkgcache.bin"
    -o "Dir::Cache::srcpkgcache=$backup/snapshot-srcpkgcache.bin"
    -o Acquire::Check-Valid-Until=false -o Acquire::Languages=none -o APT::Sandbox::User=root
)
timeout 180 apt-get "${network[@]}" "${snapshot_opts[@]}" update > "$backup/snapshot.log" 2>&1 ||
    fail 'Could not verify signed historical package metadata; no Postfix changes were made.'
(
    cd -- "$backup/packages"
    timeout 120 apt-get "${network[@]}" "${snapshot_opts[@]}" download "postfix=$old"
    timeout 120 apt-get "${network[@]}" download "postfix=$new"
) > "$backup/download.log" 2>&1 || fail 'Could not download both verified Postfix packages.'
old_archive="$backup/packages/postfix_${old}_amd64.deb"
new_archive="$backup/packages/postfix_${new}_amd64.deb"
printf '%s  %s\n%s  %s\n' "$old_sha" "$old_archive" "$new_sha" "$new_archive" > "$backup/SHA256SUMS"
sha256sum -c "$backup/SHA256SUMS" > "$backup/verify-archives.log" 2>&1 ||
    fail 'The downloaded archives do not match the exact packages whose scripts were reviewed.'
plan=$(apt-get -s --no-install-recommends --no-remove install "$new_archive" 2>"$backup/plan.stderr") ||
    fail 'The Postfix upgrade simulation failed.'
plan_is_postfix_only <<< "$plan" || fail 'The upgrade plan is not limited to Postfix.'

printf '\n===== VERIFY A TEMPORARY STOP/RESTART GUARD =====\n'
{
    printf '#!/bin/sh\n'
    printf 'if [ "$(date -u +%%s)" -ge %s ]; then exit 0; fi\n' "$(( $(date -u +%s) + 1800 ))"
    cat <<'POLICY'
case "${1##*/}" in
    postfix|postfix.service|postfix@*.service|postfix-resolvconf.*|afa-postfix-guard-canary.service)
        case "${2:-}" in
            start|stop|restart|try-restart|force-reload|'(start)'|'(stop)'|'(restart)') exit 101 ;;
        esac ;;
esac
exit 0
POLICY
} > "$backup/policy-rc.d.staged"
guard_temp=$(mktemp /usr/sbin/.afa-postfix-policy.XXXXXXXX)
install -o root -g root -m 755 "$backup/policy-rc.d.staged" "$guard_temp"
ln -- "$guard_temp" "$guard" || fail 'The service policy path appeared during setup.'
guard_installed=true
rm -f -- "$guard_temp"
guard_temp=''
status=0
"$guard" postfix.service stop || status=$?
[[ "$status" == 101 ]] || fail 'The guard does not deny a Postfix stop.'
deb-systemd-invoke stop "$canary" > "$backup/guard-probe.log" 2>&1 ||
    fail 'The Debian systemd helper did not honor the guard for the dummy unit.'
grep -Ei '(returned 101|denied execution).*afa-postfix-guard-canary\.service' "$backup/guard-probe.log" >/dev/null ||
    fail 'The dummy-unit probe did not confirm that the helper honored the guard.'
status=0
invoke-rc.d --query postfix restart > "$backup/guard-sysv-probe.log" 2>&1 || status=$?
[[ "$status" == 101 ]] || fail 'The SysV helper did not confirm the Postfix restart guard.'

printf '\n===== UPGRADE POSTFIX WITHOUT STOPPING SMTP =====\n'
[[ "$(smtp_master)" == "$master" ]] && [[ "$(smtp_addresses)" == "$listeners" ]] ||
    fail 'The running SMTP service changed during staging.'
attempted=true
apt-get "${network[@]}" "${install_opts[@]}" -y install "$new_archive" > "$backup/apt-upgrade.log" 2>&1 ||
    fail 'Postfix package installation failed.'
[[ "$(dpkg-query -W -f='${db:Status-Status} ${Version}' postfix)" == "installed $new" ]] ||
    fail 'Postfix did not reach the approved package version.'
[[ "$(smtp_master)" == "$master" ]] && [[ "$(smtp_addresses)" == "$listeners" ]] && smtp_banner ||
    fail 'The SMTP master or listener changed during the package installation.'
save_config_state > "$backup/postfix-policy.after"
cmp -s "$backup/postfix-policy.before" "$backup/postfix-policy.after" ||
    fail 'An effective Postfix service or security setting changed unexpectedly.'
postfix check > "$backup/postfix-check.log" 2>&1 || fail 'The updated Postfix configuration did not validate.'
systemctl reload postfix@-.service > "$backup/postfix-reload.log" 2>&1 || fail 'Graceful Postfix reload failed.'
[[ "$(smtp_master)" == "$master" ]] && [[ "$(smtp_addresses)" == "$listeners" ]] && smtp_banner ||
    fail 'The SMTP master or listener changed during the graceful reload.'
check_services
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
verified=true
printf 'Postfix package: %s. The same mail master and TCP 25 listeners were present before and after the guarded update and reload.\n' "$new"
printf 'A local SMTP greeting succeeded; relay policy was preserved. SSH, GDM and CCS Client are active.\n'
printf 'The existing master did not restart. Full binary refresh of that process awaits a maintenance restart.\n'
