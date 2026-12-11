#!/usr/bin/env bash
# Approved: back up and remove only the unused inetutils-telnet client.
set -Eeuo pipefail
export LC_ALL=C
umask 077

package=inetutils-telnet
version=2:2.4-2
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
backup=''
network=(-o Acquire::Retries=1 -o Acquire::https::Timeout=25
         -o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false
         -o APT::Get::AllowUnauthenticated=false -o APT::Update::Error-Mode=any)
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
trap 'status=$?; if (( status != 0 )) && [[ -n "$backup" ]]; then printf "Private backup and logs: %s\n" "$backup" >&2; fi' EXIT

check_services() {
    local service port listening
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    for port in 22 25; do
        listening=$(ss -H -ltn "sport = :$port")
        [[ -n "$listening" ]] || fail "TCP $port is not listening."
    done
}

check_processes() {
    local list
    list=$(ps -eo comm=)
    if grep -Ex '[[:space:]]*(telnet|inetutils-telnet|telnetd)[[:space:]]*' >/dev/null <<< "$list"; then
        fail 'A Telnet process is active; review before removal.'
    fi
}

download_package() {
    (cd -- "$backup/packages"; timeout 120 apt-get "${network[@]}" "$@" download "$package=$version") \
        >> "$backup/download.log" 2>&1
}

(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
check_services
check_processes
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
[[ "$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$package")" == "installed $version" ]] ||
    fail 'The installed Telnet package differs from the reviewed version.'

backup=$(mktemp -d /root/afa-state-telnet.XXXXXXXX)
mkdir "$backup/packages"
printf 'Private backup: %s\n' "$backup"
if ! download_package; then
    [[ -r "$keyring" ]] || fail 'Debian archive keyring is missing.'
    mkdir -p "$backup/snapshot-lists/partial"
    printf 'deb [signed-by=%s] https://snapshot.debian.org/archive/debian/20230611/ bookworm main\n' "$keyring" > "$backup/snapshot.list"
    snapshot_opts=(
        -o "Dir::Etc::sourcelist=$backup/snapshot.list" -o Dir::Etc::sourceparts=-
        -o "Dir::State::lists=$backup/snapshot-lists"
        -o "Dir::Cache::pkgcache=$backup/snapshot-pkgcache.bin"
        -o "Dir::Cache::srcpkgcache=$backup/snapshot-srcpkgcache.bin"
        -o Acquire::Check-Valid-Until=false -o Acquire::Languages=none -o APT::Sandbox::User=root
    )
    timeout 180 apt-get "${network[@]}" "${snapshot_opts[@]}" update > "$backup/snapshot.log" 2>&1 ||
        fail 'Could not load signed metadata for rollback; no removal was attempted.'
    download_package "${snapshot_opts[@]}" || fail 'Could not back up the installed package; no removal was attempted.'
fi
archives=("$backup/packages/${package}_"*.deb)
[[ ${#archives[@]} == 1 && -s "${archives[0]}" &&
   "$(dpkg-deb -f "${archives[0]}" Package)" == "$package" &&
   "$(dpkg-deb -f "${archives[0]}" Version)" == "$version" ]] ||
    fail 'The rollback archive did not match the installed package.'
(cd -- "$backup/packages"; sha256sum -- *.deb > SHA256SUMS)
printf 'Saved original %s %s for rollback.\n' "$package" "$version"

plan=$(apt-get -s -o Debug::NoLocking=1 remove "$package" 2>"$backup/plan.stderr") ||
    fail 'APT removal simulation failed.'
awk -v pkg="$package" '
    /^(Inst|Purg|Conf) / { bad=1 }
    /^Remv / { if($2==pkg) removed++; else bad=1 }
    END { exit !(removed==1 && !bad) }
' <<< "$plan" || fail 'The removal plan is no longer limited to the approved package.'
check_processes
[[ "$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$package")" == "installed $version" ]] ||
    fail 'The package version changed during preparation.'
dpkg --remove -- "$package" > "$backup/dpkg-remove.log" 2>&1 || fail 'The package removal did not complete.'
state=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || state=absent
case "$state" in absent|not-installed|config-files) ;; *) fail 'The client remains installed.';; esac
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
check_services
printf 'Removed only inetutils-telnet. SSH, Postfix, GDM, and the CCS Client remain active.\n'
printf 'Undo: reinstall the verified .deb in %s/packages.\n' "$backup"
