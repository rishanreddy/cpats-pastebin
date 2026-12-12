#!/usr/bin/env bash
# Approved: extra sysctl settings, applied live and persisted in a managed block.
# Rolls the live values back automatically if anything fails. No reboot, no restarts.
set -Eeuo pipefail
export LC_ALL=C
umask 077

config=/etc/sysctl.conf
begin='# BEGIN AFA extra sysctl settings'
end='# END AFA extra sysctl settings'
keys=(net.ipv4.conf.all.secure_redirects net.ipv4.conf.default.secure_redirects
      net.ipv4.conf.all.log_martians net.ipv4.conf.default.log_martians
      kernel.yama.ptrace_scope net.ipv4.tcp_rfc1337)
values=(0 0 1 1 1 1)
old=()
backup=''
temp=''
runtime_changed=false
file_changed=false
verified=false
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
check_core() {
    local s
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do systemctl is-active --quiet "$s" || fail "$s is not active."; done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
}
cleanup() {
    local status=$?
    trap - EXIT
    set +e
    [[ -n $temp ]] && rm -f -- "$temp"
    if (( status != 0 )) && [[ $verified == false && -n $backup ]]; then
        if [[ $file_changed == true ]] && cmp -s "$config" "$backup/sysctl.conf.staged"; then
            temp=$(mktemp /etc/.afa-sysctl-restore.XXXXXXXX)
            cp -a -- "$backup/sysctl.conf.before" "$temp" && mv -fT -- "$temp" "$config"
        fi
        [[ $runtime_changed == true ]] && sysctl -p "$backup/runtime.before" >/dev/null 2>&1
        printf 'Rolled back. Private backup: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT

(( EUID == 0 )) || fail 'Run through the root runner.'
[[ -f $config && ! -L $config && "$(readlink -f /etc/sysctl.d/99-sysctl.conf)" == "$config" ]] || fail 'Unexpected sysctl.conf layout.'
check_core
[[ "$(sysctl -n net.ipv4.ip_forward)" == 0 ]] || fail 'IP forwarding is on; review first.'
backup=$(mktemp -d /root/afa-state-sysctl-extra.XXXXXXXX)
cp -a -- "$config" "$backup/sysctl.conf.before"
printf 'Private backup: %s\n' "$backup"
for i in "${!keys[@]}"; do
    cur=$(sysctl -n "${keys[i]}") || fail "Key unavailable: ${keys[i]}"
    [[ $cur =~ ^[0-9]+$ ]] || fail "Unexpected value for ${keys[i]}"
    old+=("$cur")
    printf '%s = %s\n' "${keys[i]}" "$cur" >> "$backup/runtime.before"
done
awk -v b="$begin" -v e="$end" '$0==b {if (seen++ || inside) bad=1; inside=1; next} $0==e {if (!inside) bad=1; inside=0; next} !inside {print} END {exit (bad || inside)}' \
    "$backup/sysctl.conf.before" > "$backup/sysctl.conf.staged" || fail 'Existing managed block is malformed.'
{ printf '%s\n' "$begin"; for i in "${!keys[@]}"; do printf '%s = %s\n' "${keys[i]}" "${values[i]}"; done; printf '%s\n' "$end"; } >> "$backup/sysctl.conf.staged"

runtime_changed=true
for i in "${!keys[@]}"; do
    sysctl -w "${keys[i]}=${values[i]}" >> "$backup/apply.log" 2>&1 || fail "Could not set ${keys[i]}."
    [[ "$(sysctl -n "${keys[i]}")" == "${values[i]}" ]] || fail "Could not verify ${keys[i]}."
done
check_core
cmp -s "$config" "$backup/sysctl.conf.before" || fail 'sysctl.conf changed during staging.'
temp=$(mktemp /etc/.afa-sysctl.XXXXXXXX)
cp -a -- "$config" "$temp"; cat "$backup/sysctl.conf.staged" > "$temp"; mv -fT -- "$temp" "$config"; temp=''
file_changed=true
cmp -s "$config" "$backup/sysctl.conf.staged" || fail 'Persistent file did not match the staged file.'
verified=true
printf 'Applied and persisted:\n'
for i in "${!keys[@]}"; do printf '  %s = %s (was %s)\n' "${keys[i]}" "$(sysctl -n "${keys[i]}")" "${old[i]}"; done
printf 'Required services and UFW remain active. Undo: restore %s/sysctl.conf.before and run sysctl -p %s/runtime.before\n' "$backup" "$backup"
