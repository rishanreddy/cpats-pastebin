#!/usr/bin/env bash
# PURPOSE: READ-ONLY. Forensics Q1: Build ID of the "date" binary.
# Changes nothing. Prints every "date" on common PATHs and its Build ID,
# using file/readelf if present, else a pure od-based ELF note parser.
set -u
export LC_ALL=C

buildid_od() {
    # GNU build-id note: namesz=4, descsz=20, type=3, "GNU\0", then 20 bytes.
    od -An -v -tx1 -- "$1" 2>/dev/null | tr -s ' \n' ' ' |
        grep -oE '04 00 00 00 14 00 00 00 03 00 00 00 47 4e 55 00( [0-9a-f]{2}){20}' |
        head -n 1 | cut -d' ' -f17- | tr -d ' '
}

show() {
    local p="$1" real
    real=$(readlink -f -- "$p")
    printf '\n--- %s' "$p"; [ "$real" != "$p" ] && printf ' -> %s' "$real"; printf ' ---\n'
    stat -c 'mode=%a owner=%U:%G size=%s mtime=%y' -- "$real"
    command -v file >/dev/null && file -L -- "$p"
    command -v readelf >/dev/null && readelf -n -- "$real" 2>/dev/null | grep -i 'build id'
    printf 'od-parsed BuildID: %s\n' "$(buildid_od "$real")"
    printf 'dpkg owner: '; dpkg -S -- "$real" 2>/dev/null || dpkg -S -- "$p" 2>/dev/null || echo 'none (not from a package)'
}

printf '===== WHICH DATE =====\n'
printf 'root runner PATH: %s\n' "$PATH"
printf 'which date (runner): %s\n' "$(command -v date)"
for u in pparker; do
    if id "$u" >/dev/null 2>&1; then
        printf 'which date (%s login shell): %s\n' "$u" \
            "$(runuser -l "$u" -c 'command -v date' 2>/dev/null)"
    fi
done
printf 'tools present: file=%s readelf=%s\n' "$(command -v file || echo no)" "$(command -v readelf || echo no)"

printf '\n===== EVERY "date" ON COMMON PATHS =====\n'
seen=''
for d in /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin /usr/games /usr/local/games /snap/bin /home/pparker/bin /home/pparker/.local/bin; do
    [ -e "$d/date" ] || continue
    r=$(readlink -f -- "$d/date")
    case " $seen " in *" $r "*) printf '\n(%s is the same file as %s)\n' "$d/date" "$r"; continue ;; esac
    seen="$seen $r"
    show "$d/date"
done

printf '\n===== PACKAGE INTEGRITY OF coreutils date =====\n'
dpkg-query -W -f='coreutils ${Version}\n' coreutils 2>/dev/null
dpkg --verify coreutils 2>/dev/null | grep -E '/date$' || echo 'dpkg --verify: /usr/bin/date matches package checksum (no output = unchanged)'
printf '\nRead-only Q1 check complete. Nothing was changed.\n'
