#!/usr/bin/env bash
# Approved Debian 12 batch: official Bookworm sources and removal of two
# prohibited Netcat packages. Do not install or upgrade any packages.
set -Eeuo pipefail
export LC_ALL=C
umask 077

sources=/etc/apt/sources.list
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
snapshot=https://snapshot.debian.org/archive/debian/20230611/
backup=''
temp=''
phase=preflight
apt_network=(-o Acquire::Retries=1 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20
             -o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false
             -o APT::Get::AllowUnauthenticated=false -o APT::Update::Error-Mode=any)
packages=(ncat netcat-traditional)
versions=()
remove=()

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$?
    if [[ -n "$temp" ]]; then rm -f -- "$temp"; fi
    if (( status != 0 )); then
        printf 'Stopped during %s.\n' "$phase" >&2
        if [[ -n "$backup" ]]; then printf 'Private backup and logs: %s\n' "$backup" >&2; fi
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_services() {
    local service smtp
    for service in postfix@-.service ccsclient.service gdm.service; do
        systemctl is-active --quiet "$service" || fail "Expected service is inactive: $service"
    done
    smtp=$(ss -H -ltn 'sport = :25')
    [[ -n "$smtp" ]] || fail 'SMTP is not listening on TCP 25.'
}

check_package_db() {
    local audit
    audit=$(dpkg --audit 2>&1) || fail 'Could not audit the package database.'
    [[ -z "$audit" ]] || fail 'The package database contains incomplete operations.'
}

package_version() {
    dpkg-query -W -f='${db:Status-Status} ${Version}\n' "$1" 2>/dev/null |
        awk '$1=="installed" {print $2}'
}

check_no_netcat() {
    local processes
    processes=$(ps -eo comm=)
    if grep -Ex '[[:space:]]*(ncat|nc|netcat|nc\.traditional|nc\.openbsd)[[:space:]]*' >/dev/null <<< "$processes"; then
        fail 'A Netcat process is active. Inspect it before removing packages.'
    fi
}

download_package() {
    local name="$1" version="$2"
    shift 2
    (
        cd -- "$backup/packages"
        timeout 90 apt-get "${apt_network[@]}" "$@" download "$name=$version"
    ) >> "$backup/package-download.log" 2>&1
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -f "$sources" && ! -L "$sources" && -r "$keyring" ]] || fail 'Unexpected APT source file or missing Debian keyring.'
for file in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [[ -f "$file" ]] || continue
    if grep -Ei '^[[:space:]]*(deb(-src)?[[:space:]]|Types:)' "$file" >/dev/null; then
        fail 'Additional repository definitions require review.'
    fi
done
check_services
check_package_db
check_no_netcat
for package in "${packages[@]}"; do
    version=$(package_version "$package" || true)
    if [[ -n "$version" ]]; then
        remove+=("$package")
        versions+=("$version")
    fi
done

phase='backing up and configuring APT sources'
printf '\n===== SIGNED BOOKWORM SOURCES =====\n'
backup=$(mktemp -d /root/afa-state-packages.XXXXXXXX)
mkdir "$backup/packages"
cp -a -- "$sources" "$backup/sources.list.before"
printf 'Private backups: %s\n' "$backup"
printf '%s\n' \
    "deb [signed-by=$keyring] https://deb.debian.org/debian bookworm main contrib non-free non-free-firmware" \
    "deb [signed-by=$keyring] https://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware" \
    "deb [signed-by=$keyring] https://security.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware" \
    > "$backup/sources.list.official"
if ! cmp -s "$backup/sources.list.official" "$backup/sources.list.before"; then
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            count++
            if ($1 != "deb" ||
                $0 !~ /[[:space:]]https?:\/\/snapshot\.debian\.org\/archive\/debian\/20230611\/?[[:space:]]+bookworm[[:space:]]/)
                unexpected=1
        }
        END { exit(count != 1 || unexpected) }
    ' "$backup/sources.list.before" || fail 'The source entries differ from the observed Bookworm snapshot; review first.'
    temp=$(mktemp /etc/apt/.afa-sources.XXXXXXXX)
    cp -a -- "$backup/sources.list.before" "$temp"
    cat "$backup/sources.list.official" > "$temp"
    cmp -s "$sources" "$backup/sources.list.before" || fail 'APT sources changed during preparation.'
    mv -fT -- "$temp" "$sources"
    temp=''
fi

