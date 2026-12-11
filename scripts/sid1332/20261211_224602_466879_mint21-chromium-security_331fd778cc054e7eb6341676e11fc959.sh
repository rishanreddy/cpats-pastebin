#!/usr/bin/env bash
# Arc Foundry Mint 21. Add system Chromium policies for future browser use.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Linux Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
[[ $(dpkg-query -W -f='${db:Status-Status}' chromium 2>/dev/null) == installed ]] ||
    fail 'Expected the installed Mint Chromium package.'
browser=''
for executable in /usr/lib/chromium/chromium /usr/lib/chromium-browser/chromium-browser /usr/lib/chromium-browser/chromium /usr/lib/chromium/chromium-browser; do
    [[ -x $executable && -f $executable ]] || continue
    if [[ $(dpkg-query -S "$executable" 2>/dev/null) == "chromium: $executable" ]]; then
        browser=$executable
        break
    fi
done
[[ -n $browser ]] || fail 'Could not locate the package-owned Chromium binary.'
roots=()
for candidate in /etc/chromium/policies /etc/chromium-browser/policies; do
    if grep -aFq "$candidate" "$browser"; then roots+=("$candidate"); fi
done
(( ${#roots[@]} == 1 )) || fail 'Could not identify one unambiguous policy directory in the Mint package binary.'
root=${roots[0]}
policy_dirs=("$root/managed" "$root/recommended")
targets=("$root/managed/90-afa-browser-security.json" "$root/recommended/90-afa-safe-browsing.json")
for dir in "${root%/*}" "$root" "${policy_dirs[@]}"; do
    if [[ -e $dir || -L $dir ]]; then
        [[ -d $dir && ! -L $dir ]] || fail 'Unexpected policy directory type.'
        read -r owner mode < <(stat -c '%u %a' "$dir")
        [[ $owner == 0 && $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 )) ||
            fail 'Existing policy directory is writable by a non-root account.'
    fi
done

wiki_status() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null
}
[[ $(wiki_status) == 200 ]] || fail 'Expected HTTP 200 from the local wiki before adding policies.'
backup=$(mktemp -d /root/mint21-chromium-security.XXXXXXXX) || exit 2
printf 'Private policy manifests: %s\n' "$backup"
cat >"$backup/managed.json" <<'JSON'
{
  "DefaultPopupsSetting": 2,
  "DownloadRestrictions": 1,
  "PasswordManagerEnabled": false
}
JSON
cat >"$backup/recommended.json" <<'JSON'
{
  "SafeBrowsingProtectionLevel": 1
}
JSON
staged=("$backup/managed.json" "$backup/recommended.json")
conflicting='"(DefaultPopupsSetting|DownloadRestrictions|PasswordManagerEnabled|SafeBrowsingProtectionLevel|SafeBrowsingEnabled)"[[:space:]]*:'
for existing in "$root/managed/"*.json "$root/recommended/"*.json; do
    [[ $existing != "${targets[0]}" && $existing != "${targets[1]}" ]] || continue
    [[ -f $existing && ! -L $existing && -r $existing ]] || fail 'Existing policy file needs local review.'
    if grep -Eq "$conflicting" "$existing"; then fail 'An existing file already sets one of the requested controls.'; fi
done
for index in "${!targets[@]}"; do
    target=${targets[index]}
    if [[ -e $target || -L $target ]]; then
        [[ -f $target && ! -L $target ]] &&
            cmp -s "$target" "${staged[index]}" &&
            [[ $(stat -c '%u:%g:%a' "$target") == 0:0:644 ]] ||
            fail 'The existing managed policy differs from the approved settings.'
    fi
done

created=()
rollback() {
    local index
    for index in "${created[@]}"; do
        cmp -s "${staged[index]}" "${targets[index]}" && rm -- "${targets[index]}" || return 1
    done
}
for dir in "${root%/*}" "$root" "${policy_dirs[@]}"; do
    [[ -d $dir ]] || mkdir -m 0755 -- "$dir" || fail 'Could not create a Chromium policy directory.'
done
for index in "${!targets[@]}"; do
    target=${targets[index]}
    [[ ! -e $target ]] || continue
    if ! install -o root -g root -m 0644 "${staged[index]}" "$target"; then
        rollback || fail 'Policy installation failed and rollback needs local review.'
        fail 'Could not install the Chromium policy file.'
    fi
    created+=("$index")
done
for index in "${!targets[@]}"; do
    if ! cmp -s "${staged[index]}" "${targets[index]}" ||
        [[ $(stat -c '%u:%g:%a' "${targets[index]}") != 0:0:644 ]]; then
        rollback || fail 'Policy verification failed and rollback needs local review.'
        fail 'Policy file verification failed. Restored prior state.'
    fi
done
if [[ $(wiki_status) != 200 ]]; then
    rollback || fail 'Wiki check failed and rollback needs local review.'
    fail 'Wiki check failed. Restored prior policy files.'
fi
printf 'OK      Chromium policy files verified under %s.\n' "$root"
printf 'Installed policy: %s\n' "${targets[@]}"
echo 'OK      Wiki returned HTTP 200 after installing the files.'
echo 'LOCAL   Open chrome://policy and click Reload policies to verify the browser applied all four settings.'
