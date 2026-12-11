#!/usr/bin/env bash
# Read-only diagnostics after an unsuccessful PAM profile activation.
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
backup=/root/afa-state-pam.9az2ykPj

printf '===== ROLLBACK AND PACKAGE STATE =====\n'
for stack in common-auth common-account common-password common-session common-session-noninteractive; do
    if cmp -s "$backup/pam.d/$stack" "/etc/pam.d/$stack"; then
        printf '%s: matches original backup.\n' "$stack"
    else
        printf '%s: differs from original backup.\n' "$stack"
    fi
done
dpkg-query -W -f='${Package} ${db:Status-Status} ${Version}\n' libpam-runtime libpam-pwquality 2>/dev/null
if selection=$(printf 'GET libpam-runtime/profiles\n' | debconf-communicate libpam-runtime 2>/dev/null) &&
    [[ "$selection" == '0 '* ]]; then
    printf 'Current profile selection: '
    printf '%s\n' "${selection#0 }" | sed -E 's/[^a-zA-Z0-9 _,.-]/?/g'
fi

printf '\n===== SAFE PAM-AUTH-UPDATE DIAGNOSTICS =====\n'
for file in "$backup/apt-install.log" "$backup/pam-auth-update.log" "$backup/rollback.log"; do
    [[ -r "$file" ]] || continue
    awk '
        /Local modifications|locally modified|not updating|--force/ { local_mod=1 }
        /unknown option|Unknown option|Invalid option|Usage:/ { options=1 }
        /Conflicting|conflicting/ { conflicting=1 }
        /error|Error|fail|Fail/ { errors=1 }
        END {
            sub(/^.*\//,"",FILENAME)
            printf "%s: local-modifications=%d, option-error=%d, conflict=%d, error-lines-present=%d, lines=%d\n",
                FILENAME, local_mod+0, options+0, conflicting+0, errors+0, NR
        }
    ' "$file"
done

printf '\n===== PAM PACKAGE BASELINES =====\n'
for stack in auth account password session; do
    state="/var/lib/pam/$stack"
    live="/etc/pam.d/common-$stack"
    if [[ -r "$state" ]]; then
        awk -v live="$live" '
            FILENAME != live { if ($0 !~ /^[[:space:]]*(#|$)/) managed[++m]=$0; next }
            /^[[:space:]]*#/ && /here are the per-package modules/ { inside=1; next }
            /^[[:space:]]*#/ && /end of pam-auth-update config/ { inside=0; next }
            inside && $0 !~ /^[[:space:]]*(#|$)/ { active[++a]=$0 }
            END {
                same=(m==a)
                for (i=1;i<=m;i++) if(managed[i]!=active[i]) same=0
                printf "common-%s: saved managed lines=%d, active bounded lines=%d, exact comparison=%s.\n",
                    (substr(live, index(live,"common-")+7)), m+0, a+0, (same ? "match" : "different")
            }
        ' "$state" "$live"
    fi
done
awk '
    /^[[:space:]]*(#|$)/ { next }
    $1=="password" {
        for (i=1;i<=NF;i++) {
            if ($i ~ /^pam_[a-z_]+\.so$/) printf "common-password line %d: %s\n", NR, $i
            if ($i ~ /^(use_authtok|yescrypt|obscure)$/) printf "  %s\n",$i
        }
    }
' /etc/pam.d/common-password
