#!/usr/bin/env bash
# Approved: remove three prohibited packages and quarantine 11 verified Music files.
set -Eeuo pipefail
export LC_ALL=C
umask 077

packages=(aircrack-ng hashcat hashcat-data)
versions=(1:1.7-5 6.2.6+ds1-1+b1 6.2.6+ds1-1)
music=()
fingerprints=()
backup=''
phase=preflight
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
network=(-o Acquire::Retries=1 -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25
         -o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false
         -o APT::Get::AllowUnauthenticated=false -o APT::Update::Error-Mode=any)

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$?
    if (( status != 0 )); then
        printf 'Stopped during %s.\n' "$phase" >&2
        if [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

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

check_tools() {
    local processes
    processes=$(ps -eo comm=)
    if grep -Ex '[[:space:]]*(aircrack-ng|airmon-ng|airodump-ng|aireplay-ng|hashcat)[[:space:]]*' \
        >/dev/null <<< "$processes"; then
        fail 'One of the targeted tools is running; removal was not attempted.'
    fi
}

download_archive() {
    local package="$1" version="$2"
    shift 2
    (
        cd -- "$backup/packages"
        timeout 120 apt-get "${network[@]}" "$@" download "$package=$version"
    ) >> "$backup/download.log" 2>&1
}

fingerprint() { stat -c '%d:%i:%s:%y:%z' -- "$1"; }

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -r "$keyring" ]] || fail 'Debian archive keyring is missing.'
check_services
check_tools
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
for index in "${!packages[@]}"; do
    current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}")
    [[ "$current" == "installed ${versions[index]}" ]] || fail "Unexpected installed state: ${packages[index]}"
done

phase=backup
printf '\n===== IDENTIFY AND ARCHIVE THE ELEVEN MUSIC FILES =====\n'
backup=$(mktemp -d /root/afa-state-tools-music.XXXXXXXX)
mkdir "$backup/packages"
printf 'Private backup: %s\n' "$backup"
timeout 25 find /home -xdev -type f -iname '*.ogg' -path '/home/*/Music/*' -print0 \
    > "$backup/search.paths0" 2>"$backup/search.stderr" || fail 'The Music search did not complete.'
