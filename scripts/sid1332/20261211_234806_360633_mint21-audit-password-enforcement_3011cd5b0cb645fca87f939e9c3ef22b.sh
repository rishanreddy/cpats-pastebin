#!/usr/bin/env bash
# READ ONLY: inspect numeric password-policy settings and dictionary availability; no account data.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Password-quality configuration overrides ==='
for item in /etc/security/pwquality.conf /etc/security/pwquality.conf.d/*.conf; do
    [[ -f $item ]] || continue
    printf '\nConfiguration %s\n' "${item##*/}"
    awk -F= '
        /^[[:space:]]*(#|$)/{next}
        {key=$1;gsub(/[[:space:]]/,"",key);val=$2;sub(/#.*/,"",val);gsub(/[[:space:]]/,"",val)}
        key~/^(minlen|difok|dcredit|ucredit|lcredit|ocredit|minclass|maxrepeat|maxclassrepeat|maxsequence|gecoscheck|dictcheck|usercheck|usersubstr|enforcing|retry|enforce_for_root|local_users_only)$/ && val~/^-?[0-9]+$/ {print key "=" val}
        key=="dictpath" {print "Custom dictionary path configured (details stay local)."}
    ' "$item"
    awk -F= '/^[[:space:]]*dictpath[[:space:]]*=/ {print}' "$item" | sed -n '1,5l' >&3
done
echo '=== Active PAM module options, safe allowlist ==='
awk '
    /^[[:space:]]*(#|$)/{next}
    /pam_(pwquality|pwhistory|unix)\.so/ {
        for(i=1;i<=NF;i++) {
            if($i~/^pam_(pwquality|pwhistory|unix)\.so$/) printf "%s",$i
            if($i~/^(minlen|difok|[dul o]credit|ucredit|lcredit|dcredit|ocredit|dictcheck|usercheck|enforcing|remember|retry|rounds)=-?[0-9]+$/ || $i~/^(enforce_for_root|use_authtok|sha512|yescrypt|md5|obscure|try_first_pass)$/) printf " %s",$i
        }
        printf "\n"
    }
' /etc/pam.d/common-password
echo '=== Dictionary components ==='
for pkg in libpam-pwquality libpwquality-common libpwquality1 cracklib-runtime wamerican; do
    dpkg-query -W -f='${binary:Package} ${db:Status-Status} ${Version}\n' "$pkg" 2>/dev/null || :
done
for item in /var/cache/cracklib/cracklib_dict.hwm /var/cache/cracklib/cracklib_dict.pwd /var/cache/cracklib/cracklib_dict.pwi /usr/share/dict/words; do
    if [[ -r $item ]]; then stat -Lc '%n bytes=%s owner=%U:%G mode=%a' "$item"
    else printf 'Missing/unreadable dictionary component: %s\n' "$item"; fi
done
if command -v cracklib-check >/dev/null; then
    # This is a public synthetic test string, never an account password.
    result=$(printf '%s\n' password | cracklib-check 2>&1) || :
    if grep -Eq ': OK[[:space:]]*$' <<<"$result"; then echo 'REVIEW Dictionary utility accepted the synthetic common-word test.'
    elif grep -Eiq 'dictionary|simplistic|short|systematic' <<<"$result"; then echo 'Dictionary utility rejected the synthetic common-word test.'
    else echo 'Dictionary utility needs local review.'; printf '%s\n' "$result" | sed -n '1,10l' >&3; fi
else echo 'Dictionary test utility unavailable.'; fi
echo '=== SSH and Squid persistence ==='
for unit in ssh.service ssh.socket squid.service; do
    active=$(systemctl is-active "$unit" 2>/dev/null) || :
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    printf '%s active=%s enabled=%s\n' "$unit" "$active" "$enabled"
done
echo 'Audit complete. No password or authentication setting changed.'
