#!/usr/bin/env bash
# Read-only incident response. Inspect the source for live Python socket owners.
# Output contains PID, transport/port and literal variable names, never values or argv.
set -u
export LC_ALL=C

# Recognize literal writes in Python tokens. Comments and quoted examples are
# skipped. Dynamic keys, wrappers and imported modules may require local review.
scan_source() {
    awk '
    function identifier(s) { return s ~ /^[A-Za-z_][A-Za-z0-9_]*$/ && length(s)<=128 }
    function token(t,v,    key,method) {
        if (a=="environ" && b=="[" && c=="STR" && d=="]" && t=="=") {
            key=cv; method="environ assignment"
        } else if ((b=="putenv" || b=="setdefault") && c=="(" && d=="STR" && t==",") {
            if (b=="putenv" || (prev=="environ" && a==".")) {
                key=dv; method=(b=="putenv" ? "putenv call" : "environ.setdefault call")
            }
        } else if (prev=="environ" && a=="." && b=="update" && c=="(" && identifier(d) && t=="=") {
            key=d; method="environ.update keyword"
        } else if (old=="environ" && prev=="." && a=="update" && b=="(" && c=="{" && d=="STR" && t==":") {
            key=dv; method="environ.update dictionary"
        }
        if (identifier(key) && !seen[key,method]++) print key " (" method ")"
        old=prev; prev=a; a=b; b=c; c=d; d=t; cv=dv; dv=v
    }
    BEGIN {sq=sprintf("%c",39)}
    {
        s=$0
        while (length(s)) {
            ch=substr(s,1,1)
            if (quote!="") {
                if (ch=="\\") { value="!"; s=substr(s,3); continue }
                if (substr(s,1,length(quote))==quote) {
                    s=substr(s,length(quote)+1); token("STR",value); quote=""; continue
                }
                if (length(value)<=128) value=value ch
                s=substr(s,2); continue
            }
            if (ch=="#") break
            if (ch==sq || ch=="\"") {
                quote=(substr(s,1,3)==ch ch ch ? ch ch ch : ch)
                value=(length(quote)==3 ? "!" : ""); s=substr(s,length(quote)+1); continue
            }
            if (match(s,/^[ \t\r]+/)) {s=substr(s,RLENGTH+1); continue}
            if (match(s,/^[A-Za-z_][A-Za-z0-9_]*/)) {
                word=substr(s,1,RLENGTH); s=substr(s,RLENGTH+1); token(word,""); continue
            }
            if (substr(s,1,2)=="==") {token("==",""); s=substr(s,3); continue}
            token(ch,""); s=substr(s,2)
        }
    }'
}

entrypoint() {
    local pid=$1 arg source resolved
    local -a args=()
    mapfile -d '' -t args 2>/dev/null < "/proc/$pid/cmdline" || return 1
    local i
    for ((i=1; i<${#args[@]}; i++)); do
        arg=${args[i]}
        case $arg in
            -c) (( i+1 < ${#args[@]} )) || return 1
                printf '%s\n' "${args[i+1]}" | scan_source; return ;;
            -c?*) printf '%s\n' "${arg:2}" | scan_source; return ;;
            -m|-m?*|-) return 1 ;;
            -W|-X|--check-hash-based-pycs) ((i++)); continue ;;
            --) ;;
            -*) continue ;;
            *) break ;;
        esac
    done
    (( i < ${#args[@]} )) || return 1
    case $arg in *.py|*.pyw) ;; *) return 1 ;; esac
    if [[ $arg == /* ]]; then source="/proc/$pid/root$arg"
    else source="/proc/$pid/cwd/$arg"; fi
    resolved=$(readlink -e -- "$source") || return 1
    case $resolved in /proc/*|/sys/*|/dev/*|/etc/shadow*|/etc/gshadow*) return 1 ;; *.py|*.pyw) ;; *) return 1 ;; esac
    [[ -f $resolved && -r $resolved ]] || return 1
    # Limit work on unusually large sources; never pass the source to Python.
    local size
    size=$(stat -Lc %s -- "$resolved") || return 1
    (( size <= 1048576 )) || return 1
    scan_source < "$resolved"
}

main() {
    (( EUID == 0 )) || { echo 'Run this check as root so socket ownership is visible.'; return 2; }
    command -v ss >/dev/null || { echo 'Socket inspector ss unavailable.'; return 2; }
    local sockets row proto state recv send addr peer owners pid exe port candidates key count=0
    local -A seen=()
    sockets=$(ss -H -lnutp 2>/dev/null) || { echo 'Socket ownership could not be read.'; return 2; }
    while IFS= read -r row; do
        read -r proto state recv send addr peer owners <<<"$row"
        [[ $proto == tcp || $proto == udp ]] || continue
        port=${addr##*:}
        [[ $port =~ ^[0-9]+$ ]] || continue
        while [[ $owners =~ pid=([0-9]+), ]]; do
            pid=${BASH_REMATCH[1]}; owners=${owners#*"pid=$pid,"}
            exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
            exe=${exe%" (deleted)"}
            [[ ${exe##*/} =~ ^(python|pypy)([0-9]+([.][0-9]+)*)?(d)?$ ]] || continue
            key="$pid/$proto/$port"
            [[ -z ${seen[$key]+x} ]] || continue
            seen[$key]=1
            ((count++))
            printf 'Listener PID %s, %s port %s\n' "$pid" "$proto" "$port"
            if ! candidates=$(entrypoint "$pid" 2>/dev/null); then
                echo 'Source unavailable or unsupported; inspect this PID locally.'
            elif [[ -n $candidates ]]; then
                printf 'Literal environment-write candidates:\n%s\n' "$candidates"
            else
                echo 'No supported literal environment write found in the entry point.'
            fi
        done
    done <<<"$sockets"
    if (( count == 0 )); then echo 'No identifiable Python-owned TCP listener or bound UDP socket found.'; fi
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main; fi
