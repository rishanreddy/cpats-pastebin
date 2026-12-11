#!/usr/bin/env bash
# Approved UFW-only batch: keep SSH on TCP 22, allow SMTP from the same private
# subnet trusted by Postfix, deny other inbound traffic and allow outbound.
set -Eeuo pipefail
export LC_ALL=C
umask 077

backup=''
firewall_changed=false
unit_before=''

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? restored=true state
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ "$firewall_changed" == true ]]; then
        ufw --force disable >> "$backup/rollback.log" 2>&1 || restored=false
        if [[ -d "$backup/config.before" ]]; then
            cp -a -- "$backup/config.before/." /etc/ufw/ >> "$backup/rollback.log" 2>&1 || restored=false
            cp -a -- "$backup/default-ufw.before" /etc/default/ufw >> "$backup/rollback.log" 2>&1 || restored=false
        fi
        if [[ "$unit_before" != enabled ]]; then
            systemctl disable ufw.service >> "$backup/rollback.log" 2>&1 || restored=false
        fi
        if [[ -s "$backup/iptables.before" ]]; then
            iptables-restore < "$backup/iptables.before" >> "$backup/rollback.log" 2>&1 || restored=false
        fi
        if [[ -s "$backup/ip6tables.before" ]]; then
            ip6tables-restore < "$backup/ip6tables.before" >> "$backup/rollback.log" 2>&1 || restored=false
        fi
        state=$(ufw status 2>> "$backup/rollback.log")
        if [[ "$restored" == true && "$state" == *'Status: inactive'* ]]; then
            printf 'UFW was disabled and the saved firewall settings were restored.\n' >&2
        else
            printf 'Firewall rollback needs attention. Read the private rollback log on the VM.\n' >&2
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service smtp ssh
    for service in postfix@-.service ssh.service ccsclient.service gdm.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    smtp=$(ss -H -ltn 'sport = :25')
    [[ -n "$smtp" ]] || fail 'SMTP TCP 25 is not listening.'
    ssh=$(ss -H -ltnp 'sport = :22')
    [[ "$ssh" == *'"sshd"'* ]] || fail 'SSH TCP 22 is not listening.'
}

check_audit() {
    local audit
    audit=$(dpkg --audit 2>&1) || fail 'Could not audit the package database.'
    [[ -z "$audit" ]] || fail 'The package database contains incomplete operations.'
}

lan_for_smtp() {
    local lan
    lan=$(ip -o -4 route show table main scope link |
        awk '$1 ~ /^[0-9.]+\/24$/ && / proto kernel / && !/ linkdown([[:space:]]|$)/ {print $1}') || return 1
    [[ "$lan" =~ ^(10\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]+\.[0-9]+/24$ ]] || return 1
    postconf -hx mynetworks | awk -v lan="$lan" '
        { gsub(/,/, " "); for (i=1; i<=NF; i++) {
            if ($i == lan) matches++
            else if ($i != "127.0.0.0/8" && $i != "[::1]/128" && $i != "[::ffff:127.0.0.0]/104") extras++
        } }
        END { exit !(matches == 1 && !extras) }
    ' || return 1
    printf '%s\n' "$lan"
}

