#!/usr/bin/env bash
# Mint 21 Arc Foundry checklist. Read-only. Output is suitable for the public relay.
# Exit 0 = report produced (including REVIEWs), 2 = wrong OS or missing prerequisites.
# Run as root for protected checks. An unprivileged run still reports what it can.
set -u
set -o pipefail
export LC_ALL=C
shopt -s nullglob

section() { printf '\n== %s ==\n' "$1"; }
ok()      { printf 'OK      %s\n' "$*"; }
review()  { printf 'REVIEW  %s\n' "$*"; }
manual()  { printf 'LOCAL   %s\n' "$*"; }
info()    { printf 'INFO    %s\n' "$*"; }

if ! grep -Exq 'ID="?linuxmint"?' /etc/os-release 2>/dev/null ||
   ! grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release 2>/dev/null; then
    printf 'Expected Linux Mint 21.x. Checklist stopped.\n' >&2
    exit 2
fi
for cmd in awk grep id passwd dpkg-query stat find systemctl; do
    command -v "$cmd" >/dev/null || { printf 'Missing %s\n' "$cmd" >&2; exit 2; }
done

admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
staff=(bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
people=("${admins[@]}" "${staff[@]}")

active() {
    if systemctl is-active --quiet "$1" 2>/dev/null; then ok "$1 is active"
    else review "$1 is inactive, unavailable, or its state could not be read"; fi
}
installed() {
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]
}
# Count files by emitting one byte per match. No paths or file contents leave the VM.
count_files() {
    local label=$1 n
    shift
    if n=$(find "$@" -printf . 2>/dev/null | wc -c); then info "$label: $((n))"
    else review "$label: incomplete scan (permissions or a changing directory)"; fi
}

section '1. Mint 21 and forensics'
ok 'Operating system is Linux Mint 21.x'
(( EUID == 0 )) || info 'Running without root. Protected checks may need a second run.'
manual 'On the desktop, confirm the Unique Identifier, read and answer forensics, then open the scoring report. Keep those contents local.'

section '2. Official Mint updates and Chromium'
for pkg in chromium apache2 lightdm; do
    if ! installed "$pkg"; then review "$pkg package missing"; continue; fi
    current=$(dpkg-query -W -f='${Version}' "$pkg")
    candidate=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$pkg" 2>/dev/null |
        awk '$1=="Candidate:" {print $2}')
    if [[ -z $candidate || $candidate == '(none)' ]]; then review "$pkg has no readable cached candidate"
    elif [[ $candidate == "$current" ]]; then info "$pkg matches its cached APT candidate"
    else review "$pkg installed version differs from its cached candidate"; fi
done
if command -v apt-config >/dev/null; then
    for setting in Update-Package-Lists Unattended-Upgrade; do
        if apt-config dump 2>/dev/null | grep -Ex "APT::Periodic::${setting} \"1\";" >/dev/null; then
            ok "APT $setting is set to daily"
        else review "check automatic update schedule for $setting in Mint Update Manager"; fi
    done
fi
manual 'Verify enabled sources and package origins in Software Sources. Cached candidates alone cannot establish freshness or official origin.'

section '3. UFW and wiki access'
if (( EUID == 0 )) && command -v ufw >/dev/null; then
    firewall=$(ufw status verbose 2>/dev/null) || firewall=''
    if grep -Fxq 'Status: active' <<<"$firewall"; then ok 'UFW active'
    else review 'UFW inactive or status unavailable'; fi
    if grep -Eq '^Default: (deny|reject) \(incoming\), allow \(outgoing\)' <<<"$firewall"; then ok 'UFW defaults match checklist'
    else review 'check UFW default policies'; fi
else review 'UFW status requires the installed ufw tool and root'; fi
manual 'Review UFW rules for the internal wiki. Test from an authorized client before changing access.'

section '4. Antivirus'
info 'Skipped at user request'

