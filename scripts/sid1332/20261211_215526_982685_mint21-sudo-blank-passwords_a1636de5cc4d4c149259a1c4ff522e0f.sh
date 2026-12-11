#!/usr/bin/env bash
# Arc Foundry Mint 21. Diagnose sudo authentication and optionally disallow blank passwords.
set -uo pipefail
export LC_ALL=C
umask 077
apply=yes
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
authorized='pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang'
auth=/etc/pam.d/common-auth
sudo_probe() {
    local output
    if output=$(runuser -u pparker -- env -u SUDO_USER -u SUDO_UID -u SUDO_GID \
        /usr/bin/sudo -k -n "$@" </dev/null 2>&1); then
        printf '%s: succeeded without cached credentials or a password prompt.\n' "$1"
    elif [[ $output == *'a password is required'* ]]; then
        printf '%s: password required.\n' "$1"
    else
        printf '%s: unavailable or denied for another reason.\n' "$1"
    fi
}
diagnose() {
    local grants
    grants=$(sudo -l -U pparker 2>/dev/null) || fail 'Could not read effective sudo policy for pparker.'
    echo 'Sudo policy indicators:'
    awk '
        /NOPASSWD:[[:blank:]]*ALL([[:blank:],]|$)/ {unrestricted=1}
        /!authenticate/ {disabled=1}
        /verifypw=(any|never)/ {override=1}
        /exempt_group=/ {exempt=1}
        END {
            print "General NOPASSWD grant:", unrestricted ? "present" : "not seen"
            print "Authentication disabled in matching defaults:", disabled ? "present" : "not seen"
            print "Verification prompt override:", override ? "present" : "not seen"
            print "Auth-exempt group setting:", exempt ? "present" : "not seen"
        }' <<<"$grants"
    sudo_probe -v
    sudo_probe /usr/bin/true
    if { exec 3>/dev/tty; } 2>/dev/null; then
        printf '\nPrivate terminal only. Effective sudo listing for pparker:\n' >&3
        printf '%s\n' "$grants" | sed -n '1,35l' >&3
        echo 'Installed remote access, FTP, or centralized IT package candidates:' >&3
        dpkg-query -W -f='${Package}\t${db:Status-Status}\n' 2>/dev/null |
            awk '$2=="installed" && $1~/^(openssh-server|vsftpd|proftpd(-core)?|pure-ftpd|telnetd|xinetd|puppet(-agent)?|salt-minion|chef|nrpe|nagios-nrpe-server|snmpd|nmap|wireshark|hydra|ettercap-common|aircrack-ng|john|nikto|netcat-traditional|samba)$/ {print $1}' >&3
        echo 'Listening sockets (process names only, no process arguments):' >&3
        ss -Hlnutp 2>/dev/null | sed -n '1,35l' >&3
        local part
        echo 'Possible media matches outside the earlier /home scan:' >&3
        for part in /opt /srv /root /var/tmp; do
            [[ -d $part ]] || continue
            find "$part" -xdev -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.mp4' \) \
                -not -path '/opt/CyberPatriot/*' 2>/dev/null | sed -n '1,30l' >&3
        done
    fi
}
diagnose
[[ $apply == yes ]] || exit 0

exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'
visudo -c >/dev/null 2>&1 &&
    sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1 ||
    fail 'Existing pparker sudo policy could not be verified.'
for name in $authorized; do
    status=$(passwd -S "$name" 2>/dev/null | awk -v name="$name" '$1==name { print $2 }')
    [[ $status == P ]] || fail 'An authorized account requires password review before disabling blank passwords.'
done
[[ -f $auth && ! -L $auth ]] || fail 'Expected regular common-auth.'
backup=$(mktemp -d /root/mint21-pam-auth.XXXXXXXX) || exit 2
cp -a "$auth" "$backup/common-auth" || fail 'Could not back up common-auth.'
stage=$(mktemp /etc/pam.d/.mint21-common-auth.XXXXXXXX) || exit 2
trap '[[ ! -f $stage ]] || rm -f -- "$stage"' EXIT
cp -a "$backup/common-auth" "$stage" || exit 2
awk '
    /^[[:blank:]]*(#|$)/ {print; next}
    {
        active++
        if (active==1 && $0 !~ /^[[:blank:]]*auth[[:blank:]]+\[success=1[[:blank:]]+default=ignore\][[:blank:]]+pam_unix[.]so([[:blank:]]|$)/) bad=1
        if ($0 ~ /\\[[:blank:]]*$/ || $1!="auth") bad=1
        if (active==1) sub(/[[:blank:]]+nullok(_secure)?([[:blank:]]|$)/, " ")
        print
    }
    END{exit(bad || active<3)}
' "$backup/common-auth" >"$stage" || fail 'PAM authentication stack differs from the expected Mint layout.'
if cmp -s "$stage" "$backup/common-auth"; then
    echo 'OK      The local Unix authentication entry already requires a nonblank password.'
    exit 0
fi
cmp -s "$auth" "$backup/common-auth" || fail 'Authentication config changed during preflight.'
cp -a "$stage" "$backup/common-auth.installed" &&
    mv -fT "$stage" "$auth" || fail 'Could not install staged authentication file.'
if cmp -s "$auth" "$backup/common-auth.installed" &&
    visudo -c >/dev/null 2>&1 &&
    sudo -l -U pparker -u root -- /usr/bin/id >/dev/null 2>&1; then
    printf 'OK      Removed nullok from the local Unix authentication entry. Backup: %s/common-auth\n' "$backup"
    exit 0
fi
cmp -s "$auth" "$backup/common-auth.installed" && cp -a "$backup/common-auth" "$stage" &&
    mv -fT "$stage" "$auth" || fail 'Verification failed and restoration needs local attention.'
fail 'Verification failed. Restored the original authentication config.'
