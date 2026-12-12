#!/usr/bin/env bash
# READ ONLY: cached core-package candidates and exact upgrade simulation. No index refresh or install.
set -uo pipefail
export LC_ALL=C
targets=()
echo '=== Core security package candidates ==='
for pkg in openssl libssl3 bash libc6 libc-bin libpam0g libpam-modules libpam-modules-bin libpam-runtime pkexec polkitd policykit-1 libpolkit-agent-1-0 libpolkit-gobject-1-0; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) == installed ]] || continue
    installed=$(dpkg-query -W -f='${Version}' "$pkg")
    policy=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$pkg" 2>/dev/null)
    candidate=$(awk '$1=="Candidate:"{print $2;exit}' <<<"$policy")
    printf '\n%s installed=%s candidate=%s\n' "$pkg" "$installed" "${candidate:-none}"
    awk '/https?:\/\/(security\.ubuntu\.com|archive\.ubuntu\.com|packages\.linuxmint\.com)\// && /jammy|virginia/ {print}' <<<"$policy"
    [[ -n $candidate && $candidate != '(none)' ]] || continue
    if dpkg --compare-versions "$candidate" gt "$installed"; then
        targets+=("$pkg=$candidate")
        if apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= show "$pkg=$installed" 2>/dev/null | grep -q '^Filename: '; then
            echo 'Installed version has indexed recovery archive metadata.'
        else echo 'Installed version recovery archive needs separate verification.'; fi
    fi
done
echo '=== Combined upgrade simulation ==='
if (( ${#targets[@]} )); then
    plan=$(apt-get -s -o Debug::NoLocking=1 --only-upgrade install "${targets[@]}" 2>&1)
    rc=$?
    printf 'Simulation exit: %s\n' "$rc"
    awk '/^(Inst|Remv|Purg|Conf) /{print}' <<<"$plan"
    printf 'Packages proposed for installation/update: '
    awk '/^Inst /{n++} END{print n+0}' <<<"$plan"
    printf 'Packages proposed for removal: '
    awk '/^(Remv|Purg) /{n++} END{print n+0}' <<<"$plan"
else echo 'No newer cached candidate for the selected core packages.'; fi
echo '=== Package database consistency ==='
if [[ -z $(dpkg --audit 2>/dev/null) ]]; then echo 'No pending dpkg inconsistency reported.'
else echo 'REVIEW dpkg audit reports an incomplete package state.'; fi
echo 'No package, source, or configuration changed.'
