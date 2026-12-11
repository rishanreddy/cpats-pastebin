#!/usr/bin/env bash
# Arc Foundry Mint 21. Remove three approved non-work apps without dependency cleanup.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
umask 077
shopt -s nullglob
review() { printf 'REVIEW  %s\n' "$*"; return 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
backup=$(mktemp -d /root/mint21-app-removal.XXXXXXXX) || exit 2
printf 'Private removal plans, logs, and recovery packages: %s\n' "$backup"

wiki_ok() {
    [[ $(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null) == 200 ]] &&
        systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service
}
version() { /usr/bin/dpkg-query -W -f='${Version}' "$1" 2>/dev/null; }
installed() { [[ $(/usr/bin/dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]; }
save_deb() {
    local dir=$1 pkg=$2 ver=$3 file
    for file in /var/cache/apt/archives/"$pkg"_*.deb; do
        if [[ $(/usr/bin/dpkg-deb -f "$file" Package 2>/dev/null) == "$pkg" &&
              $(/usr/bin/dpkg-deb -f "$file" Version 2>/dev/null) == "$ver" ]]; then
            cp -a -- "$file" "$dir/" || return 1
            return 0
        fi
    done
    (cd "$dir" && /usr/bin/apt-get -o Acquire::https::Timeout=25 -o Acquire::http::Timeout=25 \
        -o Acquire::Retries=1 -o APT::Get::AllowUnauthenticated=false download "$pkg=$ver") \
        >"$dir/download.log" 2>&1 || return 1
    for file in "$dir/"*.deb; do
        if [[ $(/usr/bin/dpkg-deb -f "$file" Package 2>/dev/null) == "$pkg" &&
              $(/usr/bin/dpkg-deb -f "$file" Version 2>/dev/null) == "$ver" ]]; then return 0; fi
    done
    return 1
}

remove_app() {
    local pkg=$1 initial dir pending
    if ! installed "$pkg"; then printf 'OK      %s already absent.\n' "$pkg"; return 0; fi
    pending=$(/usr/bin/dpkg --audit 2>/dev/null) && [[ -z $pending ]] && wiki_ok ||
        { review "$pkg skipped because package or service preflight failed."; return 1; }
    initial=$(version "$pkg") || return 1
    dir=$backup/$pkg
    mkdir "$dir" || return 1
    printf '%s\n' "$initial" >"$dir/version.before"
    /usr/bin/apt-get -s -o APT::Get::AutomaticRemove=false remove "$pkg" >"$dir/remove.plan" 2>&1 &&
        awk -v pkg="$pkg" '
            /^(Inst|Purg|Conf) / {bad=1}
            /^Remv / {sub(/:.*/,"",$2); if($2!=pkg) bad=1; n++}
            END{exit(bad || n!=1)}
        ' "$dir/remove.plan" || { review "$pkg removal plan affects other packages or failed. No change."; return 1; }
    save_deb "$dir" "$pkg" "$initial" ||
        { review "$pkg skipped because its exact recovery package could not be saved."; return 1; }
    [[ $(version "$pkg") == "$initial" ]] ||
        { review "$pkg changed since the plan was made."; return 1; }
    if /usr/bin/apt-get -y -o DPkg::Lock::Timeout=120 -o APT::Get::AutomaticRemove=false remove "$pkg" \
        >"$dir/remove.log" 2>&1 && ! installed "$pkg" && wiki_ok; then
        printf 'OK      Removed %s. The wiki, Apache, and LightDM still verify.\n' "$pkg"
        return 0
    fi
    review "$pkg removal or validation failed. Check the private log and recovery package."
}

audit_wrappers() {
    local name path record owner verification
    echo 'Local wrapper ownership:'
    for name in apt highlight-mint mint-sha256sum search yelp gnome-help; do
        path=/usr/local/bin/$name
        [[ -e $path || -L $path ]] || continue
        record=$(/usr/bin/dpkg-query -S "$path" 2>/dev/null) || record=''
        owner=${record%%:*}
        if [[ $owner =~ ^[a-z0-9][a-z0-9.+-]*$ ]]; then
            verification=$(/usr/bin/dpkg -V "$owner" 2>/dev/null) || :
            if awk -v path="$path" '$NF==path {found=1} END{exit !found}' <<<"$verification"; then
                printf '%s: package %s, integrity difference reported.\n' "$name" "$owner"
            else
                printf '%s: package %s, no dpkg integrity difference reported for this entry.\n' "$name" "$owner"
            fi
        else printf '%s: no package owner found. Review locally.\n' "$name"; fi
    done
}
failed=0
for pkg in aisleriot gamemode hypnotix; do
    remove_app "$pkg" || failed=1
done
audit_wrappers
exit "$failed"
