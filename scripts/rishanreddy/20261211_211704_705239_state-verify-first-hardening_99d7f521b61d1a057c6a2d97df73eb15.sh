#!/usr/bin/env bash
# Read-only verification of the approved first Debian 12 batch.
set -u
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
(( EUID == 0 )) || { fail 'Root runner required.'; exit 1; }

printf '===== CONFIRMED BACKDOOR =====\n'
if listeners=$(ss -H -ltn 'sport = :7990') && [[ -z "$listeners" ]]; then
    pass 'TCP port 7990 is not listening.'
else
    fail 'TCP port 7990 is listening or could not be checked.'
fi
if cron=$(crontab -u root -l 2>&1); then
    if grep -Eq '(^|[^[:alnum:]_])7990([^[:alnum:]_]|$)' <<< "$cron"; then
        fail 'Root crontab still references port 7990.'
    else
        pass 'Root crontab has no reference to port 7990.'
    fi
elif [[ "$cron" == 'no crontab for root' ]]; then
    pass 'Root has no crontab.'
else
    fail 'Could not inspect root crontab.'
fi

printf '\n===== GDM AND PASSWORD STATUS =====\n'
for service in gdm-password gdm-autologin gdm-fingerprint gdm-smartcard gdm-pin; do
    file="/etc/pam.d/$service"
    case "$service" in
        gdm-password|gdm-autologin) ;;
        *) [[ -e "$file" ]] || continue ;;
    esac
    if [[ "$(awk 'NF && $1 !~ /^#/ { print; exit }' "$file" 2>/dev/null)" == \
          'auth requisite pam_succeed_if.so uid != 0 quiet' ]]; then
        pass "$service denies UID 0 before other authentication rules."
    else
        fail "$service does not have the expected first rule."
    fi
done
root_status=$(passwd -S root)
primary_status=$(passwd -S pparker)
if [[ "$root_status" == 'root L '* ]]; then pass 'Root password is locked.'
else fail 'Root password is not locked.'; fi
if [[ "$primary_status" == 'pparker P '* ]]; then pass 'Primary account still has a password.'
else fail 'Primary account is not password-ready.'; fi

printf '\n===== AUTHORIZED USERS AND SUDO =====\n'
if visudo -c >/dev/null 2>&1; then pass 'Sudo configuration validates.'
else fail 'Sudo configuration did not validate.'; fi
for name in pparker tstark ppotts hhogan nfury cxavier rrichards; do
    if groups=$(id -nG "$name") && [[ " $groups " == *' sudo '* ]] &&
        sudo -n -l -U "$name" -- /bin/true >/dev/null 2>&1; then
        pass "$name retains sudo."
    else
        fail "$name lacks the expected sudo access."
    fi
done
for name in bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang; do
    getent passwd "$name" >/dev/null || fail "Authorized account is missing: $name"
done
for name in slang elensherr; do
    if groups=$(id -nG "$name") && [[ " $groups " != *' sudo '* ]]; then
        pass "$name is outside the sudo group."
        if policy=$(sudo -n -ll -U "$name" 2>&1); then
            printf 'REVIEW: %s has a sudo grant outside the sudo group.\n' "$name"
            # Classify effective grants without emitting command paths or arguments.
            awk '
                /^Sudoers entry:/ { entries++; auth=1; root=0; commands=0; next }
                /^[[:space:]]+RunAsUsers:/ {
                    sub(/^[[:space:]]*RunAsUsers:[[:space:]]*/, "")
                    root=($0 ~ /(^|[ ,])(ALL|root|#0)([ ,]|$)/)
                }
                /^[[:space:]]+Options:/ && /!authenticate/ { auth=0 }
                /^[[:space:]]+Commands:[[:space:]]*$/ { commands=1; next }
                commands && /^[[:space:]]+ALL[[:space:]]*$/ && root {
                    all_root++
                    if (!auth) passwordless++
                }
                END {
                    printf "  Effective entries=%d, unrestricted root grants=%d, passwordless unrestricted root grants=%d\n",
                        entries+0, all_root+0, passwordless+0
                }
            ' <<< "$policy"
            group_ids=$(id -G "$name")
            while IFS= read -r policy_file; do
                [[ -f "$policy_file" ]] || continue
                awk -v user="$name" -v groups="$groups" -v gids="$group_ids" '
                    BEGIN {
                        allowed["ALL"]=1
                        allowed[user]=1
                        n=split(groups, values, " ")
                        for (i=1; i<=n; i++) allowed["%" values[i]]=1
                        n=split(gids, values, " ")
                        for (i=1; i<=n; i++) allowed["%#" values[i]]=1
                    }
                    /^[[:space:]]*(#|$)/ { next }
                    $1 == "User_Alias" {
                        if ($0 ~ ("(^|[[:space:],=])" user "([[:space:],]|$)"))
                            printf "  %s:%d lists this user in an alias.\n", FILENAME, FNR
                        next
                    }
                    {
                        selector=$1
                        sub(/=.*/, "", selector)
                        if (selector in allowed)
                            printf "  %s:%d matches selector %s.\n", FILENAME, FNR, selector
                    }
                ' "$policy_file"
            done < <(visudo -c 2>/dev/null | sed -nE 's|^(/etc/sudoers([.]d/[[:alnum:]_.-]+)?): parsed OK$|\1|p')
        fi
    else
        fail "$name has unexpected sudo group status."
    fi
done

printf '\n===== REQUIRED SERVICES =====\n'
for service in gdm.service postfix@-.service ccsclient.service cron.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is not active."; fi
done
if smtp=$(ss -H -ltn 'sport = :25') && [[ -n "$smtp" ]]; then
    pass 'SMTP port 25 is listening.'
else
    fail 'No SMTP listener found on TCP port 25.'
fi

printf '\n===== ACCOUNT CANDIDATES FOR SEPARATE REVIEW =====\n'
for name in vfontaine ekillmonger; do
    if entry=$(getent passwd "$name"); then
        IFS=: read -r user _ uid _ _ home shell <<< "$entry"
        processes=$(ps -u "$uid" -o pid= | awk 'END { print NR+0 }')
        printf '%s uid=%s home=%s shell=%s running-processes=%s\n' "$user" "$uid" "$home" "$shell" "$processes"
    fi
done

printf '\nVerification failures: %s\n' "$failures"
(( failures == 0 ))
