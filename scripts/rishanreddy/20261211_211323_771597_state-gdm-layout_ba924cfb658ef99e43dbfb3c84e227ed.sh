#!/usr/bin/env bash
# Read-only: identify GDM PAM file types and package alternative targets.
set -u
export LC_ALL=C

for file in /etc/pam.d/gdm-*; do
    [[ -e "$file" || -L "$file" ]] || continue
    printf '%s: ' "${file##*/}"
    if [[ -L "$file" ]]; then
        target=$(readlink -- "$file")
        resolved=$(readlink -f -- "$file" || true)
        case "$target" in /etc/alternatives/gdm-*|/etc/pam.d/gdm-*|gdm-*) printf 'link %s; ' "$target";;
            *) printf 'link to nonstandard path; ';; esac
        case "$resolved" in /etc/pam.d/gdm-*|/usr/lib/pam.d/gdm-*) printf 'resolved %s; ' "$resolved";;
            *) printf 'no standard resolved GDM path; ';; esac
    fi
    stat -Lc 'type=%F mode=%a size=%s uid=%u' -- "$file" 2>/dev/null ||
        printf 'target absent or unreadable\n'
    if [[ -f "$file" ]]; then
        awk '
            !first && NF && $1 !~ /^#/ {
                first=1
                if ($1 == "auth" && $3 == "pam_succeed_if.so" && $4 == "user" &&
                    $5 == "!=" && $6 == "root") print "  first rule already denies root by name"
                if ($1 == "auth" && $3 == "pam_succeed_if.so" && $4 == "uid" &&
                    $5 == "!=" && $6 == "0") print "  first rule already denies UID 0"
            }
        ' "$file"
    fi
done
