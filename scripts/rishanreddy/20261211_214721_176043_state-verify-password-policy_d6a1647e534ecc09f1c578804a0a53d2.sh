#!/usr/bin/env bash
# Read-only: verify PAM structure, service health, and password-aging readiness.
set -uo pipefail
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }

printf '===== PAM POLICY =====\n'
if awk '
    /^[[:space:]]*(#|$)/ { next }
    $3=="pam_pwquality.so" {
        quality=NR; q++
        if ($2!="requisite") bad=1
        for (i=4; i<=NF; i++) if ($i !~ /^#/) quality_options[$i]=1
    }
    $3=="pam_pwhistory.so" {
        history=NR; h++
        if ($2!="requisite") bad=1
        for (i=4; i<=NF; i++) if ($i !~ /^#/) history_options[$i]=1
    }
    /pam_unix\.so/ {
        unix=NR; u++
        if ($0 !~ /(^|[[:space:]])use_authtok([[:space:]]|$)/ ||
            $0 !~ /(^|[[:space:]])yescrypt([[:space:]]|$)/) bad=1
    }
    END {
        count=split("minlen=14 difok=3 ucredit=-1 lcredit=-1 dcredit=-1 ocredit=-1 dictcheck=1 usercheck=1 enforce_for_root", wanted, " ")
        for (i=1; i<=count; i++) if (!(wanted[i] in quality_options)) bad=1
        if (!history_options["remember=5"] || !history_options["use_authtok"] || !history_options["enforce_for_root"]) bad=1
        exit !(q==1 && h==1 && u==1 && quality<history && history<unix && !bad)
    }
' /etc/pam.d/common-password; then
    pass 'Password quality and history are ordered before pam_unix with the approved options.'
else
    fail 'The active password stack differs from the approved policy.'
fi
if awk '
    /^[[:space:]]*(#|$)/ { next }
    /^auth[[:space:]]/ && /pam_unix\.so/ {
        unix=1
        for (i=1; i<=NF; i++) {
            if ($i ~ /^#/) break
            if ($i ~ /^nullok(_secure)?$/) empty=1
        }
    }
    END { exit !(unix && !empty) }
' /etc/pam.d/common-auth; then
    pass 'The pam_unix authentication rule has no nullok option.'
else
    fail 'The pam_unix authentication rule is missing or allows empty passwords.'
fi
if [[ "$(stat -c '%a:%u:%g' /etc/security/opasswd 2>/dev/null)" == 600:0:0 ]]; then
    pass 'Password-history storage is private and root-owned.'
else
    fail 'Password-history storage permissions are unexpected.'
fi
for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is not active."; fi
done
if sudo -n -l -U pparker -- /usr/bin/true >/dev/null 2>&1; then pass 'Primary sudo policy is present.'
else fail 'Primary sudo policy could not be verified.'; fi

printf '\n===== PASSWORD AGING READINESS =====\n'
authorized=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
            slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
today=$(( $(date -u +%s) / 86400 ))
expired=0
for name in "${authorized[@]}"; do
    if ! status=$(passwd -S "$name"); then fail "Could not read password status for $name."; continue; fi
    read -r user state last min max warn inactive <<< "$status"
    if [[ "$state" != P ]]; then fail "$name is not password-ready."; continue; fi
    if ! since=$(date -u -d "$last" +%s 2>/dev/null); then
        fail "Could not determine last-password-change age for $name."
        continue
    fi
    if (( today - since / 86400 >= 90 )); then expired=$((expired + 1)); fi
done
printf 'Authorized passwords at or beyond 90 days: %d\n' "$expired"
printf 'Verification failures: %d\n' "$failures"
(( failures == 0 ))