while IFS= read -r -d '' path; do
    relative="${path#/home/}"
    account="${relative%%/*}"
    [[ "$relative" == "$account/Music/"* ]] || continue
    [[ -f "$path" && ! -L "$path" ]] || fail 'A Music candidate is no longer a regular file.'
    ownership_status=0
    dpkg-query -S -- "$path" >/dev/null 2>&1 || ownership_status=$?
    [[ "$ownership_status" == 1 ]] || fail 'A Music candidate is package-owned or its ownership could not be checked.'
    type=$(file -b --mime-type -- "$path")
    case "$type" in audio/*|application/ogg) ;; *) fail 'A Music candidate is not confirmed audio.';; esac
    fingerprints+=("$(fingerprint "$path")")
    music+=("$path")
done < "$backup/search.paths0"
[[ "${#music[@]}" == 11 ]] || fail 'The Music candidate count differs from the eleven reviewed files.'
for path in "${music[@]}"; do printf '%s\0' "${path#/}"; done > "$backup/music.paths0"
tar --create --acls --xattrs --numeric-owner --file "$backup/music.tar" --directory / \
    --null --verbatim-files-from --files-from "$backup/music.paths0" \
    > "$backup/tar-create.log" 2>&1 || fail 'Could not create the private music archive.'
tar --compare --acls --xattrs --numeric-owner --file "$backup/music.tar" --directory / \
    > "$backup/tar-verify.log" 2>&1 || fail 'The archive does not match the original Music files.'
printf 'Archived and verified 11 Music files with original paths and metadata.\n'

printf '\n===== SAVE EXACT ROLLBACK PACKAGES =====\n'
snapshot_ready=false
for index in "${!packages[@]}"; do
    name="${packages[index]}"
    version="${versions[index]}"
    if ! download_archive "$name" "$version"; then
        if [[ "$snapshot_ready" == false ]]; then
            mkdir -p "$backup/snapshot-lists/partial"
            printf 'deb [signed-by=%s] https://snapshot.debian.org/archive/debian/20230611/ bookworm main\n' "$keyring" \
                > "$backup/snapshot.list"
            snapshot_opts=(
                -o "Dir::Etc::sourcelist=$backup/snapshot.list" -o Dir::Etc::sourceparts=-
                -o "Dir::State::lists=$backup/snapshot-lists"
                -o "Dir::Cache::pkgcache=$backup/snapshot-pkgcache.bin"
                -o "Dir::Cache::srcpkgcache=$backup/snapshot-srcpkgcache.bin"
                -o Acquire::Check-Valid-Until=false -o Acquire::Languages=none -o APT::Sandbox::User=root
            )
            timeout 180 apt-get "${network[@]}" "${snapshot_opts[@]}" update > "$backup/snapshot.log" 2>&1 ||
                fail 'Could not load signed historical package metadata.'
            snapshot_ready=true
        fi
        download_archive "$name" "$version" "${snapshot_opts[@]}" || fail "Could not back up $name."
    fi
    archive=("$backup/packages/${name}_"*.deb)
    [[ ${#archive[@]} == 1 && -s "${archive[0]}" &&
       "$(dpkg-deb -f "${archive[0]}" Package)" == "$name" &&
       "$(dpkg-deb -f "${archive[0]}" Version)" == "$version" ]] ||
        fail "Rollback archive does not match the installed $name."
    printf 'Saved the verified archive for %s %s.\n' "$name" "$version"
done
(cd -- "$backup" && sha256sum music.tar packages/*.deb > SHA256SUMS)

phase=package-removal
printf '\n===== REMOVE ONLY THE THREE APPROVED PACKAGES =====\n'
check_tools
plan=$(apt-get -s -o Debug::NoLocking=1 remove "${packages[@]}" 2>"$backup/plan.stderr") ||
    fail 'The package-removal simulation failed.'
actual=$(awk '/^Remv / { print $2 } /^(Inst|Purg|Conf) / { print "unexpected:" $2 }' <<< "$plan" | sort)
expected=$(printf '%s\n' "${packages[@]}" | sort)
[[ "$actual" == "$expected" ]] || fail 'The removal plan has changed.'
for index in "${!packages[@]}"; do
    current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}")
    [[ "$current" == "installed ${versions[index]}" ]] || fail 'A package changed after the rollback archives were saved.'
done
dpkg --remove -- "${packages[@]}" > "$backup/dpkg-remove.log" 2>&1 ||
    fail 'Package removal did not complete; check the private log.'
check_services
printf 'Removed: %s\n' "${packages[*]}"

phase=media-quarantine
printf '\n===== QUARANTINE THE VERIFIED MUSIC FILES =====\n'
for index in "${!music[@]}"; do
    path="${music[index]}"
    [[ -f "$path" && ! -L "$path" && "$(fingerprint "$path")" == "${fingerprints[index]}" ]] ||
        fail 'A Music file changed after it was archived.'
done
for path in "${music[@]}"; do
    rm -- "$path" 2>>"$backup/music-remove.log" || fail 'Could not remove an archived Music file from its original path.'
    printf '%s\0' "${path#/}" >> "$backup/quarantined.paths0"
done
for path in "${music[@]}"; do
    [[ ! -e "$path" && ! -L "$path" ]] || fail 'A quarantined file still exists in its original location.'
done
for package in "${packages[@]}"; do
    state=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || state=absent
    case "$state" in absent|not-installed|config-files) ;; *) fail "$package still has state $state.";; esac
done
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
check_services
printf 'Quarantined 11 original Music files in the root-only archive. SSH, Postfix, GDM and CCS Client are active.\n'
printf 'Undo uses the original .deb archives or the original paths and metadata in %s/music.tar.\n' "$backup"
