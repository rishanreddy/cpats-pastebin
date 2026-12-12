#!/usr/bin/env bash
# Approved scope: OpenSSL/libssl3 exact security upgrade and Apache restart, with verified recovery archives.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
umask 077
shopt -s nullglob
(( EUID == 0 )) || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
old=3.0.2-0ubuntu1.6
new=3.0.2-0ubuntu1.31
packages=(openssl libssl3)
declare -A recovery_sha=(
 [openssl]=c799eec8b27e77a6f346f3332a6364a0b2c3119613726f027fcb62fb2279b015
 [libssl3]=91d12df7bb44070f67e32b6e719554c200d01e6b1afb6daf6d0ffcdd8a3107be
)
health_ok() {
    local path digest
    apache2ctl configtest >/dev/null 2>&1 || return 1
    systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service || return 1
    visudo -c >/dev/null 2>&1 || return 1
    sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1 || return 1
    digest=$(printf test | openssl dgst -sha256) || return 1
    [[ ${digest##* } == 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08 ]] || return 1
    for path in / /docs/; do
        [[ $(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path") == 200 ]] || return 1
    done
    [[ $(curl -s -o /dev/null --max-time 20 -w '%{http_code}' https://raw.githubusercontent.com/rishanreddy/cpats-pastebin/main/runner.sh) == 200 ]]
}
health_ok || { echo 'Preflight health failed; no update installed.'; exit 2; }
[[ -z $(dpkg --audit) ]] || { echo 'Package database needs review.'; exit 2; }
[[ $(dpkg --print-architecture) == amd64 ]] || exit 2
for pkg in "${packages[@]}"; do
    [[ $(dpkg-query -W -f='${Version}' "$pkg") == "$old" ]] || { echo 'Installed version differs from reviewed baseline; leaving pending.'; exit 2; }
    policy=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$pkg")
    [[ $(awk '$1=="Candidate:"{print $2;exit}' <<<"$policy") == "$new" ]] || exit 2
    awk -v version="$new" '
        $1=="***"{active=($2==version);next}
        NF==2 && $2~/^[0-9]+$/{active=($1==version);next}
        active && $2=="https://security.ubuntu.com/ubuntu" && $3~/^jammy-security\//{found=1}
        END{exit !found}
    ' <<<"$policy" || { echo 'Official security candidate verification failed.'; exit 2; }
done
backup=$(mktemp -d /root/mint21-openssl-security.XXXXXXXX)
mkdir "$backup/old" "$backup/new" "$backup/new/partial"
cp -a /etc/ssl "$backup/ssl"
cp -a /etc/apache2 "$backup/apache2"
specs=("openssl=$new" "libssl3=$new")
validate_plan() {
    awk '/^(Remv|Purg) /{bad=1} /^Inst /{p=$2;sub(/:.*/,"",p);if(p!="openssl" && p!="libssl3")bad=1;n++} END{exit(bad || n!=2)}' "$1"
}
apt-get -s --only-upgrade --no-remove install "${specs[@]}" >"$backup/plan" 2>&1
validate_plan "$backup/plan" || { echo 'Plan exceeds the reviewed two packages; leaving pending.'; exit 2; }
old_debs=()
base=https://launchpad.net/~ubuntu-security/+archive/ubuntu/ppa/+build/24138256/+files
for pkg in "${packages[@]}"; do
    file=$backup/old/${pkg}_${old}_amd64.deb
    curl -fLsS --retry 1 --connect-timeout 15 --max-time 90 -o "$file" "$base/${pkg}_${old}_amd64.deb" >>"$backup/recovery-download.log" 2>&1 || { echo 'Recovery archive unavailable; no install.'; exit 2; }
    actual=$(sha256sum "$file"); actual=${actual%% *}
    [[ $actual == "${recovery_sha[$pkg]}" ]] &&
        [[ $(dpkg-deb -f "$file" Package) == "$pkg" && $(dpkg-deb -f "$file" Version) == "$old" && $(dpkg-deb -f "$file" Architecture) == amd64 ]] || { echo 'Recovery identity/checksum verification failed; no install.'; exit 2; }
    old_debs+=("$file")
done
apt_opts=(-o "Dir::Cache::archives=$backup/new/" -o APT::Get::AllowUnauthenticated=false -o APT::Get::AutomaticRemove=false -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold)
apt-get "${apt_opts[@]}" -y --download-only --only-upgrade --no-remove install "${specs[@]}" >"$backup/download-new.log" 2>&1
for pkg in "${packages[@]}"; do
    [[ $(dpkg-query -W -f='${Version}' "$pkg") == "$old" ]] || exit 2
    found=no
    for file in "$backup/new/"*.deb; do
        [[ $(dpkg-deb -f "$file" Package) != "$pkg" || $(dpkg-deb -f "$file" Version) != "$new" ]] || { found=yes; break; }
    done
    [[ $found == yes ]] || { echo 'Security archive missing; no install.'; exit 2; }
done
apt-get -s --only-upgrade --no-remove install "${specs[@]}" >"$backup/final-plan" 2>&1
validate_plan "$backup/final-plan" || exit 2
rollback() {
    local rc=$?
    trap - ERR
    set +e
    if dpkg --force-confold -i "${old_debs[@]}" >"$backup/rollback.log" 2>&1; then
        cp -a "$backup/ssl/." /etc/ssl/
        cp -a "$backup/apache2/." /etc/apache2/
        apache2ctl configtest >>"$backup/rollback.log" 2>&1 && systemctl restart apache2.service >>"$backup/rollback.log" 2>&1
        echo 'Prior package/configuration restoration attempted.'
    else echo 'Recovery needs local administrator attention; verified archives and logs are saved.'; fi
    health_ok && echo 'Wiki, HTTPS, OpenSSL and admin policy verify after recovery.'
    exit "$rc"
}
trap rollback ERR
apt-get "${apt_opts[@]}" -y --no-download --only-upgrade --no-remove install "${specs[@]}" >"$backup/install.log" 2>&1
for pkg in "${packages[@]}"; do [[ $(dpkg-query -W -f='${Version}' "$pkg") == "$new" ]]; done
apache2ctl configtest >"$backup/apache-check.log" 2>&1
systemctl restart apache2.service >>"$backup/apache-check.log" 2>&1
[[ -z $(dpkg --audit) ]]
health_ok
trap - ERR
echo 'OK OpenSSL and libssl3 updated to 3.0.2-0ubuntu1.31; package database clean.'
echo 'OK Apache restarted; wiki home/docs and GitHub HTTPS HTTP 200; OpenSSL digest self-test passed.'
printf 'Exact checksum-verified recovery archives and private configuration backups: %s\n' "$backup"