ufw_rules_match() {
    awk -v lan="$lan" '
        /^Status: active$/ { active=1 }
        /^Default: deny \(incoming\), allow \(outgoing\)/ { defaults=1 }
        /[[:space:]]ALLOW IN[[:space:]]/ {
            if ($1 == "22/tcp" && $2 == "ALLOW" && $4 == "Anywhere") ssh4++
            else if ($1 == "22/tcp" && $2 == "(v6)" && $3 == "ALLOW" && $5 == "Anywhere" && $6 == "(v6)") ssh6++
            else if ($1 == "25/tcp" && $2 == "ALLOW" && $4 == lan) smtp++
            else extra++
        }
        END { exit !(active && defaults && ssh4 == 1 && ssh6 == 1 && smtp == 1 && !extra) }
    ' "$1"
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
check_audit
lan=$(lan_for_smtp) || fail 'The single private /24 no longer matches Postfix trust.'
unit_before=$(systemctl is-enabled ufw.service 2>/dev/null || true)
sockets=$(ss -H -ltnp)
if ! awk '/"sshd"/ && $4 !~ /:22$/ {unexpected=1} END {exit unexpected}' <<< "$sockets"; then
    fail 'SSH also listens on another port; review before enabling UFW.'
fi
for service in nftables.service firewalld.service; do
    if systemctl is-active --quiet "$service"; then fail "Another firewall service is active: $service"; fi
done
if command -v ufw >/dev/null; then
    current=$(ufw status verbose)
    if grep -Fx 'Status: active' >/dev/null <<< "$current"; then
        if ufw_rules_match /dev/stdin <<< "$current" && systemctl is-enabled --quiet ufw.service; then
            printf 'UFW is already active, persistent, and matches the approved rules.\n'
            exit 0
        fi
        fail 'UFW is already active with an unexpected configuration.'
    fi
fi

printf '\n===== BACK UP THE EXISTING FIREWALL STATE =====\n'
backup=$(mktemp -d /root/afa-state-ufw.XXXXXXXX)
printf 'Private backup directory: %s\n' "$backup"
nft list ruleset > "$backup/nft.before" 2>"$backup/nft.stderr" ||
    fail 'Could not inspect the existing nftables ruleset.'
[[ ! -s "$backup/nft.before" ]] || fail 'An existing nftables ruleset needs review.'
for tool in iptables ip6tables; do
    if command -v "$tool-save" >/dev/null; then
        "$tool-save" > "$backup/$tool.before" 2>"$backup/$tool.stderr" ||
            fail "Could not inspect existing $tool rules."
        awk '/^-A / || /^:[^ ]+ (DROP|REJECT) / {custom=1} END {exit custom}' "$backup/$tool.before" ||
            fail "Existing $tool rules need review."
    fi
done
printf '%s\n' "$unit_before" > "$backup/unit-before"
if [[ -d /etc/ufw && -f /etc/default/ufw ]]; then
    cp -a -- /etc/ufw "$backup/config.before"
    cp -a -- /etc/default/ufw "$backup/default-ufw.before"
fi

printf '\n===== INSTALL ONLY UFW AND THE APPROVED DEPENDENCIES =====\n'
if ! command -v ufw >/dev/null; then
    plan=$(apt-get -s --no-install-recommends -o Debug::NoLocking=1 install ufw 2>"$backup/plan.stderr") ||
        fail 'UFW package simulation failed.'
    printf '%s\n' "$plan" | awk '
        /^(Remv|Purg) / {unexpected=1}
        /^Inst / && ($2 !~ /^(ufw|iptables|libip6tc2)(:[a-z0-9-]+)?$/ || $3 ~ /^\[/) {unexpected=1}
        /^Inst ufw / {ufw=1}
        END {exit !(ufw && !unexpected)}
    ' || fail 'The install plan contains an unexpected package change.'
    apt-get -o DPkg::Lock::Timeout=120 -o Acquire::Retries=1 -o Acquire::http::Timeout=20 \
        -o Acquire::https::Timeout=20 --no-install-recommends --no-remove -y install ufw \
        > "$backup/apt-install.log" 2>&1 || fail 'UFW package installation did not complete.'
fi
check_audit
[[ "$(dpkg-query -W -f='${db:Status-Status}' ufw)" == installed ]] || fail 'UFW is not installed.'
if [[ ! -d "$backup/config.before" ]]; then
    cp -a -- /etc/ufw "$backup/config.before"
    cp -a -- /etc/default/ufw "$backup/default-ufw.before"
fi
grep -Fx 'ENABLED=no' /etc/ufw/ufw.conf >/dev/null || fail 'UFW is not in the expected disabled state.'
grep -Fx 'IPV6=yes' /etc/default/ufw >/dev/null || fail 'UFW IPv6 handling is not enabled.'
ufw show added > "$backup/user-rules.before" 2>"$backup/ufw.stderr" || fail 'Could not inspect existing UFW user rules.'
if grep -E '^[[:space:]]*ufw[[:space:]]' "$backup/user-rules.before" >/dev/null; then
    fail 'There are existing staged UFW rules; review before replacing them.'
fi
[[ "$(lan_for_smtp)" == "$lan" ]] || fail 'The SMTP subnet changed during installation.'

printf '\n===== STAGE SSH AND SMTP RULES BEFORE ENABLEMENT =====\n'
firewall_changed=true
{
    ufw allow 22/tcp comment 'Preserve SSH'
    ufw allow from "$lan" to any port 25 proto tcp comment 'Internal SMTP'
    ufw default deny incoming
    ufw default allow outgoing
    ufw --force enable
    if ! systemctl is-enabled --quiet ufw.service; then systemctl enable ufw.service; fi
} > "$backup/ufw-apply.log" 2>&1

printf '\n===== VERIFY FIREWALL AND REQUIRED SERVICES =====\n'
ufw status verbose > "$backup/ufw-status.after" 2>"$backup/ufw.stderr" || fail 'Could not read active UFW status.'
ufw_rules_match "$backup/ufw-status.after" || fail 'The active firewall rules do not match the approved policy.'
grep -Fx 'ENABLED=yes' /etc/ufw/ufw.conf >/dev/null || fail 'UFW is not configured to stay enabled.'
systemctl is-enabled --quiet ufw.service || fail 'UFW is not enabled at boot.'
check_services
check_audit
firewall_changed=false
printf 'UFW is active and enabled at boot. Inbound default: deny. Outbound default: allow.\n'
printf 'SSH TCP 22 is allowed on IPv4 and IPv6. SMTP TCP 25 is allowed only from the approved private /24.\n'
printf 'SSH, Postfix, GDM and CCS Client are active. Undo: disable UFW, then restore the saved firewall configuration and boot state if needed.\n'
