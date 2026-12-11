#!/usr/bin/env bash
# Arc Foundry Mint 21. Contain the identified backdoor and remove three unlisted accounts.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2

authorized='pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang'
for person in $authorized; do
    getent -s files passwd "$person" >/dev/null || { echo 'Expected authorized account missing; stopped.'; exit 2; }
done
backup=$(mktemp -d /root/mint21-containment.XXXXXXXX) || exit 2
printf 'Private recovery directory: %s\n' "$backup"

review() { printf 'REVIEW  %s\n' "$*"; return 1; }
listener() { ss -H -lntp '( sport = :11762 )' 2>/dev/null; }

contain_backdoor() {
    local crontab=/etc/crontab payload=/usr/libexec/gvfs
    local expected=ee8e109c29b457657acd77ee460b192749e2e4227e5d2f25931191a6d8db0847
    local hash stage sockets pid exe arg matched running stat_line stat_tail index cron_pid
    local -a argv times fields pids
    pids=(); times=()
    sockets=$(listener) || { review 'Could not inspect port 11762.'; return 1; }
    if [[ ! -e $payload && ! -L $payload && -z $sockets ]] &&
        ! awk '!/^[[:space:]]*#/ && index($0,"/usr/libexec/gvfs") {found=1} END{exit !found}' "$crontab"; then
        echo 'OK      Backdoor file, active cron reference, and listener already absent.'
        return
    fi
    [[ -f $payload && ! -L $payload && -f $crontab && ! -L $crontab ]] ||
        { review 'The audited backdoor or crontab file type changed.'; return 1; }
    hash=$(sha256sum -- "$payload") || return 1
    [[ ${hash%% *} == "$expected" ]] || { review 'The backdoor file digest differs from the audit.'; return 1; }
    if dpkg-query -S "$payload" >/dev/null 2>&1; then
        review 'The matching path has a package owner. Review before quarantine.'
        return 1
    fi
    while [[ $sockets =~ pid=([0-9]+), ]]; do
        pid=${BASH_REMATCH[1]}; sockets=${sockets#*"pid=$pid,"}
        [[ " ${pids[*]} " == *" $pid "* ]] && continue
        exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
        [[ ${exe##*/} =~ ^python[0-9.]*$ ]] || { review 'The audited port has a different process owner.'; return 1; }
        grep -Fq '/system.slice/cron.service' "/proc/$pid/cgroup" 2>/dev/null ||
            { review 'Expected the listener to belong to cron.'; return 1; }
        argv=()
        { mapfile -d '' -t argv <"/proc/$pid/cmdline"; } 2>/dev/null || continue
        matched=false
        for arg in "${argv[@]:1}"; do [[ $arg != "$payload" ]] || matched=true; done
        [[ $matched == true ]] || { review 'Listener arguments lack the verified entry point.'; return 1; }
        if ! stat_line=$(cat "/proc/$pid/stat" 2>/dev/null); then continue; fi
        stat_tail=${stat_line##*) }
        read -r -a fields <<<"$stat_tail"
        [[ ${fields[19]-} =~ ^[0-9]+$ ]] || continue
        pids+=("$pid"); times+=("${fields[19]}")
    done
    if [[ -n $sockets ]] && (( ! ${#pids[@]} )); then
        review 'A listener remains but its owner could not be identified.'
        return 1
    fi

    cp -a "$crontab" "$backup/crontab" && cp -a "$payload" "$backup/backdoor.evidence" ||
        { review 'Could not back up the crontab and backdoor evidence.'; return 1; }
    stage=$(mktemp /etc/.mint21-crontab.XXXXXXXX) || return 1
    if ! cp -a "$backup/crontab" "$stage" ||
        ! awk -v path="$payload" '
            !/^[[:space:]]*#/ && index($0,path) {
                if (NF<3 || $1~/=/ || $1~/^(SHELL|PATH|HOME|MAILTO)$/ || $0~/\\[[:space:]]*$/) exit 1
                print "# Disabled verified Python backdoor: " $0
                changed++
                next
            }
            {print}
            END {if (changed!=1) exit 1}
        ' "$backup/crontab" >"$stage" ||
        ! cmp -s "$backup/crontab" "$crontab" || ! mv -fT "$stage" "$crontab"; then
        rm -f "$stage"
        review 'Expected exactly one active cron entry referring to the audited payload.'
        return 1
    fi
    hash=$(sha256sum -- "$payload") || return 1
    [[ ${hash%% *} == "$expected" && ! -L $payload ]] ||
        { review 'Cron entry disabled, but the payload changed before quarantine.'; return 1; }
    mv -- "$payload" "$backup/backdoor.quarantined" ||
        { review 'Cron entry disabled, but the payload could not be moved.'; return 1; }
    chmod 0600 "$backup/backdoor.quarantined" "$backup/backdoor.evidence" || return 1
    for index in "${!pids[@]}"; do
        pid=${pids[index]}
        stat_line=$(cat "/proc/$pid/stat" 2>/dev/null) || continue
        stat_tail=${stat_line##*) }
        read -r -a fields <<<"$stat_tail"
        [[ ${fields[19]-} == "${times[index]}" ]] || continue
        running=$(listener) || { review 'Cannot recheck listener ownership after quarantine.'; return 1; }
        [[ $running == *"pid=$pid,"* ]] || continue
        kill -TERM -- "$pid" 2>/dev/null || :
    done
    for index in 1 2 3 4 5; do
        running=$(listener) || { review 'Could not verify port after containment.'; return 1; }
        if [[ -z $running ]]; then
            echo 'OK      Backdoor cron entry disabled, payload quarantined, and port 11762 no longer listening.'
            return
        fi
        sleep 1
    done
    review 'The cron entry and payload were contained, but a listener remains. Inspect locally.'
}

remove_unlisted() {
    local name=$1 expected_uid=$2 expected_shell=$3 entry uid shell path flags line
    entry=$(getent -s files passwd "$name") || { printf 'OK      %s already absent locally.\n' "$name"; return; }
    uid=$(cut -d: -f3 <<<"$entry")
    shell=$(cut -d: -f7 <<<"$entry")
    [[ " $authorized " != *" $name "* && $uid == "$expected_uid" && $shell == "$expected_shell" ]] ||
        { review "$name identity changed."; return 1; }
    if pgrep -u "$uid" >/dev/null || pgrep -U "$uid" >/dev/null; then
        review "$name has running processes."
        return 1
    fi
    if grep -rIqFw -- "$name" /etc/systemd/system /etc/cron.d /etc/crontab /etc/apache2 /etc/lightdm 2>/dev/null; then
        review "$name is referenced in service, web, or scheduled-task configuration."
        return 1
    fi
    flags=(/etc/shadow-maint/userdel-pre.d/* /etc/shadow-maint/userdel-post.d/*)
    if (( ${#flags[@]} )) ||
        grep -Eq '^[[:blank:]]*USERDEL_(CMD|PRECMD|POSTCMD)[[:blank:]]' /etc/login.defs; then
        review 'Custom account deletion hooks require review.'
        return 1
    fi
    for path in "/var/spool/cron/crontabs/$name" "/var/mail/$name"; do
        if [[ -L $path ]]; then review "Unexpected cron or mail symlink for $name."; return 1; fi
        [[ ! -e $path ]] || cp -a --parents "$path" "$backup/" || return 1
    done
    if userdel -- "$name" >"$backup/userdel-$name.log" 2>&1 && ! getent -s files passwd "$name" >/dev/null; then
        printf 'OK      Removed unlisted login %s. Home directory preserved.\n' "$name"
    else review "Could not verify removal of $name. See the private log."; fi
}

failed=0
contain_backdoor || ((failed+=1))
if mkdir "$backup/accounts" &&
    cp -a /etc/passwd /etc/shadow /etc/group /etc/gshadow /etc/subuid /etc/subgid "$backup/accounts/"; then
    remove_unlisted vdoom 1007 /bin/bash || ((failed+=1))
    remove_unlisted qbeck 1009 /bin/bash || ((failed+=1))
    remove_unlisted dusk 60000 /usr/sbin/nologin || ((failed+=1))
else
    review 'Could not back up account databases. Account removal skipped.'
    ((failed+=1))
fi
for person in $authorized; do
    getent -s files passwd "$person" >/dev/null ||
        { review "Authorized account missing: $person"; ((failed+=1)); }
done
systemctl is-active --quiet apache2.service && echo 'OK      Apache remains active.'
systemctl is-active --quiet lightdm.service && echo 'OK      LightDM remains active.'
systemctl is-active --quiet cron.service && echo 'OK      Cron remains active.'
printf 'Steps requiring review: %s\n' "$failed"
(( failed == 0 ))
