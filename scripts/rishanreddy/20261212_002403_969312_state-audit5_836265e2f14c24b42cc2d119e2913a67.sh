#!/usr/bin/env bash
# READ-ONLY. Active lines of small system config files that could hold planted settings.
# Never prints passwords/keys: network connection files are listed by name only.
set -u
export LC_ALL=C
shopt -s nullglob
act() { # act FILE... : print active (non-comment, non-blank) lines with the file name
    local f
    for f in "$@"; do
        [[ -f $f ]] || continue
        printf -- '--- %s ---\n' "$f"
        awk '!/^[[:space:]]*(#|;|$)/ {print "  " $0}' "$f" | head -n 60
    done
}

printf '===== SYSCTL FILES (all active lines) =====\n'
act /etc/sysctl.conf /etc/sysctl.d/*.conf /run/sysctl.d/*.conf /usr/local/lib/sysctl.d/*.conf /usr/lib/sysctl.d/*.conf
printf 'Files in sysctl.d directories that are NOT package-owned:\n'
for f in /etc/sysctl.d/* /usr/local/lib/sysctl.d/* /run/sysctl.d/*; do
    [[ -f $f ]] || continue
    dpkg-query -S -- "$f" >/dev/null 2>&1 || printf '  %s (%s)\n' "$f" "$(stat -c '%y' "$f" | cut -d. -f1)"
done
printf 'Live values of common hardening keys:\n'
for k in kernel.randomize_va_space kernel.sysrq kernel.core_pattern kernel.dmesg_restrict kernel.kptr_restrict kernel.yama.ptrace_scope kernel.unprivileged_bpf_disabled fs.suid_dumpable fs.protected_hardlinks fs.protected_symlinks net.ipv4.icmp_echo_ignore_broadcasts net.ipv4.icmp_ignore_bogus_error_responses net.ipv4.conf.all.log_martians net.ipv4.conf.all.accept_redirects net.ipv4.conf.all.secure_redirects net.ipv4.conf.all.send_redirects net.ipv4.conf.all.accept_source_route net.ipv4.conf.all.rp_filter net.ipv4.ip_forward net.ipv6.conf.all.accept_redirects net.ipv6.conf.all.accept_ra net.ipv6.conf.all.forwarding net.ipv4.tcp_syncookies net.ipv4.tcp_rfc1337 net.ipv4.tcp_timestamps; do
    printf '  %s = %s\n' "$k" "$(sysctl -n "$k" 2>/dev/null)"
done

printf '\n===== FIREWALL DETAIL =====\n'
ufw status verbose 2>&1 | head -n 20 | sed 's/^/  /'
act /etc/default/ufw /etc/ufw/ufw.conf

printf '\n===== MOUNTS AND LIMITS =====\n'
act /etc/fstab /etc/security/limits.conf /etc/security/access.conf /etc/security/namespace.conf
ls /etc/security/limits.d 2>/dev/null | sed 's/^/  limits.d: /'
mount | awk '$3 ~ /^\/(tmp|dev\/shm|var\/tmp|home)$/ {print "  mount:", $3, $6}'

printf '\n===== CUPS =====\n'
act /etc/cups/cupsd.conf /etc/cups/cups-browsed.conf

printf '\n===== BANNERS AND LOGIN SCREEN =====\n'
for f in /etc/issue /etc/issue.net /etc/motd; do [[ -f $f ]] && printf '  %s: %s bytes\n' "$f" "$(stat -c %s "$f")"; done
act /etc/gdm3/greeter.dconf-defaults /etc/gdm3/custom.conf
for f in /etc/dconf/db/*.d/*; do [[ -f $f ]] && { printf -- '--- %s ---\n' "$f"; awk '!/^[[:space:]]*(#|$)/ {print "  " $0}' "$f" | head -n 30; }; done
act /etc/dconf/profile/*
act /etc/gdm3/daemon.conf

printf '\n===== NETWORK CONFIG (names only for connection files) =====\n'
ls /etc/NetworkManager/system-connections 2>/dev/null | sed 's/^/  connection: /'
act /etc/NetworkManager/NetworkManager.conf /etc/NetworkManager/conf.d/*.conf /etc/network/interfaces /etc/network/interfaces.d/*
act /etc/host.conf /etc/nsswitch.conf /etc/hostname

printf '\n===== ENABLED UNITS WORTH A LOOK =====\n'
for s in bluetooth ModemManager wpa_supplicant power-profiles-daemon switcheroo-control accounts-daemon udisks2 saned speech-dispatcher open-vm-tools vgauth; do
    printf '  %s: enabled=%s active=%s\n' "$s" "$(systemctl is-enabled "$s" 2>/dev/null)" "$(systemctl is-active "$s" 2>/dev/null)"
done
printf '\nAudit 5 complete. Nothing was changed.\n'
