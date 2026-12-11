#!/usr/bin/env bash
# Arc Foundry Mint 21. Set HTTP, HTTPS and HTML defaults for authorized users.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
users=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
types=(x-scheme-handler/http x-scheme-handler/https text/html application/xhtml+xml)
desktop=''
for id in chromium.desktop chromium-browser.desktop; do
    path=/usr/share/applications/$id
    [[ -f $path && -x /usr/bin/chromium ]] || continue
    ownership=$(dpkg-query -S "$path" 2>/dev/null) || continue
    [[ $ownership == "chromium: $path" || $ownership == "chromium-browser: $path" ]] || continue
    exec=$(awk '/^\[/ {entry=($0=="[Desktop Entry]")} entry && /^Exec=/ {sub(/^Exec=/,""); print $1; exit}' "$path")
    case $exec in
        /usr/bin/chromium|chromium) desktop=$id; break ;;
        /usr/bin/chromium-browser|chromium-browser)
            [[ $(readlink -f /usr/bin/chromium-browser 2>/dev/null) == /usr/bin/chromium ]] &&
                { desktop=$id; break; } ;;
    esac
done
[[ -n $desktop ]] || fail 'Could not verify a Mint desktop entry that launches the installed Chromium binary.'
for dir in /usr/local/share/applications /usr/share/mint-cinnamon/applications; do
    [[ ! -e $dir/$desktop && ! -L $dir/$desktop ]] || fail 'A higher priority system desktop entry needs review.'
done
[[ -x /usr/bin/xdg-mime ]] || fail 'xdg-mime is unavailable.'
backup=$(mktemp -d /root/mint21-chromium-defaults.XXXXXXXX) || exit 2
printf 'Verified Mint desktop entry: %s\nPrivate backup directory: %s\n' "$desktop" "$backup"

set_for_user() {
    local user=$1 entry uid home file
    entry=$(getent -s files passwd "$user") || return 1
    IFS=: read -r _ _ uid _ _ home _ <<<"$entry"
    [[ $uid =~ ^[1-9][0-9]+$ && $home == "/home/$user" && -d $home && ! -L $home &&
        $(stat -c %u "$home") == "$uid" ]] || return 1
    [[ ! -L $home/.config ]] || return 1
    file=$home/.config/mimeapps.list
    [[ ! -L $file ]] || return 1
    if [[ -e $file ]]; then
        [[ -f $file && $(stat -c %u "$file") == "$uid" ]] || return 1
        cp -a "$file" "$backup/$user.mimeapps.list" || return 1
    else
        : >"$backup/$user.originally-absent"
    fi
    runuser -u "$user" -- env -i PATH=/usr/bin:/bin HOME="$home" \
        XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
        XDG_CURRENT_DESKTOP=X-Cinnamon /bin/bash --noprofile --norc -s -- \
        "$desktop" "${types[@]}" <<'USER_SCRIPT'
set -uo pipefail
umask 077
desktop=$1
shift
file=$XDG_CONFIG_HOME/mimeapps.list
matches() {
    local type
    for type in "$@"; do
        [[ $(/usr/bin/xdg-mime query default "$type" 2>/dev/null) == "$desktop" ]] || return 1
    done
}
[[ ! -e $XDG_DATA_HOME/applications/$desktop && ! -L $XDG_DATA_HOME/applications/$desktop ]] || exit 1
matches "$@" && exit 0
[[ ! -L $XDG_CONFIG_HOME && ! -L $file ]] || exit 1
mkdir -p "$XDG_CONFIG_HOME" || exit 1
input=/dev/null
[[ ! -f $file ]] || input=$file
stage=$(mktemp "$XDG_CONFIG_HOME/.mint21-mimeapps.XXXXXXXX") || exit 1
undo=$(mktemp "$XDG_CONFIG_HOME/.mint21-mimeapps-undo.XXXXXXXX") || { rm -f "$stage"; exit 1; }
trap 'rm -f -- "$stage" "$undo"' EXIT
if [[ $input == "$file" ]]; then cp -p "$file" "$undo" || exit 1; fi
awk -v desktop="$desktop" -v types="$*" '
    function defaults( i) {
        for (i=1; i<=n; i++) printf "%s=%s;\n", keys[i], desktop
    }
    BEGIN {n=split(types,keys," "); for(i=1;i<=n;i++) target[keys[i]]=1}
    /^[[:blank:]]*\[/ {
        in_defaults=($0 ~ /^[[:blank:]]*\[Default Applications\][[:space:]]*$/)
        print
        if (in_defaults) {headers++; defaults()}
        next
    }
    in_defaults {
        key=$0; sub(/=.*/, "", key); gsub(/^[[:blank:]]+|[[:blank:]]+$/, "", key)
        if (index($0,"=") && target[key]) next
    }
    {print}
    END {if (headers>1) exit 1; if (!headers) {print "\n[Default Applications]"; defaults()}}
' "$input" >"$stage" || exit 1
if [[ $input == "$file" ]]; then
    cmp -s "$file" "$undo" && chmod --reference="$undo" "$stage" || exit 1
else
    [[ ! -e $file && ! -L $file ]] || exit 1
fi
mv -fT "$stage" "$file" || exit 1
matches "$@" && exit 0
if [[ $input == "$file" ]]; then mv -fT "$undo" "$file" || exit 1
else rm -- "$file" || exit 1; fi
exit 1
USER_SCRIPT
}
verified=0
for user in "${users[@]}"; do
    if set_for_user "$user" >"$backup/$user.log" 2>&1; then
        ((verified+=1))
    else printf 'REVIEW  %s has an unexpected profile or association override.\n' "$user"; fi
done
printf 'Verified Cinnamon Chromium associations for %s of %s authorized users.\n' "$verified" "${#users[@]}"
(( verified == ${#users[@]} ))
