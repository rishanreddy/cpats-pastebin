#!/usr/bin/env bash
# Arc Foundry Mint 21. Stop unused SSH and audit remaining software and wiki settings.
set -uo pipefail
export LC_ALL=C
umask 077
fail() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release || fail 'Use root on Mint 21.'
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || fail 'Another checklist batch is running.'

wiki_code() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -o /dev/null -w '%{http_code}' --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null
}
no_ssh_sessions() {
    local connections
    connections=$(ss -Htnp state established) || return 1
    ! grep -Eq '"sshd[^"]*"' <<<"$connections"
}
disable_ssh() {
    local enable active status listeners backup
    systemctl is-active --quiet apache2.service && [[ $(wiki_code) == 200 ]] ||
        { echo 'REVIEW  Expected Apache and wiki HTTP 200 before stopping SSH.'; return 1; }
    enable=$(systemctl is-enabled ssh.service 2>/dev/null || :)
    active=$(systemctl is-active ssh.service 2>/dev/null || :)
    status=$(systemctl is-enabled ssh.socket 2>/dev/null || :)
    if systemctl is-active --quiet ssh.socket ||
        [[ $status =~ ^(enabled|enabled-runtime|linked|linked-runtime|static)$ ]]; then
        echo 'REVIEW  SSH socket activation needs local review.'
        return 1
    fi
    case "$enable:$active" in
        disabled:inactive|masked:inactive) echo 'OK      SSH service is already inactive.'; return 0 ;;
        enabled:active|disabled:active|enabled:inactive) ;;
        *) echo 'REVIEW  Unexpected SSH service state.'; return 1 ;;
    esac
    if [[ -n ${SSH_CONNECTION-}${SSH_CLIENT-}${SSH_TTY-} ]] || ! no_ssh_sessions; then
        echo 'REVIEW  Active SSH connection found or connection check unavailable.'
        return 1
    fi
    backup=$(mktemp -d /root/mint21-ssh-service.XXXXXXXX) || return 1
    printf '%s\n%s\n' "$enable" "$active" >"$backup/state.before"
    printf 'Private rollback state: %s/state.before\n' "$backup"
    if ! no_ssh_sessions; then
        echo 'REVIEW  SSH connections changed during preflight.'
        return 1
    fi
    if systemctl disable --now ssh.service >"$backup/systemctl.log" 2>&1 &&
        [[ $(systemctl is-enabled ssh.service 2>/dev/null || :) == disabled ]] &&
        [[ $(systemctl is-active ssh.service 2>/dev/null || :) == inactive ]] &&
        listeners=$(ss -Hltnp) && ! grep -Eq '"sshd[^"]*"' <<<"$listeners" &&
        systemctl is-active --quiet apache2.service && [[ $(wiki_code) == 200 ]]; then
        echo 'OK      SSH is stopped and disabled. No OpenSSH listener found. Wiki still returns HTTP 200.'
        return 0
    fi
    if [[ $enable == enabled ]]; then
        systemctl enable ssh.service >>"$backup/systemctl.log" 2>&1 ||
            { echo 'REVIEW  Could not restore SSH enablement. See private log.'; return 1; }
    fi
    if [[ $active == active ]]; then
        systemctl start ssh.service >>"$backup/systemctl.log" 2>&1 ||
            { echo 'REVIEW  Could not restart the previous SSH service. See private log.'; return 1; }
    fi
    echo 'REVIEW  SSH or wiki verification failed. Restored the prior service state.'
    return 1
}

audit() {
    local mods line build package current
    if apache2ctl configtest >/dev/null 2>&1; then echo 'OK      Apache config syntax passes.'; fi
    mods=$(apache2ctl -M 2>/dev/null) || mods=''
    printf 'Apache modules for review: '
    awk '$1~/^(autoindex|status|info|proxy|cgi|cgid|dav|dav_fs|ssl)_module$/ {printf "%s ",$1}END{print ""}' <<<"$mods"
    if command -v curl >/dev/null; then
        build=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
            -sS -D - -o /dev/null --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null |
            awk 'tolower($1)=="server:" && $0 ~ /Apache\// {found=1} END{print found?"yes":"no"}')
        printf 'Wiki discloses Apache version in Server header: %s\n' "$build"
    fi
    for package in nmap zenmap wireshark tshark ettercap-common hydra john ophcrack aircrack-ng \
        netcat-traditional metasploit-framework hashcat sqlmap nikto sniffit tcpdump \
        snmpd salt-minion puppet puppet-agent ansible nagios-nrpe-server openvpn \
        vsftpd proftpd-core pure-ftpd telnetd samba; do
        current=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || continue
        [[ $current != installed ]] || printf 'Installed software candidate: %s\n' "$package"
    done
    for package in apache2 sudo linux-generic; do
        current=$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null) || continue
        [[ -n $current ]] || continue
        printf 'Installed and cached candidate (%s): ' "$package"
        apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$package" 2>/dev/null |
            awk '$1~/^(Installed:|Candidate:)$/ {printf "%s %s ",$1,$2}END{print ""}'
    done
    echo 'Audio/video candidate counts in /home /root /opt /srv /var/tmp:'
    for line in /home /root /opt /srv /var/tmp; do
        [[ -d $line ]] || continue
        printf '%s: ' "$line"
        find "$line" -xdev -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.wav' -o -iname '*.ogg' -o -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.webm' -o -iname '*.avi' \) \
            -not -path '/opt/CyberPatriot/*' -not -path '*/.cache/*' -printf . 2>/dev/null | wc -c
    done
}

failed=0
disable_ssh || failed=1
audit
exit "$failed"
