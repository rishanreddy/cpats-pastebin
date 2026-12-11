#!/usr/bin/env bash
# Arc Foundry Mint 21. Apply approved quality/history policy to the local password stack.
set -u -o pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
for module in pam_pwquality.so pam_pwhistory.so; do
    files=(/usr/lib/*/security/"$module" /lib/*/security/"$module")
    (( ${#files[@]} )) || fail "Required module is missing: $module"
done
file=/etc/pam.d/common-password
[[ -f $file && ! -L $file ]] || fail 'Expected a regular common-password file.'
[[ $(dpkg-query -W -f='${db:Status-Status}' libpam-pwquality 2>/dev/null) == installed ]] ||
    fail 'Password quality package is unavailable.'
visudo -c >/dev/null 2>&1 && sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1 ||
    fail 'Existing pparker sudo policy could not be verified.'
backup=$(mktemp -d /root/mint21-password-stack.XXXXXXXX) || exit 2
cp -a "$file" "$backup/common-password" || fail 'Could not back up the password stack.'
printf 'Private PAM backup: %s/common-password\n' "$backup"
stage=$(mktemp /etc/pam.d/.mint21-common-password.XXXXXXXX) || exit 2
trap '[[ ! -f $stage ]] || rm -f -- "$stage"' EXIT
cp -a "$backup/common-password" "$stage" || exit 2
awk '
    /^[[:blank:]]*(#|$)/ {print; next}
    {
        active++
        idx=0
        for(i=1;i<=NF;i++) if($i=="pam_unix.so") idx=i
        if (active==1) {
            if ($1!="password" || idx==0 || $0 !~ /\[success=1[[:blank:]]+default=ignore\]/ ||
                $0 ~ /[[:blank:]]remember=/) bad=1
            print "password requisite pam_pwquality.so retry=3 minlen=14 difok=3 ucredit=-1 lcredit=-1 dcredit=-1 ocredit=-1 enforce_for_root"
            print "password requisite pam_pwhistory.so remember=5 use_authtok enforce_for_root"
            if ($0 !~ /[[:blank:]]use_authtok([[:blank:]]|$)/) {
                pos=index($0,"pam_unix.so")+length("pam_unix.so")
                $0=substr($0,1,pos-1) " use_authtok" substr($0,pos)
            }
        }
        if (active==2 && $0 !~ /^[[:blank:]]*password[[:blank:]]+requisite[[:blank:]]+pam_deny[.]so([[:blank:]]|$)/) bad=1
        if (active==3 && $0 !~ /^[[:blank:]]*password[[:blank:]]+required[[:blank:]]+pam_permit[.]so([[:blank:]]|$)/) bad=1
        if ($0 ~ /pam_(pwquality|pwhistory)[.]so/ || $1!="password" || $0 ~ /\\[[:blank:]]*$/) bad=1
        if(idx) unix++
        print
    }
    END{exit(bad || active<3 || unix!=1)}
' "$backup/common-password" >"$stage" || fail 'Existing Mint password stack differs from the supported local Unix layout.'
cmp -s "$file" "$backup/common-password" || fail 'Password stack changed during preflight.'
mv -fT "$stage" "$file" || fail 'Could not install the staged password stack.'
if awk '
    /^[[:blank:]]*(#|$)/ {next}
    {n++}
    n==1 && /pam_pwquality[.]so.*minlen=14/ {q=1}
    n==2 && /pam_pwhistory[.]so.*remember=5.*use_authtok/ {h=1}
    n==3 && /pam_unix[.]so.*use_authtok/ {u=1}
    END{exit !(q && h && u)}
' "$file" && visudo -c >/dev/null 2>&1 &&
    sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1; then
    echo 'OK      Validated installed password stack order: quality, five-password history, local Unix.'
    echo 'LOCAL   This verifies configuration. Test an interactive sudo login in another terminal before closing your current session.'
    exit 0
fi
cp -a "$backup/common-password" "$stage" && mv -fT "$stage" "$file" ||
    fail 'Password policy validation failed and restoration needs local attention.'
fail 'Password policy validation failed. Restored the original password stack.'
