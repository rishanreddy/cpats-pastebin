#!/usr/bin/env bash
# Approved: TCP SYN cookies, no sending IPv4 redirects, and kernel pointer restriction.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/sysctl.conf
begin='# BEGIN AFA approved kernel settings'
end='# END AFA approved kernel settings'
keys=(net.ipv4.tcp_syncookies kernel.kptr_restrict)
values=(1 2)
original=()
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
                temp=$(mktemp /etc/.afa-sysctl-restore.XXXXXXXX)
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
        if [[ "$restored" == false ]]; then printf 'Kernel-settings rollback needs review.\n' >&2; fi
        printf 'Private backup: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
    for port in 22 25; do
        local listening
        listening=$(ss -H -ltn "sport = :$port")
        [[ -n "$listening" ]] || fail "TCP $port is not listening."
    done
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$config" && ! -L "$config" && -O "$config" ]] || fail 'Unexpected sysctl.conf file.'
[[ "$(readlink -f /etc/sysctl.d/99-sysctl.conf)" == "$config" ]] ||
    fail 'Could not confirm the expected Debian boot-time sysctl.conf link.'
check_services
[[ "$(sysctl -n net.ipv4.ip_forward)" == 0 && "$(sysctl -n net.ipv6.conf.all.forwarding)" == 0 ]] ||
    fail 'Forwarding is enabled; review this host’s routing role first.'
for entry in /proc/sys/net/ipv4/conf/*; do
    [[ -d "$entry" ]] || continue
    iface="${entry##*/}"
    [[ "$iface" =~ ^[a-zA-Z0-9_.-]+$ ]] || fail 'Unexpected IPv4 configuration path.'
    keys+=("net/ipv4/conf/$iface/send_redirects")
    values+=(0)
done
for index in "${!keys[@]}"; do
    value=$(sysctl -n "${keys[index]}")
    [[ "$value" =~ ^[0-9]+$ ]] || fail "Unexpected current sysctl value: ${keys[index]}"
    original+=("$value")
    if (( index == 0 && value > 1 )); then values[index]="$value"; fi
done

printf '\n===== BACK UP AND STAGE THE PERSISTENT SETTINGS =====\n'
backup=$(mktemp -d /root/afa-state-kernel.XXXXXXXX)
cp -a -- "$config" "$backup/sysctl.conf.before"
printf 'Private backup: %s\n' "$backup"
for index in "${!keys[@]}"; do
    printf '%s = %s\n' "${keys[index]}" "${original[index]}"
done > "$backup/runtime.before"
awk -v begin="$begin" -v end="$end" '
    $0==begin { if (seen++ || inside) bad=1; inside=1; next }
    $0==end { if (!inside) bad=1; inside=0; next }
    !inside { print }
    END { exit (inside || bad) }
' "$backup/sysctl.conf.before" > "$backup/sysctl.conf.staged" ||
    fail 'The existing managed sysctl block is malformed.'
{
    printf '%s\n' "$begin"
    for index in "${!keys[@]}"; do
        printf '%s = %s\n' "${keys[index]}" "${values[index]}"
    done
    printf '%s\n' "$end"
} >> "$backup/sysctl.conf.staged"

printf '\n===== APPLY AND VERIFY ONLY THE APPROVED SETTINGS =====\n'
runtime_changed=true
for index in "${!keys[@]}"; do
    if [[ "$(sysctl -n "${keys[index]}")" != "${values[index]}" ]]; then
        sysctl -w "${keys[index]}=${values[index]}" >> "$backup/apply.log" 2>&1 ||
            fail "Could not set ${keys[index]}."
    fi
    [[ "$(sysctl -n "${keys[index]}")" == "${values[index]}" ]] ||
        fail "Could not verify ${keys[index]}."
done
check_services
if ! cmp -s "$backup/sysctl.conf.before" "$backup/sysctl.conf.staged"; then
    temp=$(mktemp /etc/.afa-sysctl.XXXXXXXX)
    cp -a -- "$backup/sysctl.conf.before" "$temp"
    cat "$backup/sysctl.conf.staged" > "$temp"
    cmp -s "$config" "$backup/sysctl.conf.before" || fail 'sysctl.conf changed during staging.'
    mv -fT -- "$temp" "$config"
    file_changed=true
    temp=''
fi
cmp -s "$config" "$backup/sysctl.conf.staged" || fail 'Persistent kernel configuration did not match the staged file.'
verified=true
printf 'TCP SYN cookies are enabled, kernel pointers are restricted, and IPv4 redirect sending is disabled for current and new interfaces.\n'
printf 'SSH, Postfix, UFW, GDM and CCS Client are active. Defaults persist via the Debian sysctl.conf boot link.\n'
printf 'Undo: restore sysctl.conf.before and load runtime.before from %s.\n' "$backup"
