#!/usr/bin/env bash
# Arc Foundry, Linux Mint 21. Independent hardening steps and final checks.
set -u -o pipefail
export LC_ALL=C
umask 077
shopt -s nullglob

if (( EUID != 0 )) || ! grep -Exq 'ID="?linuxmint"?' /etc/os-release ||
    ! grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release; then
    echo 'Run this on Linux Mint 21 as root from its desktop terminal.'
    exit 2
fi
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
backup=$(mktemp -d /root/mint21-checklist.XXXXXXXX) || exit 2
printf 'Private backups and diagnostics: %s\n' "$backup"

ok() { printf 'OK      %s\n' "$*"; }
review() { printf 'REVIEW  %s\n' "$*"; return 1; }
run_check() {
    local label=$1
    shift
    printf '\n== %s ==\n' "$label"
    if "$@"; then return 0; fi
    (( findings+=1 ))
}
findings=0

shadow_permissions() {
    local owner group mode
    [[ -f /etc/shadow && ! -L /etc/shadow ]] || { review 'Unexpected shadow file type.'; return 1; }
    read -r owner group mode < <(stat -c '%U %G %a' /etc/shadow)
    [[ $mode =~ ^[0-7]{3,4}$ ]] && getent group shadow >/dev/null ||
        { review 'Could not verify the shadow file and group.'; return 1; }
    if [[ $owner == root && $group == shadow ]] && (( (8#$mode & ~0640) == 0 && (8#$mode & 0600) == 0600 )); then
        ok 'Shadow permissions already meet the checklist.'
        return
    fi
    printf '%s:%s %s\n' "$owner" "$group" "$mode" >"$backup/shadow.metadata"
    cp -a /etc/shadow "$backup/shadow" || { review 'Could not back up shadow.'; return 1; }
    if chown root:shadow /etc/shadow && chmod 640 /etc/shadow &&
        [[ $(stat -c '%U:%G:%a' /etc/shadow) == root:shadow:640 ]]; then
        ok 'Verified shadow ownership and mode.'
    else
        chown "$owner:$group" /etc/shadow && chmod "$mode" /etc/shadow
        review 'Could not verify the shadow metadata change.'
    fi
}

password_defaults() {
    local file=/etc/login.defs staged
    [[ -f $file && ! -L $file ]] || { review 'Unexpected login.defs file type.'; return 1; }
    cp -a "$file" "$backup/login.defs" || return 1
    staged=$(mktemp /etc/.mint21-login-defs.XXXXXXXX) || return 1
    if cp -a "$file" "$staged" &&
        awk '
            $1 ~ /^PASS_(MAX_DAYS|MIN_DAYS|WARN_AGE)$/ {next}
            {print}
            END {print "\nPASS_MAX_DAYS 90\nPASS_MIN_DAYS 10\nPASS_WARN_AGE 7"}
        ' "$file" >"$staged" && cmp -s "$file" "$backup/login.defs" &&
        mv -fT "$staged" "$file"; then
        ok 'Set password aging defaults for new accounts to 90/10/7.'
    else
        rm -f "$staged"
        review 'Could not update password aging defaults.'
    fi
}

guest_login() {
    local dir=/etc/lightdm/lightdm.conf.d file effective
    file=$dir/99-mint21-no-guest.conf
    systemctl is-active --quiet lightdm.service && [[ -d $dir && ! -L $dir ]] ||
        { review 'Expected active LightDM and its local configuration directory.'; return 1; }
    guest_policy_ok() {
        awk '
        /^\[/ {seat=($0 ~ /^\[Seat:/); wildcard=($0=="[Seat:*]")}
        seat && /(^|[[:blank:]])(allow-guest|autologin-guest)=/ {
            if ($0 !~ /=false[[:blank:]]*$/) bad=1
            if (wildcard && /(^|[[:blank:]])allow-guest=false[[:blank:]]*$/) disabled=1
        }
        END {exit (!disabled || bad)}' <<<"$1"
    }
    effective=$(lightdm --show-config 2>&1) || { review 'Could not read effective LightDM config.'; return 1; }
    if guest_policy_ok "$effective"; then ok 'Effective guest login policy already disables guests.'; return; fi
    [[ ! -e $file && ! -L $file ]] || { review 'Existing guest policy needs local inspection.'; return 1; }
    printf '[Seat:*]\nallow-guest=false\nautologin-guest=false\n' >"$backup/lightdm-no-guest.conf"
    install -m 0644 "$backup/lightdm-no-guest.conf" "$file" ||
        { review 'Could not install the LightDM guest configuration.'; return 1; }
    if effective=$(lightdm --show-config 2>&1) && guest_policy_ok "$effective"; then
        ok 'Verified the configured LightDM guest policy. Takes effect at the next normal LightDM start.'
    else
        cmp -s "$file" "$backup/lightdm-no-guest.conf" && rm -f "$file"
        review 'LightDM has another guest setting or validation failed. Inspect locally.'
    fi
}

kernel_values() {
    local key value old file=/etc/sysctl.d/99-mint21-checklist.conf
    local -a keys=(kernel.randomize_va_space kernel.dmesg_restrict kernel.kptr_restrict fs.suid_dumpable net.ipv4.tcp_syncookies)
    local -a values=(2 1 2 0 1)
    local -a baseline=()
    local i j
    : >"$backup/sysctl.desired"
    : >"$backup/sysctl.before"
    for i in "${!keys[@]}"; do
        key=${keys[i]}
        value=${values[i]}
        old=$(sysctl -n "$key" 2>/dev/null) && [[ $old =~ ^[0-9]+$ ]] ||
            { review "Could not read $key."; return 1; }
        baseline+=("$old")
        printf '%s = %s\n' "$key" "$value" >>"$backup/sysctl.desired"
        printf '%s = %s\n' "$key" "$old" >>"$backup/sysctl.before"
    done
    if [[ -e $file || -L $file ]]; then
        [[ -f $file && ! -L $file ]] && cmp -s "$file" "$backup/sysctl.desired" ||
            { review 'An existing managed sysctl file differs. Inspect locally.'; return 1; }
    fi
    for i in "${!keys[@]}"; do
        key=${keys[i]}
        value=${values[i]}
        if ! sysctl -w "$key=$value" >>"$backup/sysctl.log" 2>&1 ||
            [[ $(sysctl -n "$key" 2>/dev/null) != "$value" ]]; then
            for ((j=i; j>=0; j--)); do
                sysctl -w "${keys[j]}=${baseline[j]}" >>"$backup/sysctl.log" 2>&1 || :
            done
            review 'A kernel setting failed verification. See the private sysctl log and baseline.'
            return 1
        fi
    done
    if [[ ! -e $file ]] && ! install -m 0644 "$backup/sysctl.desired" "$file"; then
        sysctl -p "$backup/sysctl.before" >>"$backup/sysctl.log" 2>&1 || :
        review 'Could not persist the kernel settings.'
        return 1
    fi
    ok 'Verified live ASLR, dmesg and pointer restrictions, dump policy, and SYN cookies. Check overrides after the next boot.'
}

wiki_code() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null
}

firewall() {
    local baseline outcome port ssh_effective
    local -a ports=(80)
    command -v ufw >/dev/null && command -v curl >/dev/null &&
        systemctl is-active --quiet apache2.service ||
        { review 'UFW, curl, Apache, or a working wiki baseline is unavailable.'; return 1; }
    baseline=$(wiki_code) && [[ $baseline =~ ^[23][0-9][0-9]$ ]] ||
        { review 'The wiki did not return HTTP 2xx/3xx before the firewall check.'; return 1; }
    outcome=$(ufw status verbose 2>/dev/null) ||
        { review 'Could not read UFW state.'; return 1; }
    if grep -Fxq 'Status: active' <<<"$outcome"; then
        if grep -Eq '^Default: (deny|reject) \(incoming\), allow \(outgoing\)' <<<"$outcome"; then
            ok 'UFW is already active with the expected default policies. Review existing exceptions locally.'
        else review 'UFW is active with custom defaults. Review the rules locally.'; fi
        return
    fi
    grep -Fxq 'Status: inactive' <<<"$outcome" ||
        { review 'UFW status was neither active nor inactive.'; return 1; }
    if ss -Hltnp 2>/dev/null | awk '$4 ~ /:443$/ && /"apache2"/ {found=1} END {exit !found}'; then
        ports+=(443)
    fi
    if systemctl is-active --quiet ssh.service; then
        ssh_effective=$(/usr/sbin/sshd -T 2>/dev/null) ||
            { review 'Could not verify current SSH ports before enabling UFW.'; return 1; }
        mapfile -t ssh_ports < <(awk '$1=="port" && $2~/^[0-9]+$/ {print $2}' <<<"$ssh_effective")
        (( ${#ssh_ports[@]} )) || { review 'No SSH port was resolved.'; return 1; }
        ports+=("${ssh_ports[@]}")
    fi
    cp -a /etc/ufw "$backup/ufw" && cp -a /etc/default/ufw "$backup/ufw.defaults" ||
        { review 'Could not back up firewall configuration.'; return 1; }

    apply_ufw() {
        for port in "${ports[@]}"; do ufw insert 1 allow "$port/tcp" || return 1; done
        ufw default deny incoming && ufw default allow outgoing && ufw --force enable
    }
    if apply_ufw >"$backup/ufw.log" 2>&1 &&
        outcome=$(ufw status verbose 2>/dev/null) &&
        grep -Fxq 'Status: active' <<<"$outcome" &&
        grep -Eq '^Default: deny \(incoming\), allow \(outgoing\)' <<<"$outcome" &&
        [[ $(wiki_code) == "$baseline" ]]; then
        ok 'Enabled UFW with inbound deny and outbound allow. Allowed wiki web ports and active SSH ports first.'
        echo 'LOCAL   Verify wiki access from an authorized client and review any existing firewall exceptions.'
        return 0
    fi
    if ufw disable >>"$backup/ufw.log" 2>&1 &&
        cp -a "$backup/ufw/." /etc/ufw/ && cp -a "$backup/ufw.defaults" /etc/default/ufw; then
        review 'Firewall or wiki validation failed. Restored the prior inactive configuration.'
    else review 'Firewall rollback needs attention. See the private backup and log.'; fi
}

chromium_default() {
    local current
    current=$(readlink -f /etc/alternatives/x-www-browser 2>/dev/null) || current=''
    if [[ $current == /usr/bin/chromium ]]; then ok 'System browser alternative is Chromium.'; return; fi
    [[ -x /usr/bin/chromium ]] &&
        update-alternatives --list x-www-browser 2>/dev/null | grep -Fx '/usr/bin/chromium' >/dev/null ||
        { review 'Official Chromium is not registered in the system browser alternatives.'; return 1; }
    update-alternatives --query x-www-browser >"$backup/browser-alternative" 2>/dev/null &&
        update-alternatives --set x-www-browser /usr/bin/chromium >/dev/null 2>&1 &&
        [[ $(readlink -f /etc/alternatives/x-www-browser) == /usr/bin/chromium ]] ||
        { review 'Chromium browser alternative did not verify.'; return 1; }
    ok 'Verified Chromium as the system browser alternative. Desktop profile defaults are separate.'
}

run_check 'Shadow permissions' shadow_permissions
run_check 'Password aging defaults' password_defaults
run_check 'LightDM guest login' guest_login
run_check 'Kernel protections' kernel_values
run_check 'UFW and the internal wiki' firewall
run_check 'System browser alternative' chromium_default

printf '\n== Final checks ==\n'
passwd -S root 2>/dev/null | awk '$1=="root" && $2=="L"{verified=1} END{exit !verified}' &&
    ok 'Root password locked.'
if /usr/sbin/sshd -T 2>/dev/null | grep -Fx 'permitrootlogin no' >/dev/null; then ok 'Global root SSH login denied.'; fi
systemctl is-active --quiet apache2.service && ok 'Apache active.'
systemctl is-active --quiet lightdm.service && ok 'LightDM active.'
printf 'Automated steps requiring review: %s\n' "$findings"
cat <<'LOCAL_REVIEW'
LOCAL   Verify the desktop scoring report, account access, and a wiki document.
LOCAL   Inspect the Python listener's persistence and the two unlisted accounts before containment or removal.
LOCAL   Review services and scheduled tasks, prohibited files and packages, and any evidence still needed.
LOCAL   Confirm official APT origins, the Chromium upgrade plan, desktop browser defaults, and automatic updates.
LOCAL   Review existing-account aging, password resets, PAM, firewall exceptions, and routing on the VM.
LOCAL_REVIEW
