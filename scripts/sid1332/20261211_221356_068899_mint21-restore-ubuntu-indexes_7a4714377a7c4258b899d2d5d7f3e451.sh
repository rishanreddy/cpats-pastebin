#!/usr/bin/env bash
# Arc Foundry Mint 21. Restore signed Ubuntu update indexes; simulate package updates.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release &&
    grep -Exq 'UBUNTU_CODENAME="?jammy"?' /etc/os-release || fail 'Expected Mint 21 with Ubuntu Jammy base.'
[[ $(dpkg --print-architecture) == amd64 ]] || fail 'Expected the amd64 image.'
keyring=/usr/share/keyrings/ubuntu-archive-keyring.gpg
[[ -s $keyring ]] && dpkg-query -S "$keyring" 2>/dev/null | grep -Fq "ubuntu-keyring: $keyring" ||
    fail 'Ubuntu archive keyring is unavailable.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
dpkg_check=$(dpkg --audit 2>/dev/null) && [[ -z $dpkg_check ]] || fail 'Package database requires local review.'
backup=$(mktemp -d /root/mint21-ubuntu-indexes.XXXXXXXX) || exit 2
printf 'Private APT logs: %s\n' "$backup"
target=/etc/apt/sources.list.d/mint21-official-jammy-updates.list
cache_args=(-o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache=)
suite_present() {
    local suite=$1
    awk -v suite="$suite" '
        $1=="release" {
            sub(/^[[:blank:]]*release[[:blank:]]+/, "")
            if ($0 ~ /(^|,)o=Ubuntu(,|$)/ && $0 ~ ("(^|,)a=" suite "(,|$)")) found=1
        }
        END {exit !found}
    '
}
policy=$(apt-cache "${cache_args[@]}" policy 2>/dev/null) || fail 'Could not check cached APT policy.'
if ! suite_present jammy-updates <<<"$policy" || ! suite_present jammy-security <<<"$policy"; then
    [[ ! -e $target && ! -L $target ]] || fail 'Managed source already exists but its indexes are incomplete.'
    sources=(/etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)
    [[ ! -f /etc/apt/sources.list ]] || sources+=(/etc/apt/sources.list)
    stage="$backup/jammy.list"
    : >"$stage"
    for suite in jammy-updates jammy-security; do
        if suite_present "$suite" <<<"$policy"; then continue; fi
        if (( ${#sources[@]} )) &&
            grep -Eqi "^[[:blank:]]*(deb[[:blank:]]|Suites:)[^#]*[[:blank:]]$suite([[:blank:]]|$)" "${sources[@]}"; then
            fail "An existing source mentions $suite. Review it before adding a duplicate."
        fi
        server=archive.ubuntu.com
        [[ $suite != jammy-security ]] || server=security.ubuntu.com
        printf 'deb [signed-by=%s] https://%s/ubuntu %s main restricted universe multiverse\n' "$keyring" "$server" "$suite" >>"$stage"
    done
    apt-get -o "Dir::Etc::sourcelist=$stage" -o Dir::Etc::sourceparts=- \
        -o APT::Get::List-Cleanup=0 -o APT::Update::Error-Mode=any \
        -o Acquire::AllowInsecureRepositories=false -o Acquire::Retries=1 \
        -o Acquire::https::Timeout=35 update >"$backup/update.log" 2>&1 ||
        fail 'Could not fetch verified Ubuntu indexes. See private update.log.'
    [[ ! -e $target && ! -L $target ]] || fail 'A source file appeared while refreshing indexes.'
    install -m 0644 "$stage" "$target" || fail 'Could not enable the verified sources.'
    if ! policy=$(apt-cache "${cache_args[@]}" policy 2>/dev/null) ||
        ! suite_present jammy-updates <<<"$policy" || ! suite_present jammy-security <<<"$policy"; then
        cmp -s "$stage" "$target" && rm -- "$target"
        fail 'Could not verify both signed suites in APT policy. Check the private log.'
    fi
fi
echo 'OK      Official Ubuntu jammy-updates and jammy-security indexes are visible.'
apt-get -s --no-remove upgrade >"$backup/upgrade.plan" 2>&1 || fail 'Package plan simulation failed.'
awk '
    /^Inst / {
        n++
        if ($2 ~ /^(apache2|sudo|linux-generic|openssh-client|openssl)(:amd64)?$/) print "Update available:", $2
    }
    END {printf "Simulated upgrades: %d\n",n}
' "$backup/upgrade.plan"
echo 'OK      This run refreshed indexes and simulated package changes.'