section '5–6. Accounts, privileges and password aging'
for person in "${people[@]}"; do
    if ! awk -F: -v u="$person" '$1==u {found=1} END{exit !found}' /etc/passwd; then
        review "$person is missing from local accounts"; continue
    fi
    groups=$(id -nG "$person" 2>/dev/null) || { review "$person group lookup failed"; continue; }
    case " ${admins[*]} " in
        *" $person "*) [[ " $groups " == *' sudo '* ]] || review "$person is a listed admin outside the sudo group" ;;
        *) [[ " $groups " != *' sudo '* ]] || review "$person is a listed regular user in the sudo group" ;;
    esac
    for group in disk docker lxd; do
        [[ " $groups " != *" $group "* ]] || review "$person belongs to privileged group $group"
    done
    if (( EUID == 0 )); then
        if status=$(passwd -S "$person" 2>/dev/null); then
            read -r _ state last min max warn _ <<<"$status"
            case $state in P) ;; L) review "$person password is locked; confirm intended access" ;;
                NP) review "$person has an empty password" ;; *) review "$person password status unknown" ;; esac
            [[ $min == 10 && $max == 90 && $warn == 7 ]] || info "$person aging differs from checklist 90/10/7 (max/min/warn)"
        else review "$person password status unavailable"; fi
    fi
done
awk -F: -v allowed=" ${people[*]} " '
    $3>=1000 && $3<65534 && !index(allowed, " " $1 " ") {extra++}
    $3==0 && $1!="root" {zero++}
    $4==0 && $1!="root" {gidzero++}
    seen[$3]++ {duplicates++}
    END {printf "INFO    Unlisted UID 1000–65533 accounts: %d; extra UID 0: %d; non-root primary GID 0: %d; repeated UID entries: %d\n",extra,zero,gidzero,duplicates}
' /etc/passwd
awk -F: 'seen[$3]++ {n++} END{printf "INFO    Repeated group ID entries: %d\n", n}' /etc/group
if (( EUID == 0 )); then
    if passwd -S root 2>/dev/null | awk '$2=="L"{locked=1} END{exit !locked}'; then ok 'Root password locked'
    else review 'Root password lock missing or unreadable'; fi
else review 'Password status and existing-user aging require root'; fi
awk '$1~/^(PASS_MAX_DAYS|PASS_MIN_DAYS|PASS_WARN_AGE)$/ && $2~/^[0-9]+$/ {print "INFO    New-account default", $1, $2}' /etc/login.defs
manual 'Review unlisted accounts, low-UID interactive accounts and sudo grants on the VM. Verify hhogan privately; if its weak password is still in use, reset it locally and require a change at next login. Preserve pparker access.'

