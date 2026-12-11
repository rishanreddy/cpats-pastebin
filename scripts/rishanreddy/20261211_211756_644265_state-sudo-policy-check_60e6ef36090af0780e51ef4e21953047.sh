#!/usr/bin/env bash
# Read-only: distinguish actual sudo policy entries from a successful listing.
set -u
export LC_ALL=C
(( EUID == 0 )) || { printf 'Root runner required.\n' >&2; exit 1; }

printf 'sudo path: %s\n' "$(command -v sudo)"
if [[ -x /usr/bin/sudo ]]; then
    printf 'Debian sudo package: '
    dpkg-query -W -f='${db:Status-Status} ${Version}\n' sudo
else
    printf 'Expected /usr/bin/sudo not found.\n' >&2
    exit 1
fi

for name in pparker slang elensherr vfontaine ekillmonger; do
    printf '\n===== %s =====\n' "$name"
    printf 'Groups: %s\n' "$(id -nG "$name")"
    status=0
    policy=$(/usr/bin/sudo -n -ll -U "$name" 2>&1) || status=$?
    printf 'Policy listing exit status: %s\n' "$status"
    awk -v user="$name" '
        /^[[:space:]]*Sudoers entry:/ { entries++ }
        /^[[:space:]]*Matching Defaults entries for / { defaults=1 }
        /^[[:space:]]*User .* may run the following commands/ { heading=1 }
        index($0, "User " user " is not allowed to run sudo") ||
        index($0, user " is not in the sudoers file") { denied=1 }
        END {
            printf "Entries: %d; privileges header: %s; explicit denial: %s; Defaults listed: %s\n",
                entries+0, (heading ? "yes" : "no"), (denied ? "yes" : "no"), (defaults ? "yes" : "no")
        }
    ' <<< "$policy"
    if /usr/bin/sudo -n -l -U "$name" -u root -- /usr/bin/true >/dev/null 2>&1; then
        printf 'Policy permits the harmless test command as root (listing only).\n'
    else
        printf 'Policy does not permit the harmless test command as root (listing only).\n'
    fi
done
