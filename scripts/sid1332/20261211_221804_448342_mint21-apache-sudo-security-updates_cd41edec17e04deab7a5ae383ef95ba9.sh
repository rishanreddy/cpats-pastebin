#!/usr/bin/env bash
# Arc Foundry Mint 21. Upgrade only existing Apache and sudo packages from Jammy security.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
umask 077
shopt -s nullglob
review() { printf 'REVIEW  %s\n' "$*"; return 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release &&
    grep -Exq 'UBUNTU_CODENAME="?jammy"?' /etc/os-release || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
key=/usr/share/keyrings/ubuntu-archive-keyring.gpg
[[ -s $key && $(dpkg --print-architecture) == amd64 ]] || exit 2
backup=$(mktemp -d /root/mint21-security-updates.XXXXXXXX) || exit 2
printf 'Private config, rollback packages, and logs: %s\n' "$backup"
apt_cache=(-o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache=)
net=(-o Acquire::https::Timeout=30 -o Acquire::Retries=1 -o APT::Get::AllowUnauthenticated=false)
install_opts=(-o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold --no-install-recommends --no-remove)
local_only=(-o Dir::Etc::sourcelist=/dev/null -o Dir::Etc::sourceparts=-)
printf 'deb [signed-by=%s] https://security.ubuntu.com/ubuntu jammy-security main restricted universe multiverse\n' "$key" >"$backup/security.list"
printf 'deb [signed-by=%s] https://archive.ubuntu.com/ubuntu jammy main restricted universe multiverse\n' "$key" >"$backup/base.list"
security_only=(-o "Dir::Etc::sourcelist=$backup/security.list" -o Dir::Etc::sourceparts=-)

wiki_ok() {
    local code attempt
    for attempt in 1 2 3; do
        code=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
            -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null)
        if [[ $code == 200 ]] && systemctl is-active --quiet apache2.service && apache2ctl configtest >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    return 1
}
sudo_ok() {
    local name reply
    visudo -c >/dev/null 2>&1 || return 1
    for name in pparker tstark ppotts hhogan nfury cxavier rrichards; do
        sudo -l -U "$name" -u root -- /usr/bin/id >/dev/null 2>&1 || return 1
    done
    if reply=$(runuser -u pparker -- env -u SUDO_UID -u SUDO_USER -u SUDO_GID \
        /usr/bin/sudo -k -n /usr/bin/true </dev/null 2>&1); then return 1; fi
    [[ $reply == *'a password is required'* ]]
}
healthy() {
    if [[ $1 == apache ]]; then wiki_ok; else sudo_ok; fi
}
package_version() { dpkg-query -W -f='${Version}' "$1" 2>/dev/null; }
package_installed() { [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]; }
plan_is_exact() {
    local file=$1
    shift
    awk -v packages="$*" '
        BEGIN {n=split(packages,a," "); for(i=1;i<=n;i++) allowed[a[i]]=1}
        /^Remv / {bad=1}
        /^Inst / {
            package=$2; sub(/:.*/,"",package)
            if (!allowed[package] || $3 !~ /^\[/) bad=1
            seen[package]=1
        }
        END {for(p in allowed) if(!seen[p]) bad=1; exit bad}
    ' "$file"
}

update_family() {
    local family=$1
    shift
    local dir=$backup/$family package initial candidate deb tag actual p old new
    local -a names=() old_specs=() new_specs=() new_files=() old_files=()
    local dpkg_audit
    dpkg_audit=$(dpkg --audit 2>/dev/null) && [[ -z $dpkg_audit ]] ||
        { review 'dpkg has incomplete changes. Resolve locally before updating.'; return 1; }
    healthy "$family" || { review "$family failed the pre-upgrade baseline."; return 1; }
    mkdir -p "$dir/old" "$dir/new" || return 1
    for package in "$@"; do
        package_installed "$package" || continue
        initial=$(package_version "$package") || return 1
        candidate=$(apt-cache "${apt_cache[@]}" "${security_only[@]}" policy "$package" 2>/dev/null |
            awk '$1=="Candidate:" {print $2}')
        [[ -n $candidate && $candidate != '(none)' ]] ||
            { review "No signed security candidate for $package."; return 1; }
        dpkg --compare-versions "$candidate" gt "$initial" || continue
        names+=("$package")
        old_specs+=("$package=$initial")
        new_specs+=("$package=$candidate")
        printf '%s\t%s\t%s\n' "$package" "$initial" "$candidate" >>"$dir/versions"
    done
    if (( ! ${#names[@]} )); then printf 'OK      %s already at the signed security version or newer.\n' "$family"; return 0; fi
    if [[ $family == apache ]]; then
        cp -a /etc/apache2 "$dir/config" || return 1
    else cp -a /etc/sudoers /etc/sudoers.d "$dir/" || return 1; fi
    if ! (cd "$dir/old" && apt-get "${net[@]}" "${security_only[@]}" download "${old_specs[@]}") >"$dir/download-old.log" 2>&1; then
        (cd "$dir/old" && apt-get "${net[@]}" "${security_only[@]}" \
            -o "Dir::Etc::sourcelist=$backup/base.list" download "${old_specs[@]}") >>"$dir/download-old.log" 2>&1 ||
            { review "$family rollback packages could not all be saved. Upgrade skipped."; return 1; }
    fi
    (cd "$dir/new" && apt-get "${net[@]}" "${security_only[@]}" download "${new_specs[@]}") >"$dir/download-new.log" 2>&1 ||
        { review "$family signed security downloads failed."; return 1; }
    old_files=("$dir/old/"*.deb)
    new_files=("$dir/new/"*.deb)
    for tag in old new; do
        for deb in "$dir/$tag/"*.deb; do
            p=$(dpkg-deb -f "$deb" Package) && actual=$(dpkg-deb -f "$deb" Version) || return 1
            if ! awk -v p="$p" -v actual="$actual" -v tag="$tag" \
                '$1==p && (tag=="old"?$2:$3)==actual {found=1} END{exit !found}' "$dir/versions"; then
                review 'Unexpected package or version in local download set.'
                return 1
            fi
        done
    done
    if (( ${#old_files[@]} != ${#names[@]} || ${#new_files[@]} != ${#names[@]} )); then
        review 'Local backup or update package count differs.'
        return 1
    fi
    apt-get -s "${install_opts[@]}" "${local_only[@]}" install "${new_files[@]}" >"$dir/install.plan" 2>&1 &&
        plan_is_exact "$dir/install.plan" "${names[@]}" ||
        { review "$family install simulation included extra changes or failed."; return 1; }
    while IFS=$'\t' read -r package old new; do
        [[ $(package_version "$package") == "$old" ]] ||
            { review "$family changed during preflight. Recheck separately."; return 1; }
    done <"$dir/versions"
    if apt-get -y --no-download "${install_opts[@]}" "${local_only[@]}" install "${new_files[@]}" >"$dir/install.log" 2>&1 &&
        dpkg_audit=$(dpkg --audit 2>/dev/null) && [[ -z $dpkg_audit ]] && healthy "$family"; then
        local versions_ok=1
        while IFS=$'\t' read -r package old new; do
            [[ $(package_version "$package") == "$new" ]] || versions_ok=0
        done <"$dir/versions"
        if (( versions_ok )); then printf 'OK      Verified %s security upgrade and its functional check.\n' "$family"; return 0; fi
    fi
    review "$family upgrade or functional check failed. Private recovery packages, config, and logs are saved. Inspect before attempting a downgrade."
}

failed=0
update_family apache apache2 apache2-bin apache2-data apache2-utils || failed=1
update_family sudo sudo || failed=1
exit "$failed"
