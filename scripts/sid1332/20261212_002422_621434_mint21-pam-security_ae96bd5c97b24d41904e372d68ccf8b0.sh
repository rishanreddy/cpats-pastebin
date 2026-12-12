#!/usr/bin/env bash
# Approved scope: exact Ubuntu security updates for the four installed PAM packages; preserve existing PAM policies.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
umask 077
shopt -s nullglob
(( EUID == 0 )) || exit 2
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2
packages=(libpam0g libpam-modules libpam-modules-bin libpam-runtime)
declare -A before wanted
specs=()
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
health_ok() {
    local admin path
    visudo -c >/dev/null 2>&1 || return 1
    for admin in "${admins[@]}"; do sudo -l -U "$admin" -u root -- /usr/bin/id >/dev/null 2>&1 || return 1; done
    /bin/bash --noprofile --norc -c '[[ $((1+1)) == 2 ]]' || return 1
    systemctl is-active --quiet apache2.service && systemctl is-active --quiet lightdm.service &&
        systemctl is-active --quiet polkit.service || return 1
    for path in / /docs/; do
        [[ $(curl --noproxy '*' -s -o /dev/null --max-time 10 -w '%{http_code}' "http://wiki.arcfoundry.local$path") == 200 ]] || return 1
    done
}
health_ok || { echo 'Required-service/admin preflight failed; no packages changed.'; exit 2; }
[[ -z $(dpkg --audit) ]] || { echo 'Package database needs review.'; exit 2; }
for pkg in "${packages[@]}"; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg") == installed ]] || { echo 'Expected package missing; leaving pending.'; exit 2; }
    before[$pkg]=$(dpkg-query -W -f='${Version}' "$pkg")
    policy=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$pkg")
    candidate=$(awk '$1=="Candidate:"{print $2;exit}' <<<"$policy")
    expected=1.4.0-11ubuntu2.8
    [[ $candidate == "$expected" ]] || { echo 'Candidate differs from the reviewed version; leaving pending.'; exit 2; }
    dpkg --compare-versions "$candidate" ge "${before[$pkg]}" || exit 2
    # Require the exact candidate version to be offered by the official Jammy security index.
    awk -v version="$candidate" '
        $1=="***"{active=($2==version);next}
        NF==2 && $2~/^[0-9]+$/{active=($1==version);next}
        active && $2=="https://security.ubuntu.com/ubuntu" && $3~/^jammy-security\//{found=1}
        END{exit !found}
    ' <<<"$policy" || { echo 'Official security candidate verification failed; leaving pending.'; exit 2; }
    wanted[$pkg]=$candidate
    specs+=("$pkg=$candidate")
done
backup=$(mktemp -d /root/mint21-pam-security.XXXXXXXX)
mkdir "$backup/old" "$backup/new" "$backup/new/partial"
cp -a /etc/pam.d "$backup/pam.d"
cp -a /etc/security "$backup/security"
allowed=" ${packages[*]} "
validate_plan() {
    awk -v allowed="$allowed" '
        /^(Remv|Purg) /{bad=1}
        /^Inst /{pkg=$2;sub(/:.*/,"",pkg);if(!index(allowed," " pkg " "))bad=1;n++}
        END{exit bad}
    ' "$1"
}
apt-get -s --only-upgrade --no-install-recommends install "${specs[@]}" >"$backup/plan" 2>&1
validate_plan "$backup/plan" || { echo 'Plan changes unapproved packages; leaving pending.'; exit 2; }
old_debs=()
for pkg in "${packages[@]}"; do
    (cd "$backup/old" && apt-get -o APT::Get::AllowUnauthenticated=false -o Acquire::Retries=1 -o Acquire::https::Timeout=25 -o Acquire::http::Timeout=25 download "$pkg=${before[$pkg]}") >>"$backup/download-old.log" 2>&1 || { echo 'Exact recovery package unavailable; no update installed.'; exit 2; }
    found=no
    for file in "$backup/old/"*.deb; do
        if [[ $(dpkg-deb -f "$file" Package) == "$pkg" && $(dpkg-deb -f "$file" Version) == "${before[$pkg]}" ]]; then
            old_debs+=("$file"); found=yes; break
        fi
    done
    [[ $found == yes ]] || { echo 'Recovery package identity could not be verified.'; exit 2; }
done
apt_opts=(-o "Dir::Cache::archives=$backup/new/" -o APT::Get::AllowUnauthenticated=false -o APT::Get::AutomaticRemove=false -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold)
apt-get "${apt_opts[@]}" -y --download-only --only-upgrade --no-remove --no-install-recommends install "${specs[@]}" >"$backup/download-new.log" 2>&1
for pkg in "${packages[@]}"; do
    [[ $(dpkg-query -W -f='${Version}' "$pkg") == "${before[$pkg]}" ]] || { echo 'Installed version changed during preparation; leaving pending.'; exit 2; }
    found=no
    for file in "$backup/new/"*.deb; do
        if [[ $(dpkg-deb -f "$file" Package) == "$pkg" && $(dpkg-deb -f "$file" Version) == "${wanted[$pkg]}" ]]; then found=yes; break; fi
    done
    [[ $found == yes || ${wanted[$pkg]} == "${before[$pkg]}" ]] || { echo 'Verified candidate archive missing; no install.'; exit 2; }
done
apt-get -s --only-upgrade --no-install-recommends install "${specs[@]}" >"$backup/final-plan" 2>&1
validate_plan "$backup/final-plan" || { echo 'Dependency plan changed; no install.'; exit 2; }
rollback() {
    local rc=$?
    trap - ERR
    set +e
    if dpkg --force-confold -i "${old_debs[@]}" >"$backup/rollback.log" 2>&1; then
        cp -a "$backup/pam.d/." /etc/pam.d/
        cp -a "$backup/security/." /etc/security/
        echo 'Prior package versions and saved configuration restoration attempted.'
    else echo 'Package recovery needs local administrator review; exact archives and logs are saved.'; fi
    health_ok && echo 'Wiki, shell and sudo authorization verify after recovery.'
    exit "$rc"
}
trap rollback ERR
apt-get "${apt_opts[@]}" -y --no-download --only-upgrade --no-remove --no-install-recommends install "${specs[@]}" >"$backup/install.log" 2>&1
for pkg in "${packages[@]}"; do [[ $(dpkg-query -W -f='${Version}' "$pkg") == "${wanted[$pkg]}" ]]; done
# Preserve the approved locally customized policies if package maintainer scripts regenerated them.
while IFS= read -r -d '' original; do
    relative=${original#"$backup/pam.d/"}
    if ! cmp -s "$original" "/etc/pam.d/$relative"; then
        cp -a -- "$original" "/etc/pam.d/$relative"
    fi
    cmp -s "$original" "/etc/pam.d/$relative"
done < <(find "$backup/pam.d" -type f -print0)
[[ -z $(dpkg --audit) ]]
health_ok
trap - ERR
for pkg in "${packages[@]}"; do printf 'OK %s version=%s\n' "$pkg" "${wanted[$pkg]}"; done
echo 'OK Saved PAM policy files preserved and verified; shell works; all seven admin sudo policies verify; wiki home/docs HTTP 200.'
printf 'Exact recovery packages and private logs: %s\n' "$backup"
echo 'Test an administrator password in a separate terminal before closing your current session.'
