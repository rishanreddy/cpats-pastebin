#!/usr/bin/env bash
# Arc Foundry Mint 21. Disable Apache TRACE and remove the unused exact SSH allow rule.
set -uo pipefail
export LC_ALL=C
umask 077
review() { printf 'REVIEW  %s\n' "$*"; return 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
backup=$(mktemp -d /root/mint21-trace-firewall.XXXXXXXX) || exit 2
printf 'Private recovery and validation files: %s\n' "$backup"
wiki_ok() {
    local status
    status=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null) || return 1
    [[ $status == 200 ]] && systemctl is-active --quiet apache2.service
}
disable_trace() {
    local includes config stage
    local -a loaded=() targets=()
    wiki_ok && apache2ctl configtest >/dev/null 2>&1 ||
        { review 'Apache baseline failed.'; return 1; }
    includes=$(apache2ctl -t -D DUMP_INCLUDES 2>/dev/null) ||
        { review 'Could not read the Apache include list.'; return 1; }
    mapfile -t loaded < <(awk '$NF ~ /^\/etc\/apache2\/[a-zA-Z0-9._\/-]+$/ && !seen[$NF]++ {print $NF}' <<<"$includes")
    (( ${#loaded[@]} )) || { review 'No Apache include paths matched the expected layout.'; return 1; }
    mapfile -t targets < <(awk 'tolower($1)=="traceenable" && tolower($2)!="off" {print FILENAME}' "${loaded[@]}")
    if (( ${#targets[@]} != 1 )); then
        review 'Expected exactly one active TRACE directive to change.'
        return 1
    fi
    config=$(readlink -e -- "${targets[0]}") || return 1
    [[ $config =~ ^/etc/apache2/[a-zA-Z0-9._/-]+$ && -f $config && $(stat -c %u "$config") == 0 ]] ||
        { review 'Apache TRACE directive points outside the expected root-owned config.'; return 1; }
    cp -a "$config" "$backup/apache.before" || return 1
    printf '%s\n' "$config" >"$backup/apache.path"
    stage=$(mktemp "${config%/*}/.mint21-trace.XXXXXXXX") || return 1
    if ! cp -a "$config" "$stage" ||
        ! awk '
            tolower($1)=="traceenable" && tolower($2)=="on" {
                if (depth != 0 || NF!=2) {bad=1; exit 1}
                print "TraceEnable Off"; changed++; next
            }
            /^[[:space:]]*<\// {depth--}
            /^[[:space:]]*<[^/]/ {depth++}
            {print}
            END {exit(bad || changed != 1)}
        ' "$backup/apache.before" >"$stage" ||
        ! cmp -s "$config" "$backup/apache.before" ||
        ! cp -a "$stage" "$backup/apache.after" ||
        ! mv -fT "$stage" "$config"; then
        rm -f -- "$stage"
        review 'The active TRACE setting was not a single unambiguous global directive.'
        return 1
    fi
    if apache2ctl configtest >"$backup/apache.log" 2>&1 &&
        systemctl reload apache2.service >>"$backup/apache.log" 2>&1 &&
        wiki_ok &&
        awk 'tolower($1)=="traceenable" {if(tolower($2)!="off") bad=1; else off=1} END {exit(bad || !off)}' "${loaded[@]}"; then
        echo 'OK      TraceEnable Off verified after Apache reload. Wiki returns HTTP 200.'
        return 0
    fi
    if cmp -s "$config" "$backup/apache.after" &&
        cp -a "$backup/apache.before" "$stage" && mv -fT "$stage" "$config" &&
        apache2ctl configtest >>"$backup/apache.log" 2>&1 &&
        systemctl reload apache2.service >>"$backup/apache.log" 2>&1 && wiki_ok; then
        review 'Apache TRACE validation failed. Prior config restored.'
    else review 'Apache rollback needs local attention.'; fi
}
close_ssh_rule() {
    local status rules listeners
    status=$(ufw status 2>/dev/null) && grep -Fxq 'Status: active' <<<"$status" && wiki_ok ||
        { review 'Expected active UFW and a healthy wiki before removing the rule.'; return 1; }
    listeners=$(ss -Hltnp 2>/dev/null) || return 1
    if systemctl is-active --quiet ssh.service || systemctl is-active --quiet ssh.socket ||
        awk '$4~/:22$/ || /"sshd"/ {found=1} END{exit !found}' <<<"$listeners"; then
        review 'SSH or a TCP 22 listener is active.'
        return 1
    fi
    rules=$(ufw show added 2>/dev/null) || return 1
    if ! grep -Fxq 'ufw allow 22/tcp' <<<"$rules"; then
        echo 'OK      Exact UFW allow rule for TCP 22 already absent.'
        return 0
    fi
    cp -a /etc/ufw "$backup/ufw.before" || return 1
    if ufw --force delete allow 22/tcp >"$backup/ufw.log" 2>&1 &&
        rules=$(ufw show added 2>/dev/null) &&
        ! grep -Fxq 'ufw allow 22/tcp' <<<"$rules" &&
        status=$(ufw status 2>/dev/null) && grep -Fxq 'Status: active' <<<"$status" && wiki_ok; then
        echo 'OK      Removed exact TCP 22 allow rule. UFW remains active and wiki returns HTTP 200.'
        return 0
    fi
    if ufw allow 22/tcp >>"$backup/ufw.log" 2>&1 && wiki_ok; then
        review 'Firewall validation failed. Restored the TCP 22 allow rule.'
    else review 'Firewall rollback needs local attention.'; fi
}
failed=0
disable_trace || failed=1
close_ssh_rule || failed=1
exit "$failed"
