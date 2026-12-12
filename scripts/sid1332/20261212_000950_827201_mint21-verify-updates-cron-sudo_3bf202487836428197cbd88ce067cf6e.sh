#!/usr/bin/env bash
# READ ONLY: verify approved updates and audit requested cron/sudo/GUI/Pure-FTPd checks.
set -uo pipefail
export LC_ALL=C
shopt -s nullglob
(( EUID == 0 )) || exit 2
{ exec 3>/dev/tty; } 2>/dev/null || exit 2
echo '=== Independent update verification ==='
for pkg in bash pkexec polkitd policykit-1 libpolkit-agent-1-0 libpolkit-gobject-1-0 gir1.2-polkit-1.0; do
    expected=0.105-33ubuntu0.2; [[ $pkg != bash ]] || expected=5.1-6ubuntu1.1
    version=$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null) || version=missing
    printf '%s installed=%s expected=%s\n' "$pkg" "$version" "$expected"
done
if diff -qr /root/mint21-bash-polkit.Hykm9j4Y/pam.d /etc/pam.d >/dev/null; then
    echo 'PAM files still match the pre-update backup.'
else echo 'REVIEW PAM files differ from the pre-update backup.'; fi
[[ -z $(dpkg --audit 2>/dev/null) ]] && echo 'Package database audit clean.' || echo 'REVIEW Package database audit has findings.'
echo '=== Cron configuration metadata ==='
for file in /etc/crontab /etc/anacrontab /etc/cron.d/* /etc/cron.hourly/* /etc/cron.daily/* /etc/cron.weekly/* /etc/cron.monthly/*; do
    [[ -f $file ]] || continue
    if [[ $file =~ ^/etc/[a-zA-Z0-9_./+-]+$ ]]; then
        record=$(dpkg-query -S "$file" 2>/dev/null | head -n1) || record=''
        package=${record%%: /*}; [[ -n $record ]] || package=unowned
        stat -Lc '%n owner=%U:%G mode=%a' "$file"
        printf '  package=%s\n' "$package"
    fi
done
printf '\n=== Active system cron entries, VM console only ===\n' >&3
for file in /etc/crontab /etc/anacrontab /etc/cron.d/*; do
    [[ -f $file ]] || continue
    printf '\nCron source %q\n' "$file" >&3
    awk '!/^[[:space:]]*(#|$)/' "$file" | sed -n '1,40l' >&3
done
echo '=== Per-user crontab counts ==='
for user in root pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang; do
    entries=$(crontab -l -u "$user" 2>/dev/null) || entries=''
    count=$(awk '!/^[[:space:]]*(#|$)/ && !/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ {n++} END{print n+0}' <<<"$entries")
    if (( count )); then
        printf '%s active crontab lines=%s\n' "$user" "$count"
        printf '\nUser crontab %s\n' "$user" >&3
        printf '%s\n' "$entries" | sed -n '1,40l' >&3
    fi
done
echo '=== Sudoers syntax and effective authorization ==='
visudo -c >/dev/null 2>&1 && echo 'Sudoers syntax validates.' || echo 'REVIEW Sudoers syntax fails.'
for user in pparker tstark ppotts hhogan nfury cxavier rrichards; do
    if sudo -l -U "$user" -u root -- /usr/bin/id >/dev/null 2>&1; then echo "$user authorized for root id command"
    else echo "REVIEW $user root authorization missing"; fi
done
for user in bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang; do
    if sudo -l -U "$user" -u root -- /usr/bin/id >/dev/null 2>&1; then echo "REVIEW ordinary user $user authorized for root id"
    else echo "$user has no sudo grant for root id"; fi
    printf '\nEffective sudo grants for %s\n' "$user" >&3
    sudo -l -U "$user" 2>/dev/null | sed -n '1,35l' >&3
done
echo '=== Graphical boot target and required services ==='
systemctl get-default
for unit in graphical.target lightdm.service apache2.service polkit.service; do
    state=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s active=%s\n' "$unit" "$state"
done
echo '=== Pure-FTPd check ==='
for pkg in pure-ftpd pure-ftpd-common pure-ftpd-mysql pure-ftpd-postgresql pure-ftpd-ldap; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) != installed ]] || printf '%s installed\n' "$pkg"
done
for unit in pure-ftpd.service pure-ftpd.socket; do
    load=$(systemctl show "$unit" -p LoadState --value 2>/dev/null)
    active=$(systemctl is-active "$unit" 2>/dev/null) || :
    printf '%s load=%s active=%s\n' "$unit" "$load" "$active"
done
if [[ -z $(ss -H -lnt 'sport = :21') ]]; then echo 'No TCP port 21 listener.'
else echo 'REVIEW TCP port 21 listener present.'; fi
echo '=== Wiki health and scoring totals ==='
curl --noproxy '*' -s -o /dev/null --max-time 10 -w 'Wiki HTTP %{http_code}\n' http://wiki.arcfoundry.local/
report=/opt/CyberPatriot/scoring-report.html
if [[ -r $report ]]; then
    stat -c 'Report modified: %y' "$report"
    sed -E 's/<[^>]*>/ /g; s/&nbsp;/ /g' "$report" | tr '\r\n\t' '   ' | sed -E 's/[[:space:]]+/ /g' | grep -Eo '[0-9]+ out of [0-9]+ (points received|scored checks passed)|[0-9]+ penalties assessed|loss of [0-9]+ points' || :
fi
echo 'Read-only checks complete. Cron command lines and effective grants remain in the VM terminal.'
