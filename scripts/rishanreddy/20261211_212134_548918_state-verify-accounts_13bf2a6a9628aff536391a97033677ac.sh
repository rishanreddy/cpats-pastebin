#!/usr/bin/env bash
# Read-only: verify the account cleanup and check the next package candidates.
set -u
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
(( EUID == 0 )) || { fail 'Root runner required.'; exit 1; }

printf '===== ACCOUNT CLEANUP =====\n'
targets=(vfontaine ekillmonger)
uids=(1002 1003)
for index in "${!targets[@]}"; do
    name="${targets[index]}"
    status=0
    getent passwd "$name" >/dev/null || status=$?
    if [[ "$status" == 2 ]]; then pass "$name is absent from the account database."
    else fail "$name still resolves or could not be checked."; fi
    home="/home/$name"
    if [[ -d "$home" && ! -L "$home" ]] && [[ "$(stat -c '%u' -- "$home")" == "${uids[index]}" ]]; then
        pass "$home is preserved with its original owner UID."
    else
        fail "$home is missing or its ownership changed."
    fi
done

admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
users=(bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
for name in "${admins[@]}" "${users[@]}"; do
    getent passwd "$name" >/dev/null || fail "Authorized account missing: $name"
done
for name in "${admins[@]}"; do
    sudo -n -l -U "$name" -- /usr/bin/true >/dev/null 2>&1 ||
        fail "Authorized administrator lacks the expected sudo access: $name"
done
for service in gdm.service postfix@-.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is not active."; fi
done
if smtp=$(ss -H -ltn 'sport = :25') && [[ -n "$smtp" ]]; then pass 'SMTP is listening on TCP 25.'
else fail 'SMTP is not listening on TCP 25.'; fi
printf 'Account verification failures: %s\n' "$failures"

printf '\n===== PACKAGE AND SOURCE CANDIDATES =====\n'
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then printf 'Package database audit is clean.\n'
else printf 'Package database needs review.\n'; fi
for package in ncat netcat-traditional ufw chromium; do
    status=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$package" 2>/dev/null) || status=absent
    printf '%s: %s\n' "$package" "$status"
done
for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [[ -r "$file" ]] || continue
    awk '
        /^[[:space:]]*(#|$)/ { next }
        /snapshot\.debian\.org/ { snapshot=1 }
        /bookworm-security/ { security=1 }
        END {
            if (snapshot) printf "%s references a Debian snapshot.\n", FILENAME
            if (security) printf "%s references bookworm-security.\n", FILENAME
        }
    ' "$file"
done
if apt-cache policy 2>/dev/null | grep -E '[[:space:]]bookworm-security/' >/dev/null; then
    printf 'The package cache includes bookworm-security.\n'
else
    printf 'The package cache does not show bookworm-security.\n'
fi

printf '\n===== SIMULATED NETCAT PACKAGE REMOVAL =====\n'
if plan=$(timeout 15 apt-get -s -o Debug::NoLocking=1 remove ncat netcat-traditional 2>/dev/null); then
    awk '/^Remv [a-z0-9][a-z0-9+.:~-]*[[:space:]]/ { print "Would remove:", $2; removals++ }
         END { if (!removals) print "No packages would be removed." }' <<< "$plan"
else
    printf 'Removal simulation did not complete successfully.\n'
fi

(( failures == 0 ))
