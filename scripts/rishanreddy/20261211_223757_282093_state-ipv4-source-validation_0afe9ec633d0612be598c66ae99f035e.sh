#!/usr/bin/env bash
# Approved: disable IPv4 source routing and enable strict reverse-path filtering.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/sysctl.conf
begin='# BEGIN AFA IPv4 source validation'
end='# END AFA IPv4 source validation'
keys=()
values=()
backup=''
temp=''
runtime_changed=false
file_changed=false
verified=false

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? restored=true
    trap - EXIT
    set +e
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )) && [[ "$verified" == false && -n "$backup" ]]; then
        if [[ "$file_changed" == true ]]; then
            if cmp -s "$config" "$backup/sysctl.conf.staged"; then
                temp=$(mktemp /etc/.afa-source-restore.XXXXXXXX)
                if [[ -z "$temp" ]] || ! cp -a -- "$backup/sysctl.conf.before" "$temp" ||
                    ! mv -fT -- "$temp" "$config"; then
                    restored=false
                    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
                fi
            else
                restored=false
            fi
        fi
        if [[ "$runtime_changed" == true ]]; then
            sysctl -p "$backup/runtime.before" > "$backup/rollback.log" 2>&1 || restored=false
        fi
        if [[ "$restored" == false ]]; then printf 'Network rollback needs review.\n' >&2; fi
        printf 'Private backup: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service port listening
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
    for port in 22 25; do
        listening=$(ss -H -ltn "sport = :$port")
        [[ -n "$listening" ]] || fail "TCP $port is not listening."
    done
}

check_routing() {
    local link
    [[ "$(sysctl -n net.ipv4.ip_forward)" == 0 ]] || fail 'IPv4 forwarding is enabled.'
    ip -4 rule show | awk '
        $1=="0:" && $2=="from" && $3=="all" && $4=="lookup" && $5=="local" { local_rule++; next }
        $1=="32766:" && $2=="from" && $3=="all" && $4=="lookup" && $5=="main" { main_rule++; next }
        $1=="32767:" && $2=="from" && $3=="all" && $4=="lookup" && $5=="default" { default_rule++; next }
        { unexpected++ }
        END { exit !(local_rule==1 && main_rule==1 && default_rule==1 && !unexpected) }
    ' || fail 'Custom IPv4 routing policy requires review before enabling strict filtering.'
    link=$(ip -o -4 route show table main scope link | awk '
        $1 ~ /\/[0-9]+$/ {
            if ($1 !~ /^(10\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]+\.[0-9]+\/24$/ ||
                $2!="dev" || / linkdown([[:space:]]|$)/) unexpected=1
            else { found++; iface=$3 }
        }
        END { if (found!=1 || unexpected) exit 1; print iface }
    ') || fail 'The host no longer has the reviewed single private IPv4 network.'
    ip -o -4 route show default | awk -v link="$link" '
        $1=="default" {
            defaults++
            for(i=1;i<NF;i++) if ($i=="dev" && $(i+1)==link) matching++
        }
        END { exit !(defaults==1 && matching==1) }
    ' || fail 'The IPv4 default route is not on the expected interface.'
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$config" && ! -L "$config" && -O "$config" &&
   "$(readlink -f /etc/sysctl.d/99-sysctl.conf)" == "$config" ]] ||
    fail 'Unexpected sysctl.conf or boot-time link.'
check_routing
check_services
for directory in /proc/sys/net/ipv4/conf/*; do
    [[ -d "$directory" ]] || continue
    iface="${directory##*/}"
    [[ "$iface" =~ ^[a-zA-Z0-9_.-]+$ ]] || fail 'Unexpected IPv4 interface path.'
    keys+=("net/ipv4/conf/$iface/accept_source_route" "net/ipv4/conf/$iface/rp_filter")
    values+=(0 1)
done
(( ${#keys[@]} >= 6 )) || fail 'The IPv4 sysctl paths are incomplete.'

printf '\n===== BACK UP CURRENT AND PERSISTENT SETTINGS =====\n'
backup=$(mktemp -d /root/afa-state-source-validation.XXXXXXXX)
cp -a "$config" "$backup/sysctl.conf.before"
printf 'Private backup: %s\n' "$backup"
for key in "${keys[@]}"; do
    current=$(sysctl -n "$key")
    [[ "$current" =~ ^[0-2]$ ]] || fail "Unexpected current sysctl value: $key"
    printf '%s = %s\n' "$key" "$current"
done > "$backup/runtime.before"
awk -v begin="$begin" -v end="$end" '
    $0==begin { if (seen++ || inside) bad=1; inside=1; next }
    $0==end { if (!inside) bad=1; inside=0; next }
    !inside { print }
    END { exit (bad || inside) }
' "$backup/sysctl.conf.before" > "$backup/sysctl.conf.staged" ||
    fail 'The existing IPv4 source-validation block is malformed.'
{
    printf '%s\n' "$begin"
    for index in "${!keys[@]}"; do
        printf '%s = %s\n' "${keys[index]}" "${values[index]}"
    done
    printf '%s\n' "$end"
} >> "$backup/sysctl.conf.staged"

printf '\n===== APPLY AND VERIFY THE APPROVED IPV4 POLICY =====\n'
runtime_changed=true
for index in "${!keys[@]}"; do
    if [[ "$(sysctl -n "${keys[index]}")" != "${values[index]}" ]]; then
        sysctl -w "${keys[index]}=${values[index]}" >> "$backup/apply.log" 2>&1 ||
            fail "Could not set ${keys[index]}."
    fi
    [[ "$(sysctl -n "${keys[index]}")" == "${values[index]}" ]] ||
        fail "Could not verify ${keys[index]}."
done
check_routing
check_services
temp=$(mktemp /etc/.afa-source-validation.XXXXXXXX)
cp -a "$backup/sysctl.conf.before" "$temp"
cat "$backup/sysctl.conf.staged" > "$temp"
cmp -s "$config" "$backup/sysctl.conf.before" || fail 'sysctl.conf changed during staging.'
mv -fT -- "$temp" "$config"
file_changed=true
temp=''
cmp -s "$config" "$backup/sysctl.conf.staged" || fail 'Persistent settings failed verification.'
verified=true
printf 'IPv4 source routing is disabled and strict reverse-path filtering is enabled on current and new interfaces.\n'
printf 'IPv4 routing remains unchanged; SSH, Postfix, GDM, CCS Client and UFW are active.\n'
printf 'Undo: restore sysctl.conf.before and load runtime.before from %s.\n' "$backup"
