#!/usr/bin/env bash
# READ-ONLY. Package integrity plus update-blocking and boot/client config checks.
set -u
export LC_ALL=C
shopt -s nullglob
act() { local f; for f in "$@"; do [[ -f $f ]] || continue; printf -- '--- %s ---\n' "$f"; awk '!/^[[:space:]]*(#|;|$)/ {print "  " $0}' "$f" | head -n 40; done; }

printf '===== APT: HOLDS, PINS, SOURCES, KEYS =====\n'
printf 'Held packages: %s\n' "$(apt-mark showhold | tr '\n' ' ')"
ls /etc/apt/preferences /etc/apt/preferences.d/* 2>/dev/null | sed 's/^/  pinning file: /'
act /etc/apt/preferences /etc/apt/preferences.d/*
printf 'Sources:\n'; act /etc/apt/sources.list /etc/apt/sources.list.d/*
printf 'Trusted keyring files: '; ls /etc/apt/trusted.gpg.d /etc/apt/keyrings 2>/dev/null | tr '\n' ' '; printf '\n'
printf 'apt.conf.d files not owned by a package (with active lines):\n'
for f in /etc/apt/apt.conf.d/*; do
    dpkg-query -S -- "$f" >/dev/null 2>&1 && continue
    printf -- '--- %s ---\n' "$f"; awk '!/^[[:space:]]*(#|\/\/|$)/ {print "  " $0}' "$f" | head -n 20
done
apt-config dump 2>/dev/null | grep -Ei 'AllowUnauthenticated|AllowInsecure|Verify-Peer|Verify-Host|AllowDowngrade|Periodic::(Enable|Update|Unattended)' | sed 's/^/  /'

printf '\n===== BOOT AND KERNEL COMMAND LINE =====\n'
act /etc/default/grub
ls /etc/grub.d 2>/dev/null | tr '\n' ' '; printf '\n'
printf 'Running kernel command line (words only): %s\n' "$(tr ' ' '\n' < /proc/cmdline | grep -vE '^(BOOT_IMAGE|root=|UUID)' | tr '\n' ' ')"
act /etc/modprobe.d/*.conf /etc/shells /etc/security/pam_env.conf

printf '\n===== SSH CLIENT DEFAULTS =====\n'
act /etc/ssh/ssh_config /etc/ssh/ssh_config.d/*.conf

printf '\n===== PACKAGE INTEGRITY (dpkg --verify; changed non-config files) =====\n'
timeout 170 dpkg --verify 2>/dev/null > /tmp/afa-dpkg-verify.txt
rc=$?
printf 'verify exit=%s, total changed entries=%s\n' "$rc" "$(wc -l < /tmp/afa-dpkg-verify.txt)"
printf 'Changed files that are NOT configuration files (the important ones):\n'
awk '$2 != "c" {print "  " $0}' /tmp/afa-dpkg-verify.txt | grep -vE '/(var/lib|var/cache|usr/share/(doc|man|info|locale)|usr/lib/python3)|\.pyc' | head -n 40
printf 'Changed configuration files (path only, flags shown):\n'
awk '$2 == "c" {print "  " $0}' /tmp/afa-dpkg-verify.txt | head -n 60
rm -f /tmp/afa-dpkg-verify.txt
printf '\nIntegrity audit complete. Nothing was changed.\n'
