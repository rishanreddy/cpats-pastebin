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
backup=/root/mint21-security-updates.tk0m43dV
[[ -d $backup && ! -L $backup && $(stat -c '%u:%a' "$backup") == 0:700 ]] || exit 2
printf 'Private package files and logs: %s\n' "$backup"
install_opts=(-o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold --no-install-recommends --no-remove)
local_only=(-o Dir::Etc::sourcelist=/dev/null -o Dir::Etc::sourceparts=-)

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

retry_family() {
    local family=$1 dir deb package old new dpkg_audit metadata actual
    dir=$backup/$family
    local -a names=() packages=()
    [[ -s $dir/versions ]] || { review "$family version record unavailable."; return 1; }
    if grep -Eqi 'unable to fetch|missing archives|no-download' "$dir/install.log"; then
        printf '%s: first attempt could not access its local archives with downloads disabled.\n' "$family"
    elif grep -Eqi 'could not get lock|unable to acquire' "$dir/install.log"; then
        printf '%s: first attempt encountered a package lock.\n' "$family"
    fi
    dpkg_audit=$(dpkg --audit 2>/dev/null) && [[ -z $dpkg_audit ]] && healthy "$family" ||
        { review "$family baseline fails. Check the VM locally before retrying."; return 1; }
    while IFS=$'\t' read -r package old new; do
        actual=$(package_version "$package") || return 1
        [[ $actual == "$new" ]] && continue
        [[ $actual == "$old" ]] ||
            { review "$package version changed since the first attempt."; return 1; }
        names+=("$package")
        for deb in "$dir/new/"*.deb; do
            [[ -f $deb && ! -L $deb && $(stat -c %u "$deb") == 0 ]] || continue
            metadata="$(dpkg-deb -f "$deb" Package):$(dpkg-deb -f "$deb" Version)"
            if [[ $metadata == "$package:$new" ]]; then packages+=("$deb"); break; fi
        done
    done <"$dir/versions"
    if (( ${#names[@]} == 0 )); then
        echo "OK      $family packages are already at the planned security versions and function checks pass."
        return 0
    fi
    (( ${#packages[@]} == ${#names[@]} )) ||
        { review "$family verified local archive set is incomplete."; return 1; }
    # Empty source configuration limits APT to installed packages and the exact local files.
    apt-get -s "${install_opts[@]}" "${local_only[@]}" install "${packages[@]}" >"$dir/retry.plan" 2>&1 &&
        plan_is_exact "$dir/retry.plan" "${names[@]}" ||
        { review "$family retry plan includes extra changes or failed."; return 1; }
    if ! apt-get -y "${install_opts[@]}" "${local_only[@]}" install "${packages[@]}" >"$dir/retry.log" 2>&1; then
        if grep -Eqi 'unable to fetch|missing archives' "$dir/retry.log"; then
            review "$family APT still could not read the local archive."
        elif grep -Eqi 'could not get lock|unable to acquire' "$dir/retry.log"; then
            review "$family package manager lock is held."
        else review "$family package installation failed. See retry.log."; fi
        return 1
    fi
    while IFS=$'\t' read -r package old new; do
        [[ $(package_version "$package") == "$new" ]] ||
            { review "$package is not at the verified security version."; return 1; }
    done <"$dir/versions"
    dpkg_audit=$(dpkg --audit 2>/dev/null) && [[ -z $dpkg_audit ]] && healthy "$family" ||
        { review "$family installed but failed functional verification. Private recovery files are saved."; return 1; }
    printf 'OK      Verified %s security upgrade and its functional check.\n' "$family"
}
failed=0
retry_family apache || failed=1
retry_family sudo || failed=1
exit "$failed"
