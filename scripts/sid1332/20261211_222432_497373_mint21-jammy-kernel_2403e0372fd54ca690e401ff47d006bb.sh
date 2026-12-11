#!/usr/bin/env bash
# Arc Foundry Mint 21. Install the signed Jammy 5.15 generic kernel and keep the running kernel.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release &&
    grep -Exq 'UBUNTU_CODENAME="?jammy"?' /etc/os-release || fail 'Expected Linux Mint 21 with Ubuntu Jammy base.'
[[ $(dpkg --print-architecture) == amd64 ]] || fail 'Expected amd64.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
keyring=/usr/share/keyrings/ubuntu-archive-keyring.gpg
[[ -s $keyring ]] || fail 'Ubuntu archive keyring is unavailable.'
running=$(uname -r)
[[ $running =~ ^5[.]15[.]0-[0-9]+-generic$ && -s /boot/vmlinuz-$running && -s /boot/initrd.img-$running &&
    -s /boot/grub/grub.cfg ]] || fail 'Expected an installed, bootable generic 5.15 kernel and GRUB.'
available_root=$(df -Pk / | awk 'NR==2 {print $4}')
available_boot=$(df -Pk /boot | awk 'NR==2 {print $4}')
[[ $available_root =~ ^[0-9]+$ && $available_boot =~ ^[0-9]+$ ]] &&
    (( available_root >= 2000000 && available_boot >= 350000 )) ||
    fail 'Need at least 2 GB free on / and 350 MB free on /boot before installing.'
pending=$(dpkg --audit 2>/dev/null) && [[ -z $pending ]] || fail 'dpkg has pending work.'
[[ $(dpkg-query -W -f='${db:Status-Status}' linux-generic 2>/dev/null) == installed ]] ||
    fail 'The expected linux-generic metapackage is not installed.'
installed=$(dpkg-query -W -f='${Version}' linux-generic) || exit 1
backup=$(mktemp -d /root/mint21-kernel.XXXXXXXX) || exit 2
printf 'Private boot recovery records and package logs: %s\n' "$backup"
cp -a /boot/grub/grub.cfg /etc/default/grub "$backup/" || fail 'Could not save GRUB configuration.'
printf '%s\n' "$running" >"$backup/kernel.before"
printf 'deb [signed-by=%s] https://security.ubuntu.com/ubuntu jammy-security main restricted universe multiverse\n' "$keyring" >"$backup/security.list"
printf 'deb [signed-by=%s] https://archive.ubuntu.com/ubuntu jammy-updates main restricted universe multiverse\n' "$keyring" >>"$backup/security.list"
sources=(-o "Dir::Etc::sourcelist=$backup/security.list" -o Dir::Etc::sourceparts=-)
candidate=$(apt-cache "${sources[@]}" -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy linux-generic 2>/dev/null |
    awk '$1=="Candidate:" {print $2}')
[[ $candidate =~ ^5[.]15[.]0[.-]([0-9]+)[.][0-9]+$ ]] || fail 'No signed Jammy generic 5.15 candidate found.'
release="5.15.0-${BASH_REMATCH[1]}-generic"
if ! dpkg --compare-versions "$candidate" gt "$installed"; then
    [[ -s /boot/vmlinuz-$release && -s /boot/initrd.img-$release ]] ||
        fail 'No newer candidate and expected boot artifacts are missing.'
    printf 'OK      Kernel package already up to date. Installed: %s. Running: %s.\n' "$release" "$running"
    exit 0
fi
apt=(apt-get "${sources[@]}" --no-remove --no-install-recommends
    -o APT::Get::AutomaticRemove=false -o APT::Get::AllowUnauthenticated=false
    -o DPkg::Lock::Timeout=120 -o Acquire::https::Timeout=30 -o Acquire::Retries=1
    -o Dpkg::Options::=--force-confold)
"${apt[@]}" -s install "linux-generic=$candidate" >"$backup/install.plan" 2>&1 ||
    fail 'Kernel dependency simulation failed. See the private plan.'
while read -r action package _; do
    case $action in
        Inst|Conf)
            case "${package%%:*}" in
                linux-generic|linux-image-generic|linux-headers-generic|linux-image-"$release"|linux-modules-"$release"|linux-modules-extra-"$release"|linux-headers-"$release"|linux-headers-"${release%-generic}") ;;
                *) fail "Unexpected dependency in the kernel plan: $package."; ;;
            esac ;;
        Remv|Purg) fail "The kernel plan would remove $package." ;;
    esac
done <"$backup/install.plan"
printf 'Installing %s. Keeping %s as the fallback.\n' "$release" "$running"
"${apt[@]}" -y install "linux-generic=$candidate" </dev/null >"$backup/install.log" 2>&1 ||
    fail 'Kernel installation did not complete. Keep the VM running and review install.log.'
pending=$(dpkg --audit 2>/dev/null) && [[ -z $pending ]] &&
    [[ $(package_version=$(dpkg-query -W -f='${Version}' linux-generic) && printf '%s' "$package_version") == "$candidate" ]] &&
    [[ $(dpkg-query -W -f='${db:Status-Status}' "linux-image-$release" 2>/dev/null) == installed ]] &&
    [[ -s /boot/vmlinuz-$release && -s /boot/initrd.img-$release && -s /boot/vmlinuz-$running && -s /boot/initrd.img-$running ]] &&
    grep -Fq "vmlinuz-$release" /boot/grub/grub.cfg && grep -Fq "vmlinuz-$running" /boot/grub/grub.cfg ||
    fail 'New kernel or fallback did not verify in GRUB. Review on the VM before rebooting.'
printf 'OK      Installed %s. GRUB still has the running fallback %s.\n' "$release" "$running"
echo 'LOCAL   Reboot separately when ready, then verify uname -r and test the wiki.'
