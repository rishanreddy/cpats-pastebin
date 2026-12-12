#!/usr/bin/env bash
# Approved: install the Debian 12 security kernel as an ADDITIONAL package. The running
# kernel stays installed and remains the boot fallback. No reboot, no service restart.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
check_core() {
    local s
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do systemctl is-active --quiet "$s" || return 1; done
}

(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release && grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ "$(dpkg --print-architecture)" == amd64 ]] || fail 'amd64 only.'
check_core || fail 'A required service is not active.'
[[ -z "$(dpkg --audit)" ]] || fail 'The package database needs review.'
fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 && fail 'dpkg lock is held; retry later.'

printf 'Running kernel: %s\nInstalled metapackage: %s\nCandidate: %s\n' "$(uname -r)" \
    "$(dpkg-query -W -f='${Version}' linux-image-amd64)" "$(apt-cache policy linux-image-amd64 | awk '$1=="Candidate:" {print $2}')"
printf 'Space: /boot free %s MiB, / free %s MiB\n' "$(df -Pm /boot | awk 'NR==2 {print $4}')" "$(df -Pm / | awk 'NR==2 {print $4}')"
(( $(df -Pm /boot | awk 'NR==2 {print $4}') >= 250 )) || fail '/boot has less than 250 MiB free; refusing so the boot partition cannot fill up.'
(( $(df -Pm / | awk 'NR==2 {print $4}') >= 1500 )) || fail 'Less than 1.5 GiB free on /.'

backup=$(mktemp -d /root/afa-state-kernel-install.XXXXXXXX)
printf 'Private backup: %s\n' "$backup"
cp -a /boot/grub/grub.cfg "$backup/grub.cfg.before" 2>/dev/null
ls -la /boot > "$backup/boot-listing.before"
dpkg-query -W -f='${Package} ${Version}\n' 'linux-image-*' > "$backup/kernels.before" 2>/dev/null

plan=$(apt-get -s --no-remove --no-install-recommends install linux-image-amd64 2>"$backup/plan.stderr") || fail 'Simulation failed.'
printf '%s\n' "$plan" | awk '/^(Inst|Remv|Purg|Conf) / {print "  plan:", $1, $2}'
bad=$(awk '/^(Remv|Purg) / {print "removal:", $2} /^Inst / { n=$2; sub(/:[a-z0-9-]+$/, "", n); if (n !~ /^(linux-image-amd64|linux-image-6\.1\.0-[0-9]+-amd64)$/) print "unexpected:", n }' <<< "$plan")
[[ -z $bad ]] || fail "Unexpected plan, nothing installed: $bad"
grep -E '^Inst linux-image-6\.1\.0-[0-9]+-amd64' <<< "$plan" >/dev/null || fail 'The plan does not install a new kernel image.'

printf '\n===== INSTALLING (about 3-4 minutes; the initramfs is generated here) =====\n'
if ! timeout 540 apt-get -o DPkg::Lock::Timeout=60 --no-remove --no-install-recommends -y install linux-image-amd64 > "$backup/install.log" 2>&1; then
    printf 'Install did not finish cleanly; completing pending configuration only.\n'
    timeout 120 dpkg --configure -a >> "$backup/install.log" 2>&1
    printf 'Last log lines:\n'; tail -n 8 "$backup/install.log" | sed 's/^/  /'
    fail 'Kernel install failed or timed out; see the private log. The running kernel is untouched.'
fi

printf '\n===== VERIFY =====\n'
image=$(dpkg-query -W -f='${Depends}' linux-image-amd64 | awk '{print $1}')
rel=${image#linux-image-}
printf 'Metapackage now: %s -> %s\n' "$(dpkg-query -W -f='${Version}' linux-image-amd64)" "$image"
[[ "$(dpkg-query -W -f='${db:Status-Status}' "$image")" == installed ]] || fail "$image is not fully installed."
[[ -s /boot/vmlinuz-$rel && -s /boot/initrd.img-$rel ]] || fail "Boot files for $rel are missing."
printf 'Boot files present: vmlinuz-%s and initrd.img-%s\n' "$rel" "$rel"
[[ -s /boot/vmlinuz-$(uname -r) && -s /boot/initrd.img-$(uname -r) ]] || fail 'The running kernel boot files are missing.'
printf 'Fallback (running kernel) boot files still present.\n'
grep -c "vmlinuz-$rel" /boot/grub/grub.cfg | sed 's/^/GRUB menu entries for the new kernel: /'
grep -c "vmlinuz-$(uname -r)" /boot/grub/grub.cfg | sed 's/^/GRUB menu entries for the running kernel: /'
[[ -z "$(dpkg --audit)" ]] || fail 'dpkg --audit is not clean.'
check_core || fail 'A required service is not active after the install.'
printf '/boot free now: %s MiB. Required services active. Running kernel is still %s (no reboot performed).\n' "$(df -Pm /boot | awk 'NR==2 {print $4}')" "$(uname -r)"
printf 'Undo: apt-get remove %s (never remove the running kernel).\n' "$image"
