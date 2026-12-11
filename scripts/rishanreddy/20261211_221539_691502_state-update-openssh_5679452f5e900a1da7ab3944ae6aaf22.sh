#!/usr/bin/env bash
# Approved: upgrade the Debian 12 OpenSSH packages and the matching OpenSSL pair.
set -Eeuo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 NEEDRESTART_MODE=l
umask 077

packages=(openssh-server openssh-client openssh-sftp-server openssl libssl3)
old=(1:9.2p1-2 1:9.2p1-2 1:9.2p1-2 3.0.9-1 3.0.9-1)
new=(1:9.2p1-2+deb12u10 1:9.2p1-2+deb12u10 1:9.2p1-2+deb12u10 3.0.22-1~deb12u2 3.0.22-1~deb12u2)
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
package_changes_in_scope() {
    awk -v names="${packages[*]}" -v require_all="$1" '
        BEGIN { n=split(names, list, " "); for (i=1;i<=n;i++) approved[list[i]]=1 }
        /^(Remv|Purg) / { bad=1 }
        /^Inst / {
            name=$2
            sub(/:[a-z0-9-]+$/, "", name)
            if (!(name in approved) || $3 !~ /^\[/) bad=1
            seen[name]++
        }
        END {
            if (require_all=="yes") for (name in approved) if (seen[name]!=1) bad=1
            exit bad
        }
    '
}

cleanup() {
    local status=$? index current changed=false plan
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ "$attempted" == true && "$verified" == false ]]; then
        for index in "${!packages[@]}"; do
            current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}" 2>/dev/null)
            if [[ "$current" != "installed ${old[index]}" ]]; then changed=true; fi
        done
        if [[ "$changed" == true ]]; then
            if plan=$(apt-get -s --no-install-recommends --no-remove --allow-downgrades install "${archives[@]}" \
                2>"$backup/rollback-plan.stderr") &&
                package_changes_in_scope no <<< "$plan" &&
                apt-get "${network[@]}" "${install_opts[@]}" --allow-downgrades -y install "${archives[@]}" \
                    > "$backup/rollback.log" 2>&1 &&
                /usr/sbin/sshd -t >> "$backup/rollback.log" 2>&1 &&
                systemctl is-active --quiet ssh.service; then
                printf 'The saved package versions were restored and SSH is active.\n' >&2
            else
                printf 'OpenSSH rollback needs review; original packages and private logs are backed up.\n' >&2
            fi
        fi
    fi
    if (( status != 0 )) && [[ -n "$backup" ]]; then printf 'Private backup: %s\n' "$backup" >&2; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_policy() {
    /usr/sbin/sshd -t >/dev/null 2>&1 || fail 'SSH configuration did not validate.'
    /usr/sbin/sshd -T 2>/dev/null | awk '
        $1=="permitrootlogin" && $2=="no" { root=1 }
        $1=="x11forwarding" && $2=="no" { x11=1 }
        $1=="passwordauthentication" && $2=="yes" { password=1 }
        $1=="permitemptypasswords" && $2=="no" { empty=1 }
        $1=="usepam" && $2=="yes" { pam=1 }
        END { exit !(root && x11 && password && empty && pam) }
    ' || fail 'One of the expected SSH authentication settings differs.'
}

check_services() {
    local service port listening
    for service in ssh.service postfix@-.service gdm.service ccsclient.service; do
        systemctl is-active --quiet "$service" || fail "$service is not active."
    done
    for port in 22 25; do
        listening=$(ss -H -ltn "sport = :$port")
        [[ -n "$listening" ]] || fail "TCP $port is not listening."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || fail 'UFW is not active.'
}

check_versions() {
    local index current
    for index in "${!packages[@]}"; do
        current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}")
        [[ "$current" == "installed ${old[index]}" ]] ||
            fail "Installed ${packages[index]} version differs from the approved starting state."
    done
}

download_archive() {
    local name="$1" version="$2"
    shift 2
    (
        cd -- "$backup/packages"
        timeout 120 apt-get "${network[@]}" "$@" download "$name=$version"
    ) >> "$backup/download.log" 2>&1
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -r "$keyring" ]] || fail 'Official Debian archive keyring is missing.'
check_policy
check_services
check_versions
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
if systemctl is-active --quiet apt-daily-upgrade.service; then
    fail 'Another upgrade is already running. Retry when it finishes.'
fi

printf '\n===== BACK UP SSH CONFIGURATION AND ORIGINAL PACKAGES =====\n'
backup=$(mktemp -d /root/afa-state-openssh.XXXXXXXX)
mkdir "$backup/packages" "$backup/config"
for file in /etc/ssh/sshd_config /etc/ssh/sshd_config.d /etc/default/ssh; do
    if [[ -e "$file" ]]; then cp -a -- "$file" "$backup/config/"; fi
done
printf 'Private backup: %s\n' "$backup"
snapshot_ready=false
for index in "${!packages[@]}"; do
    name="${packages[index]}"
    version="${old[index]}"
    requests+=("$name=${new[index]}")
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
            fail "Could not back up the installed $name version; no packages were upgraded."
    fi
    candidate=("$backup/packages/${name}_"*.deb)
    [[ ${#candidate[@]} == 1 && -s "${candidate[0]}" &&
       "$(dpkg-deb -f "${candidate[0]}" Package)" == "$name" &&
       "$(dpkg-deb -f "${candidate[0]}" Version)" == "$version" ]] ||
        fail "Could not validate the original $name archive."
    archives+=("${candidate[0]}")
    printf 'Saved rollback archive for %s %s.\n' "$name" "$version"
done
(cd -- "$backup/packages" && sha256sum -- *.deb > SHA256SUMS)

printf '\n===== UPGRADE THE APPROVED PACKAGES =====\n'
check_versions
check_policy
plan=$(apt-get -s -o Debug::NoLocking=1 --no-install-recommends --only-upgrade install "${requests[@]}" \
    2>"$backup/plan.stderr") || fail 'The upgrade simulation failed.'
package_changes_in_scope yes <<< "$plan" || fail 'The current upgrade plan differs from the approved package list.'
attempted=true
apt-get "${network[@]}" "${install_opts[@]}" --only-upgrade -y install "${requests[@]}" \
    > "$backup/apt-upgrade.log" 2>&1 || fail 'The OpenSSH and OpenSSL upgrade did not complete.'

printf '\n===== VERIFY UPDATED VERSIONS, SSH POLICY AND REQUIRED SERVICES =====\n'
for index in "${!packages[@]}"; do
    current=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${packages[index]}")
    [[ "$current" == "installed ${new[index]}" ]] || fail "Unexpected post-upgrade version for ${packages[index]}."
    printf '%s: %s\n' "${packages[index]}" "${new[index]}"
done
[[ -z "$(dpkg --audit)" ]] || fail 'The package database contains incomplete operations.'
check_policy
check_services
verified=true
printf 'Hardened SSH settings are preserved, SSH is listening on TCP 22, and Postfix remains active on TCP 25.\n'
printf 'Private rollback packages and SSH configuration backups: %s\n' "$backup"
