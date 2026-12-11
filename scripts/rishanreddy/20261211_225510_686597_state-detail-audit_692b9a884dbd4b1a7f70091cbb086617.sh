#!/usr/bin/env bash
# PURPOSE: READ-ONLY detail check for the next batch. Changes nothing.
# Prints key type and comment only, never key material.
set -u
export LC_ALL=C

printf '===== ROOT AUTHORIZED KEYS (type and comment only) =====\n'
ls -la /root/.ssh 2>/dev/null | awk 'NR>1 {print "  " $1, $3, $5, $9}'
awk '!/^[[:space:]]*(#|$)/ {
    n++; type="?"; comment="(none)"
    for (i=1;i<=NF;i++) if ($i ~ /^(ssh-|ecdsa-|sk-)/) { type=$i; if (i+2<=NF) { comment=$(i+2); for (j=i+3;j<=NF;j++) comment=comment " " $j }; break }
    gsub(/[^A-Za-z0-9@._ -]/, "?", comment)
    printf "  key %d: type=%s options=%s comment=%s\n", n, type, ($1 ~ /^(ssh-|ecdsa-|sk-)/ ? "none" : "present"), comment
}' /root/.ssh/authorized_keys 2>/dev/null
for f in /root/.ssh/authorized_keys2 /etc/ssh/sshd_config.d/*; do [[ -e "$f" ]] && printf 'Also present: %s\n' "$f"; done
/usr/sbin/sshd -T 2>/dev/null | awk '$1 ~ /^(authorizedkeysfile|permitrootlogin)$/ {print "  sshd:", $0}'
printf 'Other authorized_keys files outside /root and /home:\n'
timeout 15 find / -xdev -name 'authorized_keys*' -not -path '/proc/*' -not -path '/home/*' -not -path '/root/*' 2>/dev/null | head -n 10

printf '\n===== GDM ROOT AND LOGIN SETTINGS =====\n'
for f in /etc/gdm3/daemon.conf /etc/gdm3/custom.conf /etc/gdm3/greeter.dconf-defaults; do
    [[ -f "$f" ]] || continue
    awk -v file="$f" '
        /^\[/ { section=$0 }
        /^[[:space:]]*(AllowRoot|AutomaticLoginEnable|AutomaticLogin|TimedLoginEnable|TimedLogin|DisallowTCP|disable-user-list)[[:space:]]*=/ {
            gsub(/[[:space:]]/, "", $0); print "  " file " " section " " $0 }
    ' "$f"
done
stat -c '  %n %U:%G %a' /etc/gdm3/daemon.conf /etc/gdm3/custom.conf 2>/dev/null

printf '\n===== EXACT POSTFIX VALUES =====\n'
for p in inet_interfaces inet_protocols mydestination myorigin relayhost smtpd_banner smtpd_helo_required \
    smtpd_sasl_security_options smtpd_sasl_auth_enable broken_sasl_auth_clients smtpd_tls_auth_only \
    smtpd_use_tls smtpd_tls_security_level smtp_tls_security_level smtpd_tls_cert_file mailbox_size_limit \
    biff append_dot_mydomain recipient_delimiter smtpd_relay_restrictions smtpd_recipient_restrictions \
    smtpd_client_restrictions smtpd_helo_restrictions smtpd_sender_restrictions; do
    printf '  %s = %s\n' "$p" "$(postconf -h "$p" 2>/dev/null | head -c 160)"
done
printf 'mynetworks (effective): %s\n' "$(postconf -h mynetworks)"
printf 'Postfix SASL service-level restrictions: '
postconf -P 2>/dev/null | awk -F' = ' '$1 ~ /^smtp\/inet\// {n++} END {print n+0 " smtp/inet overrides"}'

printf '\n===== MANAPLUS AND OTHER APPLICATIONS =====\n'
for p in manaplus gimp sox libsox-fmt-all rhythmbox vlc; do
    dpkg-query -W -f='  ${Package} ${db:Status-Status} ${Version}\n' "$p" 2>/dev/null
done
dpkg-query -W -f='${Description}\n' manaplus 2>/dev/null | head -n 2 | sed 's/^/  /'
if plan=$(timeout 15 apt-get -s -o Debug::NoLocking=1 remove manaplus 2>/dev/null); then
    awk '/^(Remv|Purg) / {print "  Would remove:", $2}' <<< "$plan"
fi
printf 'Games and entertainment launchers in the applications menu:\n'
grep -lE '^Categories=.*(Game|AudioVideo;Player)' /usr/share/applications/*.desktop 2>/dev/null | sed 's|^/usr/share/applications/|  |' | head -n 20
printf '\nDetail audit complete. Nothing was changed.\n'
