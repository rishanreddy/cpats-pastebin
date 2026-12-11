#!/usr/bin/env bash
# READ ONLY: classify desktop startup files; command lines stay on the VM console.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || { echo 'Use an interactive VM terminal.'; exit 2; }
total=0; review=0; user_count=0
echo '=== Desktop autostart inventory ==='
for item in /etc/xdg/autostart/*.desktop /home/*/.config/autostart/*.desktop /root/.config/autostart/*.desktop; do
    [[ -f $item ]] || continue
    ((total+=1))
    scope=user; [[ $item == /etc/xdg/autostart/* ]] && scope=system
    [[ $scope == user ]] && ((user_count+=1))
    record=$(dpkg-query -S "$item" 2>/dev/null | head -n 1) || record=''
    package=${record%%: /*}
    [[ -n $record ]] || package=unowned
    # Read only keys from Desktop Entry; never interpret the Exec value as shell code.
    entry=$(awk '/^\[/{active=($0=="[Desktop Entry]")} active && /^(Exec|TryExec|Hidden|X-GNOME-Autostart-enabled)=/{print}' "$item")
    exec_line=$(awk '/^Exec=/{sub(/^Exec=/,"");print;exit}' <<<"$entry")
    launcher=${exec_line%%[[:space:]]*}
    launcher=${launcher#\"}; launcher=${launcher%\"}
    reason=''
    [[ $package == unowned ]] && reason+='no-package;'
    case "${launcher##*/}" in
        sh|bash|dash|zsh|env|python*|perl|ruby|curl|wget|nc|netcat|socat) reason+='wrapper-or-interpreter;' ;;
    esac
    case "$launcher" in /home/*|/tmp/*|/var/tmp/*|/usr/local/*|/opt/*) reason+='custom-launch-path;' ;; esac
    mode=$(stat -Lc '%a' "$item")
    (( 8#$mode & 0022 )) && reason+='group-or-other-writable;'
    integrity=unavailable
    if [[ $package != unowned && $package =~ ^[a-zA-Z0-9.+:-]+$ ]]; then
        sums=/var/lib/dpkg/info/$package.md5sums
        if [[ -f $sums ]]; then
            expected=$(awk -v path="${item#/}" '$2==path {print $1;exit}' "$sums")
            if [[ -n $expected ]]; then
                actual=$(md5sum -- "$item"); actual=${actual%% *}
                integrity=matches-package
                if [[ $actual != "$expected" ]]; then integrity=modified; reason+='modified-package-file;'; fi
            fi
        fi
    fi
    [[ -n $reason ]] && ((review+=1))
    label="private-entry-$total"
    if [[ $scope == system && ${item##*/} =~ ^[a-zA-Z0-9_.+-]+$ ]]; then label=${item##*/}; fi
    printf '%s scope=%s package=%s integrity=%s review=%s\n' "$label" "$scope" "$package" "$integrity" "${reason:-none}"
    if [[ -n $reason || $scope == user ]]; then
        printf '\nEntry %s path=%q\n' "$total" "$item" >&3
        printf '%s\n' "$entry" | sed -n '1,15l' >&3
        stat -Lc 'owner=%U:%G mode=%a' "$item" >&3
    fi
done
printf 'Total entries: %s; per-user entries: %s; review leads: %s\n' "$total" "$user_count" "$review"
echo '=== Custom user service inventory ==='
services=0
for item in /etc/systemd/user/*.service /home/*/.config/systemd/user/*.service /root/.config/systemd/user/*.service; do
    [[ -f $item && ! -L $item ]] || continue
    ((services+=1))
    record=$(dpkg-query -S "$item" 2>/dev/null | head -n 1) || record=''
    [[ -n $record ]] && continue
    printf '\nUnpackaged user service %q\n' "$item" >&3
    awk '/^[[:space:]]*(ExecStart|ExecStartPre|ExecStartPost|User|Group|WantedBy)[[:space:]]*=/' "$item" | sed -n '1,20l' >&3
    echo 'Unpackaged user service found; details in VM terminal.'
done
printf 'Non-symlink user service files reviewed: %s\n' "$services"
echo 'Audit complete. Review leads require interpretation; no entries changed.'