phase='refreshing official package indexes'
timeout 180 apt-get "${apt_network[@]}" -o Acquire::Check-Valid-Until=true update \
    > "$backup/apt-update.log" 2>&1 ||
    fail 'Official source definitions are in place, but the index refresh failed. No package removal was attempted.'
apt-cache policy | awk '
    /security\.debian\.org\/debian-security[[:space:]]+bookworm-security\/main[[:space:]]/ { found=1 }
    END { exit !found }
' || fail 'APT does not show the official Bookworm security index.'
printf 'Official Bookworm, Bookworm updates, and Bookworm security indexes configured; security/main is loaded.\n'

if (( ${#remove[@]} > 0 )); then
    phase='saving exact package archives'
    printf '\n===== PREPARE PACKAGE ROLLBACK =====\n'
    snapshot_ready=false
    for index in "${!remove[@]}"; do
        package="${remove[index]}"
        version="${versions[index]}"
        if ! download_package "$package" "$version"; then
            if [[ "$snapshot_ready" == false ]]; then
                mkdir -p "$backup/snapshot-lists/partial"
                printf 'deb [signed-by=%s] %s bookworm main\n' "$keyring" "$snapshot" > "$backup/snapshot.list"
                snapshot_opts=(
                    -o "Dir::Etc::sourcelist=$backup/snapshot.list"
                    -o Dir::Etc::sourceparts=-
                    -o "Dir::State::lists=$backup/snapshot-lists"
                    -o "Dir::Cache::pkgcache=$backup/snapshot-pkgcache.bin"
                    -o "Dir::Cache::srcpkgcache=$backup/snapshot-srcpkgcache.bin"
                    -o Acquire::Check-Valid-Until=false
                    -o Acquire::Languages=none
                    -o APT::Sandbox::User=root
                )
                timeout 180 apt-get "${apt_network[@]}" "${snapshot_opts[@]}" update \
                    > "$backup/snapshot-update.log" 2>&1 ||
                    fail 'Could not load signed metadata for the original packages. No packages were removed.'
                snapshot_ready=true
            fi
            download_package "$package" "$version" "${snapshot_opts[@]}" ||
                fail "Could not back up exact package $package. No packages were removed."
        fi
        archives=("$backup/packages/${package}_"*.deb)
        [[ ${#archives[@]} == 1 && -s "${archives[0]}" ]] || fail "Expected one saved archive for $package."
        [[ "$(dpkg-deb -f "${archives[0]}" Package)" == "$package" &&
           "$(dpkg-deb -f "${archives[0]}" Version)" == "$version" ]] ||
           fail "Saved archive does not match installed $package."
        printf 'Saved rollback archive: %s %s\n' "$package" "$version"
    done
    (cd -- "$backup/packages" && sha256sum -- *.deb > SHA256SUMS)

    phase='removing only the two approved packages'
    printf '\n===== REMOVE ONLY APPROVED NETCAT PACKAGES =====\n'
    check_package_db
    check_no_netcat
    plan=$(apt-get -s -o Debug::NoLocking=1 remove "${remove[@]}" 2>"$backup/removal-plan.stderr") ||
        fail 'APT removal simulation failed.'
    expected=$(printf '%s\n' "${remove[@]}" | sort)
    actual=$(awk '/^(Inst|Purg|Conf) / {print "unexpected:" $2} /^Remv / {print $2}' <<< "$plan" | sort)
    [[ "$actual" == "$expected" ]] || fail 'The package removal plan changed; no removal was attempted.'
    for index in "${!remove[@]}"; do
        [[ "$(package_version "${remove[index]}" || true)" == "${versions[index]}" ]] ||
            fail 'Installed version changed after the rollback archives were prepared.'
    done
    # dpkg removes only the named packages and refuses to break dependencies.
    dpkg --remove -- "${remove[@]}" > "$backup/dpkg-remove.log" 2>&1 ||
        fail 'dpkg did not complete the requested removal. Check the private log before retrying.'
    printf 'Removed: %s\n' "${remove[*]}"
fi

phase=verification
printf '\n===== VERIFY REQUIRED SERVICES AND PACKAGE STATE =====\n'
check_package_db
check_services
for package in "${packages[@]}"; do
    [[ -z "$(package_version "$package" || true)" ]] || fail "$package is still installed."
done
printf 'Netcat packages are no longer installed. Postfix, GDM and CCS Client remain active; SMTP port 25 is listening.\n'
printf 'No packages were installed or upgraded. Undo sources by restoring sources.list.before and refreshing APT; package archives are in %s/packages.\n' "$backup"
