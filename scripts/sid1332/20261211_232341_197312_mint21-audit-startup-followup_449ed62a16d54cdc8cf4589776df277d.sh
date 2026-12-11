#!/usr/bin/env bash
# READ ONLY: compare startup configuration to package metadata without exposing commands.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Packaged autostart integrity ==='
checked=0; changed=0; unavailable=0
for item in /etc/xdg/autostart/*.desktop; do
    [[ -f $item ]] || continue
    record=$(dpkg-query -S "$item" 2>/dev/null | head -n 1) || record=''
    package=${record%%: /*}
    [[ -n $record && $package =~ ^[a-zA-Z0-9.+:-]+$ ]] || continue
    expected=$(dpkg-query -W -f='${Conffiles}\n' "$package" 2>/dev/null | awk -v path="$item" '$1==path {print $2;exit}')
    if [[ -z $expected ]]; then
        for sums in /var/lib/dpkg/info/"$package".md5sums /var/lib/dpkg/info/"$package":*.md5sums; do
            [[ -f $sums ]] || continue
            expected=$(awk -v path="${item#/}" '$2==path {print $1;exit}' "$sums")
            [[ -n $expected ]] && break
        done
    fi
    if [[ ! $expected =~ ^[a-f0-9]{32}$ ]]; then ((unavailable+=1)); continue; fi
    ((checked+=1))
    actual=$(md5sum -- "$item"); actual=${actual%% *}
    if [[ $expected != "$actual" ]]; then
        ((changed+=1))
        [[ ${item##*/} =~ ^[a-zA-Z0-9_.+-]+$ ]] && printf 'Modified system entry: %s package=%s\n' "${item##*/}" "$package"
        printf '\nModified system launcher %q\n' "$item" >&3
        sed -n '1,45l' "$item" >&3
    fi
done
printf 'Checksummed: %s; modified: %s; metadata unavailable: %s\n' "$checked" "$changed" "$unavailable"
echo '=== Per-user entry classification ==='
number=0
for item in /home/*/.config/autostart/*.desktop /root/.config/autostart/*.desktop; do
    [[ -f $item ]] || continue
    ((number+=1))
    system=/etc/xdg/autostart/${item##*/}
    override=no; exec_matches=unknown
    entry=$(awk '/^\[/{active=($0=="[Desktop Entry]")} active && /^(Exec|Hidden|X-GNOME-Autostart-enabled)=/{print}' "$item")
    user_exec=$(awk '/^Exec=/{print;exit}' <<<"$entry")
    if [[ -f $system ]]; then
        override=yes
        system_exec=$(awk '/^\[/{active=($0=="[Desktop Entry]")} active && /^Exec=/{print;exit}' "$system")
        exec_matches=no; [[ $user_exec == "$system_exec" ]] && exec_matches=yes
    fi
    hidden=unspecified; enabled=unspecified
    grep -qx 'Hidden=true' <<<"$entry" && hidden=true
    grep -qx 'Hidden=false' <<<"$entry" && hidden=false
    grep -qx 'X-GNOME-Autostart-enabled=false' <<<"$entry" && enabled=false
    grep -qx 'X-GNOME-Autostart-enabled=true' <<<"$entry" && enabled=true
    printf 'User entry %s: system override=%s; Exec matches system=%s; Hidden=%s; enabled=%s\n' "$number" "$override" "$exec_matches" "$hidden" "$enabled"
    printf '\nUser entry %s path=%q\n' "$number" "$item" >&3
    printf '%s\n' "$entry" | sed -n '1,20l' >&3
done
echo 'Read-only classification complete; command contents remain on VM console.'
