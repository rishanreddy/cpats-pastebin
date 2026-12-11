#!/usr/bin/env bash
# Approved Debian 12 upgrades: sudo, Chromium and its two companion packages.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077

browser_version=156.0.8078.149-1~deb12u1
sudo_version=1.9.13p3-1+deb12u4
packages=(sudo chromium chromium-common chromium-sandbox)
before=(1.9.13p3-1 113.0.5672.126-1 113.0.5672.126-1 113.0.5672.126-1)
after=("$sudo_version" "$browser_version" "$browser_version" "$browser_version")
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
users=("${admins[@]}" bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner
       rlebeau sstorm jstorm clang)
requests=()
archives=()
backup=''
attempted=false
verified=false
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
network=(-o Acquire::Retries=1 -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25
         -o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false
         -o APT::Get::AllowUnauthenticated=false -o APT::Update::Error-Mode=any)
install_opts=(-o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confdef
              -o Dpkg::Options::=--force-confold --no-install-recommends --no-remove)

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
    local status=$? index current changed=false
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ "$attempted" == true && "$verified" == false ]]; then
        for index in "${!packages[@]}"; do
            current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}" 2>/dev/null)
            if [[ "$current" != "installed ${before[index]}" ]]; then changed=true; fi
        done
        if [[ "$changed" == true ]]; then
            if browser_closed &&
                apt-get "${network[@]}" "${install_opts[@]}" --allow-downgrades -y install "${archives[@]}" \
                    > "$backup/rollback.log" 2>&1 &&
                visudo -c >> "$backup/rollback.log" 2>&1; then
                printf 'Restored the saved package versions. The browser dependency may remain installed.\n' >&2
            else
                printf 'Package rollback needs review. The original packages and private logs are in the backup.\n' >&2
            fi
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

browser_closed() {
    local processes
    processes=$(ps -eo comm=) || return 1
    ! grep -Ex '[[:space:]]*(chromium|chromium-browser|chrome_crashpad)[[:space:]]*' >/dev/null <<< "$processes"
}

check_services() {
    local service name
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    visudo -c >/dev/null 2>&1 || fail 'Sudo configuration did not validate.'
    for name in "${admins[@]}"; do
        sudo -n -l -U "$name" -- /usr/bin/true >/dev/null 2>&1 ||
            fail "The expected sudo policy for $name is missing."
    done
}

check_versions() {
    local index current
    for index in "${!packages[@]}"; do
        current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}")
        [[ "$current" == "installed ${before[index]}" ]] ||
            fail "Installed ${packages[index]} version differs from the approved starting state."
    done
}

download_archive() {
    local package="$1" version="$2"
    shift 2
    (
        cd -- "$backup/packages"
        timeout 160 apt-get "${network[@]}" "$@" download "$package=$version"
    ) >> "$backup/download.log" 2>&1
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -r "$keyring" ]] || fail 'Official Debian archive keyring is missing.'
browser_closed || fail 'Chromium or its crash handler is still running. Close it before retrying.'
check_services
check_versions
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
df -Pk /root /usr | awk 'NR>1 && $4<1048576 { low=1 } END { exit low }' ||
    fail 'Less than 1 GiB is free on a filesystem used for the backup or upgrade.'

printf '\n===== BACK UP SUDO CONFIGURATION AND ROLLBACK PACKAGES =====\n'
backup=$(mktemp -d /root/afa-state-sudo-chromium.XXXXXXXX)
mkdir "$backup/packages" "$backup/profiles"
cp -a -- /etc/sudoers /etc/sudoers.d /etc/pam.d/sudo "$backup/"
if [[ -f /etc/sudo.conf ]]; then cp -a -- /etc/sudo.conf "$backup/"; fi
printf 'Private backup: %s\n' "$backup"
snapshot_ready=false
for index in "${!packages[@]}"; do
    name="${packages[index]}"
    version="${before[index]}"
    requests+=("$name=${after[index]}")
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
                fail 'Signed historical metadata could not be loaded; no packages were upgraded.'
            snapshot_ready=true
        fi
        download_archive "$name" "$version" "${snapshot_opts[@]}" ||
            fail "Could not back up the installed version of $name; no packages were upgraded."
    fi
    candidate=("$backup/packages/${name}_"*.deb)
    [[ ${#candidate[@]} == 1 && -s "${candidate[0]}" &&
       "$(dpkg-deb -f "${candidate[0]}" Package)" == "$name" &&
       "$(dpkg-deb -f "${candidate[0]}" Version)" == "$version" ]] ||
        fail "Could not validate the rollback archive for $name."
    archives+=("${candidate[0]}")
    printf 'Saved verified rollback package: %s %s\n' "$name" "$version"
done
(cd -- "$backup/packages" && sha256sum -- *.deb > SHA256SUMS)

printf '\n===== BACK UP CLOSED CHROMIUM PROFILES =====\n'
browser_closed || fail 'Chromium reopened during the package backups; no packages were upgraded.'
count=0
for name in "${users[@]}"; do
    entry=$(getent passwd "$name") || fail "Authorized account is unavailable: $name."
    IFS=: read -r user placeholder uid gid gecos home shell <<< "$entry"
    [[ "$home" == "/home/$name" ]] || fail "Unexpected home directory for $name."
    profile="$home/.config/chromium"
    if [[ -e "$profile" || -L "$profile" ]]; then
        [[ -d "$profile" && ! -L "$profile" ]] || fail "Review the Chromium profile path for $name."
        mkdir "$backup/profiles/$name"
        cp -a -- "$profile" "$backup/profiles/$name/"
        count=$((count + 1))
    fi
done
printf 'Privately backed up %d Chromium profiles.\n' "$count"
browser_closed || fail 'Chromium reopened; no packages were upgraded.'

printf '\n===== SIMULATE AND APPLY ONLY THE APPROVED UPGRADES =====\n'
check_versions
plan=$(apt-get -s -o Debug::NoLocking=1 --no-install-recommends --only-upgrade install "${requests[@]}" 2>"$backup/plan.stderr") ||
    fail 'APT upgrade simulation failed.'
awk -v requested="${packages[*]}" '
    BEGIN { n=split(requested, list, " "); for (i=1;i<=n;i++) approved[list[i]]=1 }
    /^(Remv|Purg) / { bad=1 }
    /^Inst / {
        name=$2
        sub(/:[a-z0-9-]+$/, "", name)
        if (name in approved) {
            ok[name]++
            if ($3 !~ /^\[/) bad=1
        } else if (name!="libharfbuzz-subset0" || $3 ~ /^\[/) bad=1
    }
    END {
        for (name in approved) if (ok[name]!=1) bad=1
        exit bad
    }
' <<< "$plan" || fail 'The current upgrade plan differs from the approved changes.'
browser_closed || fail 'Chromium reopened before installation.'
attempted=true
apt-get "${network[@]}" "${install_opts[@]}" --only-upgrade -y install "${requests[@]}" \
    > "$backup/apt-upgrade.log" 2>&1 || fail 'The package upgrade did not complete.'

printf '\n===== VERIFY UPGRADED PACKAGES AND REQUIRED SERVICES =====\n'
for index in "${!packages[@]}"; do
    name="${packages[index]}"
    current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$name")
    [[ "$current" == "installed ${after[index]}" ]] || fail "$name did not reach the approved version."
    printf '%s: %s\n' "$name" "${after[index]}"
done
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
check_services
verified=true
printf 'Sudo policy validates, all seven admins retain sudo access, and SSH, Postfix, GDM and CCS Client are active.\n'
printf 'Private package, profile, and sudo-configuration backups: %s\n' "$backup"
