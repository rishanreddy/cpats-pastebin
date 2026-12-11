#!/usr/bin/env bash
# Approved: schedule daily APT index refreshes and Bookworm security updates.
# This script does not start an unattended upgrade or reboot the VM.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077

daily=/etc/apt/apt.conf.d/20auto-upgrades
policy=/etc/apt/apt.conf.d/99zz-afa-security-policy
backup=''
temp=''
changed=false
verified=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
replace_config() {
    local source="$1" target="$2"
    [[ ! -L "$target" ]] || return 1
    temp=$(mktemp "${target%/*}/.afa-apt.XXXXXXXX") || return 1
    cp -a -- "$source" "$temp" && chmod 644 "$temp" && mv -fT -- "$temp" "$target" || return 1
    temp=''
}

restore_config() {
    local target="$1" saved="$2"
    if [[ -e "$saved" ]]; then replace_config "$saved" "$target"
    else rm -f -- "$target"; fi
}

cleanup() {
    local status=$? restored=true
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ "$changed" == true && "$verified" == false ]]; then
        restore_config "$daily" "$backup/20auto-upgrades.before" || restored=false
        restore_config "$policy" "$backup/99zz-afa-security-policy.before" || restored=false
        if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
        if [[ "$restored" == true ]]; then
            printf 'Restored the prior APT policy files. The new packages may remain installed.\n' >&2
        else
            printf 'APT-policy rollback needs attention. Review the private backup.\n' >&2
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service
    for service in postfix@-.service ssh.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
if systemctl is-active --quiet apt-daily-upgrade.service; then
    fail 'A scheduled upgrade is already running; retry after it finishes.'
fi
for timer in apt-daily.timer apt-daily-upgrade.timer; do
    systemctl is-enabled --quiet "$timer" && systemctl is-active --quiet "$timer" ||
        fail "Expected active and enabled timer: $timer"
done
apt-cache policy | awk '
    /o=Debian,/ && /n=bookworm-security,/ && /l=Debian-Security,/ { found=1 }
    END { exit !found }
' || fail 'The official Bookworm security release is not loaded.'
for file in "$daily" "$policy"; do
    if [[ -e "$file" || -L "$file" ]]; then
        [[ -f "$file" && ! -L "$file" && -O "$file" ]] || fail "Unexpected APT config file: $file"
    fi
done

printf '\n===== BACK UP APT SETTINGS AND PREPARE SECURITY-ONLY POLICY =====\n'
backup=$(mktemp -d /root/afa-state-autoupdate.XXXXXXXX)
for file in "$daily" "$policy"; do
    if [[ -f "$file" ]]; then cp -a -- "$file" "$backup/${file##*/}.before"; fi
done
printf 'Private backup: %s\n' "$backup"
cat > "$backup/policy.staged" <<'APT'
#clear Unattended-Upgrade::Allowed-Origins;
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=bookworm-security,label=Debian-Security";
};
Unattended-Upgrade::Automatic-Reboot "false";
APT
if [[ -f "$policy" ]] && ! cmp -s "$policy" "$backup/policy.staged"; then
    fail 'An existing custom policy needs review before replacing it.'
fi

printf '\n===== INSTALL ONLY THE APPROVED UPDATE TOOLS =====\n'
if ! dpkg-query -W -f='${db:Status-Status}\n' unattended-upgrades 2>/dev/null | grep -Fx installed >/dev/null; then
    plan=$(apt-get -s -o Debug::NoLocking=1 --no-install-recommends install unattended-upgrades 2>"$backup/plan.stderr") ||
        fail 'Unattended-upgrades installation simulation failed.'
    awk '
        /^(Remv|Purg) / { unexpected=1 }
        /^Inst / && ($2 !~ /^(unattended-upgrades|python3-distro-info)$/ || $3 ~ /^\[/) { unexpected=1 }
        /^Inst unattended-upgrades / { unattended=1 }
        END { exit !(unattended && !unexpected) }
    ' <<< "$plan" || fail 'The installation plan contains unexpected package changes.'
    # Inhibit timer-driven actions while the package and policy are being set up.
    cp -- "$backup/policy.staged" "$backup/policy.hold"
    printf '%s\n' 'APT::Periodic::Enable "0";' >> "$backup/policy.hold"
    changed=true
    replace_config "$backup/policy.hold" "$policy" || fail 'Could not stage the APT timer hold.'
    apt-get -o DPkg::Lock::Timeout=120 -o Acquire::Retries=1 -o Acquire::https::Timeout=25 \
        --no-install-recommends --no-remove -y install unattended-upgrades \
        > "$backup/apt-install.log" 2>&1 || fail 'Unattended-upgrades installation failed.'
fi

printf '\n===== ENABLE DAILY SECURITY UPDATES =====\n'
if [[ -f "$daily" ]]; then
    awk '
        /^[[:space:]]*APT::Periodic::(Update-Package-Lists|Unattended-Upgrade)[[:space:]]+"[0-9]+"[[:space:]]*;/ { next }
        { print }
    ' "$daily" > "$backup/daily.staged"
fi
printf '%s\n' 'APT::Periodic::Update-Package-Lists "1";' 'APT::Periodic::Unattended-Upgrade "1";' \
    >> "$backup/daily.staged"
changed=true
replace_config "$backup/daily.staged" "$daily" || fail 'Could not install the daily APT settings.'
replace_config "$backup/policy.staged" "$policy" || fail 'Could not install the final security-only policy.'

printf '\n===== VERIFY THE EFFECTIVE POLICY =====\n'
apt-config dump | awk '
    /^APT::Periodic::Enable[[:space:]]+"0";/ { disabled=1 }
    /^APT::Periodic::Update-Package-Lists[[:space:]]+"1";/ { lists=1 }
    /^APT::Periodic::Unattended-Upgrade[[:space:]]+"1";/ { upgrade=1 }
    /^Unattended-Upgrade::Automatic-Reboot[[:space:]]+"false";/ { no_reboot=1 }
    /^Unattended-Upgrade::Origins-Pattern::[[:space:]]/ {
        origins++
        if ($0 ~ /"origin=Debian,codename=bookworm-security,label=Debian-Security";$/) security=1
    }
    /^Unattended-Upgrade::Allowed-Origins::[[:space:]]/ { old_origins++ }
    END { exit !(lists && upgrade && no_reboot && origins==1 && security && !old_origins && !disabled) }
' || fail 'The effective APT policy does not match the approved security-only settings.'
for timer in apt-daily.timer apt-daily-upgrade.timer; do
    systemctl is-enabled --quiet "$timer" && systemctl is-active --quiet "$timer" ||
        fail "Expected active and enabled timer: $timer"
done
check_services
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
verified=true
printf 'Daily package index refreshes and unattended upgrades are enabled; automatic installations are limited to bookworm-security.\n'
printf 'Automatic reboot is disabled. No upgrade was launched. Postfix, SSH, GDM and CCS Client remain active.\n'
printf 'Undo: restore the saved files in %s, or remove the two overrides if they did not previously exist.\n' "$backup"
