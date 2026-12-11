#!/usr/bin/env bash
# Arc Foundry Mint 21. Enable local failed-password lockout on the known Unix PAM stack.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
auth=/etc/pam.d/common-auth
conf=/etc/security/faillock.conf
module=(/usr/lib/*/security/pam_faillock.so /lib/*/security/pam_faillock.so)
(( ${#module[@]} )) && command -v faillock >/dev/null || fail 'Mint faillock module or utility unavailable.'
[[ -f $auth && ! -L $auth && -f $conf && ! -L $conf ]] ||
    fail 'Expected regular Mint authentication and faillock configuration files.'
sudo -l -U pparker -u root -- /usr/bin/true >/dev/null 2>&1 ||
    fail 'Could not verify pparker sudo policy.'
if grep -Eq '^[[:blank:]]*([^#]*[[:blank:]])?(pam_faillock|pam_tally2?)[.]so([[:blank:]]|$)' "$auth"; then
    fail 'Existing lockout module in common-auth needs local review.'
fi
if grep -Eq '^[[:blank:]]*(even_deny_root|root_unlock_time|admin_group|dir)([[:blank:]=]|$)' "$conf"; then
    fail 'Existing root-lockout or custom tally settings need local review.'
fi
backup=$(mktemp -d /root/mint21-faillock.XXXXXXXX) || exit 2
cp -a "$auth" "$conf" "$backup/" || fail 'Could not save both original files.'
printf 'Private rollback files: %s\n' "$backup"
auth_stage=$(mktemp /etc/pam.d/.mint21-auth.XXXXXXXX) || exit 2
conf_stage=$(mktemp /etc/security/.mint21-faillock.XXXXXXXX) || { rm -f -- "$auth_stage"; exit 2; }
trap 'rm -f -- "$auth_stage" "$conf_stage"' EXIT
cp -a "$auth" "$auth_stage" && cp -a "$conf" "$conf_stage" || fail 'Could not stage configuration.'
awk '
    /^[[:blank:]]*(#|$)/ {print; next}
    {
        active++
        if ($1!="auth" || /\\[[:blank:]]*$/) bad=1
        if (active==1) {
            if ($0 !~ /^[[:blank:]]*auth[[:blank:]]+\[success=1[[:blank:]]+default=ignore\][[:blank:]]+pam_unix[.]so([[:blank:]]|$)/ ||
                $0 ~ /[[:blank:]]nullok(_secure)?([[:blank:]]|$)/) bad=1
            print "auth required pam_faillock.so preauth"
            sub(/success=1/, "success=2")
            print
            print "auth [default=die] pam_faillock.so authfail"
            next
        }
        if (active==2 && $0 !~ /^[[:blank:]]*auth[[:blank:]]+requisite[[:blank:]]+pam_deny[.]so([[:blank:]]|$)/) bad=1
        if (active==3) {
            if ($0 !~ /^[[:blank:]]*auth[[:blank:]]+required[[:blank:]]+pam_permit[.]so([[:blank:]]|$)/) bad=1
            print "auth required pam_faillock.so authsucc"
        }
        print
    }
    END {exit(bad || active<3)}
' "$backup/common-auth" >"$auth_stage" || fail 'Existing authentication stack differs from the supported Unix layout.'
awk '
    /^[[:blank:]]*(deny|unlock_time|fail_interval|silent|local_users_only)([[:blank:]=]|$)/ {next}
    {print}
    END {print "\n# Local failed-login policy\ndeny = 5\nfail_interval = 900\nunlock_time = 1800\nsilent\nlocal_users_only"}
' "$backup/faillock.conf" >"$conf_stage" || fail 'Could not stage faillock settings.'
cmp -s "$auth" "$backup/common-auth" && cmp -s "$conf" "$backup/faillock.conf" ||
    fail 'PAM settings changed during preflight.'
cp -a "$auth_stage" "$backup/common-auth.installed" &&
    cp -a "$conf_stage" "$backup/faillock.conf.installed" || fail 'Could not save staged copies.'
mv -fT "$conf_stage" "$conf" || fail 'Could not install faillock settings.'
if mv -fT "$auth_stage" "$auth" &&
    cmp -s "$auth" "$backup/common-auth.installed" &&
    cmp -s "$conf" "$backup/faillock.conf.installed" &&
    faillock --user pparker >/dev/null 2>&1 &&
    sudo -l -U pparker -u root -- /usr/bin/true >/dev/null 2>&1; then
    echo 'OK      Installed and verified the configured policy: five failed attempts in 15 minutes, 30-minute unlock.'
    echo 'LOCAL   Keep the current terminal open and check that the correct pparker password still works in a second terminal.'
    exit 0
fi
cp -a "$backup/common-auth" "$auth_stage" && mv -fT "$auth_stage" "$auth" &&
    cp -a "$backup/faillock.conf" "$conf_stage" && mv -fT "$conf_stage" "$conf" ||
    fail 'Verification failed and rollback needs local attention.'
fail 'Verification failed. Restored both original files.'