section '7. PAM'
for pair in common-password:pam_pwquality common-password:pam_pwhistory common-auth:pam_faillock; do
    stack=${pair%:*}; module=${pair#*:}
    if grep -E "^[[:space:]]*[^#].*[[:space:]]${module}\\.so([[:space:]]|$)" "/etc/pam.d/$stack" 2>/dev/null |
        grep -Ev '^[[:space:]]*#' >/dev/null; then info "$module referenced in $stack"
    else review "no active $module reference found directly in $stack"; fi
done
manual 'Check PAM ordering, includes, quality rules, history of five and lockout policy locally. A module reference alone cannot establish enforcement.'

section '8. Account-file permissions'
for spec in passwd:root:root:644 group:root:root:644 shadow:root:shadow:640 gshadow:root:shadow:640 sudoers:root:root:440; do
    file=${spec%%:*}; expected=${spec#*:}
    if [[ $(stat -Lc '%U:%G:%a' "/etc/$file" 2>/dev/null) == "$expected" ]]; then ok "/etc/$file ownership and mode"
    else review "/etc/$file differs from checklist $expected or is inaccessible"; fi
done

section '9. LightDM'
if grep -Eq '(^|/)lightdm$' /etc/X11/default-display-manager 2>/dev/null; then ok 'LightDM selected'
else review 'LightDM is not the configured display manager or selection unreadable'; fi
active lightdm.service
if command -v lightdm >/dev/null && dm_config=$(lightdm --show-config 2>&1); then
    if awk '/^\[[^]]+\]/ {seat=($0=="[Seat:*]")} seat && /(^|[[:space:]])allow-guest=false[[:space:]]*$/ {found=1} END {exit !found}' <<<"$dm_config"; then
        info 'LightDM wildcard seat explicitly disables guest access; review seat-specific overrides'
    else review 'no explicit guest disable found for the wildcard seat'; fi
fi
manual 'Inspect LightDM effective seat configuration locally for guest access and auto-login. Preserve access to the primary user.'

section '10–11. Prohibited media and software'
roots=()
for dir in /home /root /opt /srv; do [[ ! -d $dir ]] || roots+=("$dir"); done
if (( ${#roots[@]} )); then
    count_files 'Audio/video candidates on the scanned filesystems' "${roots[@]}" -xdev -type f \( -iname '*.mp3' -o -iname '*.flac' -o -iname '*.wav' -o -iname '*.mp4' -o -iname '*.mkv' -o -iname '*.avi' -o -iname '*.mov' -o -iname '*.wmv' \)
fi
for pkg in ettercap-common hydra john nmap wireshark aircrack-ng freeciv-client-gtk3 puppet-agent salt-minion chef ansible; do
    if installed "$pkg"; then review "$pkg is installed; classify its purpose against the README"; fi
done
manual 'Review files, hidden items, manually installed packages, Snap/Flatpak apps and management agents locally. File extensions and package names are leads.'

section '12. SSH'
if systemctl is-active --quiet ssh.service 2>/dev/null; then
    review 'SSH is active; confirm its purpose'
    if ssh_config=$(sshd -T 2>/dev/null); then
        for setting in 'permitrootlogin no' 'permitemptypasswords no'; do
            if grep -Fxq "$setting" <<<"$ssh_config"; then ok "SSH global $setting"
            else review "check SSH global $setting and Match overrides"; fi
        done
    else review 'effective SSH configuration unavailable'; fi
else info 'SSH service is inactive or unavailable'; fi

section '13. Network and kernel settings'
for key in net.ipv4.conf.all.accept_redirects net.ipv6.conf.all.accept_redirects net.ipv4.ip_forward net.ipv4.conf.all.rp_filter net.ipv4.tcp_syncookies kernel.randomize_va_space kernel.dmesg_restrict kernel.kptr_restrict fs.suid_dumpable fs.protected_hardlinks fs.protected_symlinks; do
    value=$(sysctl -n "$key" 2>/dev/null) || value=unknown
    [[ $value =~ ^[0-9]+$ ]] || value=unknown
    info "$key = $value"
done
manual 'Interpret routing and reverse-path filtering in the context of the wiki network.'

section '14–15. Critical services, startup and scheduled jobs'
active apache2.service
sites=(/etc/apache2/sites-enabled/*.conf)
if (( ${#sites[@]} )) && grep -Eiq '^[[:space:]]*Server(Name|Alias)[[:space:]]+([^#]*[[:space:]])?wiki\.arcfoundry\.local([[:space:]]|$)' "${sites[@]}" 2>/dev/null; then
    info 'Wiki hostname appears in an enabled Apache site'
else review 'confirm wiki vhost or default site locally'; fi
manual 'Open http://wiki.arcfoundry.local in the VM browser and confirm the actual wiki and a document load. Verify the CCS Client in the desktop scoring report.'
for unit in vsftpd xrdp smbd salt-minion puppet; do
    if systemctl is-active --quiet "$unit.service" 2>/dev/null; then review "$unit.service active; confirm business need"; fi
done
for dir in /etc/xdg/autostart /etc/cron.d /var/spool/cron/crontabs; do
    if [[ -d $dir ]]; then count_files "Regular files in $dir" "$dir" -maxdepth 1 -type f; fi
done
manual 'Review listeners, enabled services, desktop startup entries, system and user cron, and systemd timers locally. Keep command lines private.'

section '16. Sudoers'
if (( EUID == 0 )) && command -v visudo >/dev/null; then
    if visudo -c >/dev/null 2>&1; then ok 'Sudoers passes syntax check'
    else review 'Sudoers validation failed'; fi
else review 'Sudoers syntax check requires root and visudo'; fi
manual 'Verify effective grants, including aliases and NOPASSWD, on the VM. Test administrator sudo access in a separate terminal.'

section '17. Chromium for every user'
if [[ $(readlink -f /etc/alternatives/x-www-browser 2>/dev/null) == */chromium ]]; then info 'System browser alternative points to Chromium'
else review 'check system browser alternative'; fi
manual 'Check HTTP, HTTPS and HTML defaults in each desktop profile, along with extensions and safe browsing. Keep JavaScript available for the scoring report and HTTP available for the wiki.'

section '18–20. Logging, graphical boot and final verification'
active systemd-journald.service
if installed rsyslog; then active rsyslog.service; fi
if [[ $(systemctl get-default 2>/dev/null) == graphical.target ]]; then ok 'Graphical boot target selected'
else review 'check default boot target'; fi
manual 'Review authentication logs and failed units privately. After approved fixes, rerun this checklist, retest the wiki and sign-in, then compare the desktop score.'

section '21. Broader prohibited-software candidates'
dpkg-query -W -f='${binary:Package}\t${db:Status-Status}\t${Section}\n' 2>/dev/null |
    awk -F '\t' '$2=="installed" && ($3 ~ /(^|\/)games$/ || $1 ~ /^(tcpdump|telnet|inetutils-(telnet|ftp|rsh)|netcat|ncat|socat|nmap|zenmap|wireshark|tshark|hydra|john|hashcat|aircrack|ettercap|dsniff|nikto|sqlmap|metasploit|exploitdb|ophcrack|medusa|hping|kismet|reaver|transmission|deluge|qbittorrent|amule|rtorrent|hexchat|irssi|pidgin|filezilla|vsftpd|proftpd|pure-ftpd|openssh-server|xrdp|remmina|vino|x11vnc|tigervnc|tightvnc|teamviewer|anydesk|rustdesk|puppet|salt-|chef|cfengine|ansible|munin|nagios|zabbix|icinga|collectd|ganglia|landscape-client|osquery|openvpn|wireguard|tor$|tor:|torsocks|proxychains|celluloid|rhythmbox|hypnotix|aisleriot|gamemode)/) {print $1 " [" $3 "]"}'

section '22. Service and socket activation check'
for unit in ssh.service ssh.socket xrdp.service xrdp-sesman.service openvpn.service cups.service cups.socket cups-browsed.service avahi-daemon.service avahi-daemon.socket; do
    load=$(systemctl show "$unit" -p LoadState --value 2>/dev/null)
    [[ $load == not-found || -z $load ]] && continue
    running=$(systemctl is-active "$unit" 2>/dev/null) || :
    enabled=$(systemctl is-enabled "$unit" 2>/dev/null) || :
    printf 'INFO    %s active=%s enabled=%s\n' "$unit" "$running" "$enabled"
done
vpn_files=0
for item in /etc/openvpn/*.conf /etc/openvpn/client/*.conf /etc/openvpn/server/*.conf; do
    [[ -f $item ]] && ((vpn_files+=1))
done
printf 'INFO    OpenVPN configuration file count: %s\n' "$vpn_files"

section '23. Apache hardening verification'
apache2ctl configtest >/dev/null 2>&1 && ok 'Apache config validates' || review 'Apache configuration invalid'
grep -hEi '^[[:space:]]*(ServerSignature|ServerTokens|TraceEnable)[[:space:]]' /etc/apache2/conf-enabled/*.conf 2>/dev/null
awk '/^[[:space:]]*<Directory[[:space:]]+\/?var\/www\/?[">]/ {active=1} active && /^[[:space:]]*(Options|AllowOverride|Require)[[:space:]]/ {print} /^[[:space:]]*<\/Directory>/ {active=0}' /etc/apache2/apache2.conf
curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w 'INFO    Wiki home HTTP %{http_code}\n' http://wiki.arcfoundry.local/
curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -s -o /dev/null --max-time 10 -w 'INFO    Wiki docs HTTP %{http_code}\n' http://wiki.arcfoundry.local/docs/
echo 'Completed checklist recheck. Antivirus skipped as requested.'
