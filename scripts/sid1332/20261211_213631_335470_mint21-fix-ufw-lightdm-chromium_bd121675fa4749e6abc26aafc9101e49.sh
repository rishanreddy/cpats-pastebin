#!/usr/bin/env bash
# Arc Foundry Mint 21. Verify independent UFW, LightDM, and Chromium fixes.
set -u -o pipefail
export LC_ALL=C
umask 077
if (( EUID != 0 )) || ! grep -Exq 'ID="?linuxmint"?' /etc/os-release ||
    ! grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release; then
    echo 'Run as root on the Mint 21 VM.'
    exit 2
fi
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
backup=$(mktemp -d /root/mint21-three-fixes.XXXXXXXX) || exit 2
printf 'Private backups and logs: %s\n' "$backup"
review() { printf 'REVIEW  %s\n' "$*"; return 1; }

wiki_status() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null
}
ssh_ports() {
    local settings
    settings=$(/usr/sbin/sshd -T 2>/dev/null) || return 1
    awk '$1=="port" && $2~/^[0-9]+$/ {print $2; found=1} END{exit !found}' <<<"$settings"
}

apply_firewall() {
    local port
    for port in "${ports[@]}"; do ufw allow "$port/tcp" || return 1; done
    ufw default deny incoming && ufw default allow outgoing && ufw --force enable
}
firewall() {
    local status rules baseline ssh_port_list
    local -a ports=(80)
    status=$(ufw status verbose 2>/dev/null) || { review 'UFW is unavailable.'; return 1; }
    if grep -Fxq 'Status: active' <<<"$status"; then
        if grep -Eq '^Default: deny \(incoming\), allow \(outgoing\)' <<<"$status"; then
            echo 'OK      UFW already active with deny incoming and allow outgoing.'
        else review 'Existing active firewall uses different default policies.'; fi
        return
    fi
    grep -Fxq 'Status: inactive' <<<"$status" && systemctl is-active --quiet apache2.service ||
        { review 'Expected inactive UFW and a running Apache.'; return 1; }
    baseline=$(wiki_status) && [[ $baseline == 200 ]] ||
        { review 'Expected local wiki to return HTTP 200 before enabling the firewall.'; return 1; }
    rules=$(ufw show added 2>/dev/null) || { review 'Could not read saved firewall rules.'; return 1; }
    if grep -Eq '^ufw[[:blank:]]+(deny|reject|limit)([[:blank:]]|$)' <<<"$rules"; then
        review 'Saved firewall rules include a denial or limit. Check order locally before enabling.'
        return 1
    fi
    if ss -Hltnp 2>/dev/null | awk '$4 ~ /:443$/ && /"apache2"/ {found=1} END {exit !found}'; then ports+=(443); fi
    if systemctl is-active --quiet ssh.service; then
        ssh_port_list=$(ssh_ports) || { review 'Could not determine SSH listener ports.'; return 1; }
        while IFS= read -r port; do ports+=("$port"); done <<<"$ssh_port_list"
    fi
    cp -a /etc/ufw "$backup/ufw" && cp -a /etc/default/ufw "$backup/ufw.defaults" ||
        { review 'Could not back up UFW files.'; return 1; }
    if apply_firewall >"$backup/ufw.log" 2>&1 && status=$(ufw status verbose 2>/dev/null) &&
        grep -Fxq 'Status: active' <<<"$status" &&
        grep -Eq '^Default: deny \(incoming\), allow \(outgoing\)' <<<"$status" &&
        [[ $(wiki_status) == "$baseline" ]]; then
        echo 'OK      UFW active with deny incoming and allow outgoing. Allowed wiki and current SSH ports first. Local wiki returned HTTP 200.'
        return
    fi
    if ufw disable >>"$backup/ufw.log" 2>&1 &&
        cp -a "$backup/ufw/." /etc/ufw/ && cp -a "$backup/ufw.defaults" /etc/default/ufw; then
        review 'UFW validation failed. Restored the prior inactive state. See the private UFW log.'
    else review 'UFW rollback needs local attention. See the private UFW log.'; fi
}

