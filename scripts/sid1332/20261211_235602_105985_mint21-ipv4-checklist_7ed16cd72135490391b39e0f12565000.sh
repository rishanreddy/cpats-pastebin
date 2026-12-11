#!/usr/bin/env bash
# Approved scope: IPv4 redirect/source validation and requested TCP settings. IPv6 unchanged.
set -euo pipefail
export LC_ALL=C
umask 077
(( EUID == 0 )) || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || { echo 'Another batch is running.'; exit 2; }
[[ $(ip -o link show | awk -F': ' '$2!="lo"{n++} END{print n+0}') == 1 ]] || { echo 'Multiple-interface routing needs review; no change.'; exit 2; }
[[ $(ip -4 route show default | awk 'END{print NR+0}') == 1 ]] || { echo 'Default routing differs from audited layout; no change.'; exit 2; }
if ip -4 rule show | awk '$1!="0:" && $1!="32766:" && $1!="32767:" {found=1} END{exit !found}'; then
    echo 'Custom policy routing present; strict reverse-path filtering needs review.'; exit 2
fi
health_ok() {
    local path
    systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service || return 1
    for path in / /docs/; do
        [[ $(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path") == 200 ]] || return 1
    done
    [[ $(curl -s -o /dev/null --max-time 20 -w '%{http_code}' https://raw.githubusercontent.com/rishanreddy/cpats-pastebin/main/runner.sh) == 200 ]]
}
health_ok || { echo 'Wiki or relay connectivity preflight failed; no change.'; exit 2; }
target=/etc/sysctl.d/99-zz-mint21-ipv4-checklist.conf
[[ ! -e $target && ! -L $target ]] || { echo 'Target policy already exists; review before replacing it.'; exit 2; }
backup=$(mktemp -d /root/mint21-ipv4-checklist.XXXXXXXX)
desired=$backup/desired.conf
baseline=$backup/runtime.before
cat >"$desired" <<'POLICY'
net.ipv4.ip_forward = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.tcp_max_syn_backlog = 2048
net.ipv4.tcp_synack_retries = 2
net.ipv4.tcp_syn_retries = 5
net.ipv4.tcp_syncookies = 1
POLICY
for file in /proc/sys/net/ipv4/conf/*/send_redirects /proc/sys/net/ipv4/conf/*/rp_filter; do
    [[ -f $file ]] || continue
    key=${file#/proc/sys/}; key=${key//\//.}
    [[ $key =~ ^net\.ipv4\.conf\.[a-zA-Z0-9_.-]+\.(send_redirects|rp_filter)$ ]] || { echo 'Unexpected interface key; no change.'; exit 2; }
    value=0; [[ $key != *.rp_filter ]] || value=1
    printf '%s = %s\n' "$key" "$value" >>"$desired"
done
while read -r key equals value; do
    old=$(sysctl -n "$key")
    [[ $equals == = && $old =~ ^[0-9]+$ && $value =~ ^[0-9]+$ ]] || exit 2
    printf '%s = %s\n' "$key" "$old" >>"$baseline"
done <"$desired"
created=no
rollback() {
    local rc=$?
    trap - ERR
    set +e
    if [[ $created == yes ]] && cmp -s "$target" "$desired"; then rm -- "$target"; fi
    if sysctl -p "$baseline" >"$backup/rollback.log" 2>&1; then
        echo 'Prior runtime values restored; managed policy removed when unchanged.'
    else echo 'Runtime restoration needs local administrator review.'; fi
    health_ok && echo 'Wiki and relay connectivity verify after recovery.'
    exit "$rc"
}
trap rollback ERR
install -o root -g root -m 0644 "$desired" "$target"
created=yes
sysctl -p "$target" >"$backup/apply.log" 2>&1
while read -r key equals value; do
    [[ $(sysctl -n "$key") == "$value" ]]
done <"$desired"
health_ok
cmp -s "$target" "$desired"
trap - ERR
echo 'OK IPv4 send redirects disabled on all/default/current interfaces; strict rp_filter=1 verified.'
echo 'OK IPv4 forwarding/source routing remain off; SYN backlog=2048, SYN-ACK retries=2, SYN retries=5, syncookies=1.'
echo 'OK Wiki home/docs and GitHub relay HTTP 200; Apache and LightDM active. IPv6 unchanged.'
printf 'Persistent policy: %s\nRoot-only runtime recovery: %s\n' "$target" "$baseline"
echo 'Undo as root: remove this exact policy file, then run sysctl -p against the saved runtime.before file.'
