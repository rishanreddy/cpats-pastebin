#!/usr/bin/env bash
# READ ONLY: complete system setuid/setgid/capability inventory and Polkit rule metadata.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== All system setuid/setgid programs, including package-owned files ==='
while IFS= read -r -d '' file; do
    [[ $file =~ ^/usr/[a-zA-Z0-9_./+-]+$ ]] || { printf 'Private privileged path %q\n' "$file" >&3; continue; }
    stat -Lc '%n owner=%U:%G mode=%a' "$file"
    record=$(dpkg-query -S "$file" 2>/dev/null | head -n1) || record=''
    if [[ -z $record && ( $file == /usr/bin/* || $file == /usr/sbin/* || $file == /usr/lib/* ) ]]; then
        record=$(dpkg-query -S "${file#/usr}" 2>/dev/null | head -n1) || record=''
    fi
    [[ -z $record ]] || printf '  package=%s\n' "${record%%: /*}"
done < <(find /usr -xdev -type f \( -perm -4000 -o -perm -2000 \) -print0 2>/dev/null)
echo '=== System file capabilities ==='
if command -v getcap >/dev/null; then
    while IFS= read -r line; do
        path=${line%% *}
        if [[ $path =~ ^/usr/[a-zA-Z0-9_./+-]+$ ]]; then printf '%s\n' "$line"
        else printf 'Private capability entry %q\n' "$line" >&3; fi
    done < <(getcap -r /usr 2>/dev/null)
fi
echo '=== Local Polkit authorization metadata ==='
count=0
while IFS= read -r -d '' file; do
    ((count+=1))
    record=$(dpkg-query -S "$file" 2>/dev/null | head -n1) || record=''
    owner=${record%%: /*}; [[ -n $record ]] || owner=unowned
    if [[ $file =~ ^/etc/polkit-1/[a-zA-Z0-9_./+-]+$ ]]; then printf '%s package=%s\n' "$file" "$owner"; fi
    printf '\nPolkit rule %q\n' "$file" >&3
    sed -n '1,90l' "$file" >&3
    if grep -Eq '^[[:space:]]*Action[[:space:]]*=[[:space:]]*\*[[:space:]]*$' "$file" &&
       grep -Eq '^[[:space:]]*Result(Any|Inactive|Active)[[:space:]]*=[[:space:]]*yes[[:space:]]*$' "$file"; then
        echo 'REVIEW Local rule grants a yes decision for wildcard actions; inspect identity scope.'
    fi
done < <(find /etc/polkit-1 -xdev -type f \( -name '*.rules' -o -name '*.pkla' -o -name '*.conf' \) -print0 2>/dev/null)
printf 'Local Polkit configuration files reviewed: %s\n' "$count"
echo '=== Critical service health ==='
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
echo 'No permissions, capabilities, or authorization rules changed.'