guest_disabled() {
    awk '
        /^[[:blank:]]*\[/ {seat=($0 ~ /\[Seat:/)}
        seat && /(^|[[:blank:]])allow-guest[[:blank:]]*=/ {
            if ($0 ~ /=false[[:blank:]]*$/) found=1
            else bad=1
        }
        END {exit (!found || bad)}
    ' <<<"$1"
}
lightdm_guest() {
    local config=/etc/lightdm/lightdm.conf effective stage
    [[ -f $config && ! -L $config ]] && systemctl is-active --quiet lightdm.service ||
        { review 'Expected a regular LightDM main config and active service.'; return 1; }
    effective=$(lightdm --show-config 2>&1) || { review 'Could not read the effective LightDM config.'; return 1; }
    if guest_disabled "$effective"; then echo 'OK      Guest access is already disabled.'; return; fi
    cp -a "$config" "$backup/lightdm.conf" || return 1
    stage=$(mktemp /etc/lightdm/.mint21-guest.XXXXXXXX) || return 1
    if ! cp -a "$backup/lightdm.conf" "$stage" ||
        ! awk '
            /^[[:blank:]]*\[/ {seat=($0 ~ /^[[:blank:]]*\[Seat:\*\][[:blank:]]*$/)}
            seat && /^[[:blank:]]*allow-guest[[:blank:]]*=/ {print "allow-guest=false"; changed++; next}
            {print}
            END {exit changed!=1}
        ' "$backup/lightdm.conf" >"$stage" ||
        ! cmp -s "$config" "$backup/lightdm.conf" || ! mv -fT "$stage" "$config"; then
        rm -f "$stage"
        review 'Expected one explicit wildcard seat guest rule in the main LightDM configuration.'
        return 1
    fi
    if effective=$(lightdm --show-config 2>&1) && guest_disabled "$effective"; then
        echo 'OK      Validated guest access disabled in LightDM. The setting takes effect at its next normal start.'
    else
        cp -a "$backup/lightdm.conf" "$stage" && mv -fT "$stage" "$config"
        review 'Effective guest policy failed validation. Check the main LightDM config locally.'
    fi
}
chromium_default() {
    local binary=/usr/bin/chromium ownership
    ownership=$(dpkg-query -S "$binary" 2>/dev/null) ||
        { review 'Could not verify Chromium package ownership.'; return 1; }
    [[ -x $binary && $ownership == "chromium: $binary" ]] ||
        { review 'Expected the installed Mint Chromium binary.'; return 1; }
    if [[ $(readlink -f /etc/alternatives/x-www-browser 2>/dev/null) == "$binary" ]]; then
        echo 'OK      Chromium is already the system browser alternative.'
        return
    fi
    update-alternatives --query x-www-browser >"$backup/x-www-browser.before" 2>/dev/null || :
    if ! update-alternatives --list x-www-browser 2>/dev/null | grep -Fx "$binary" >/dev/null; then
        update-alternatives --install /usr/bin/x-www-browser x-www-browser "$binary" 40 >>"$backup/browser.log" 2>&1 ||
            { review 'Could not register the Chromium browser alternative.'; return 1; }
    fi
    if update-alternatives --set x-www-browser "$binary" >>"$backup/browser.log" 2>&1 &&
        [[ $(readlink -f /etc/alternatives/x-www-browser) == "$binary" ]]; then
        echo 'OK      Registered and verified Chromium as the system browser alternative.'
        echo 'LOCAL   Verify desktop HTTP and HTTPS handlers for users with personal overrides.'
    else review 'Could not verify the browser alternative. See private browser diagnostics.'; fi
}
failed=0
firewall || ((failed+=1))
lightdm_guest || ((failed+=1))
chromium_default || ((failed+=1))
printf 'Steps requiring review: %s\n' "$failed"
(( failed == 0 ))
