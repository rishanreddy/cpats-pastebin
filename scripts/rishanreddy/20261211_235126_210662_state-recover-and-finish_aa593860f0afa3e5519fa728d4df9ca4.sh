#!/usr/bin/env bash
# Approved: safely end the stuck upgrade, repair dpkg state, finish pending
# config, hold grub-pc, install ClamAV. Time-critical; each section isolated.
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1
umask 077
log() { printf '%s\n' "$*"; }
ok()  { log "OK: $*"; }
bad() { log "FAIL: $*"; }

check_core() {
    local s ok=0
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
        systemctl is-active --quiet "$s" || { bad "$s is not active."; ok=1; }
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || { bad 'UFW is not active.'; ok=1; }
    return $ok
}

printf '===== STEP 1: FIND AND SAFELY END THE STUCK PROCESS =====\n'
pid=$(ps -eo pid,comm | awk '$2=="apt-get"{print $1}' | head -n1)
if [[ -n "${pid:-}" ]]; then
    log "Found apt-get pid $pid, state $(ps -o stat= -p "$pid" 2>/dev/null)"
    kill -CONT -- "$pid" 2>/dev/null
    sleep 2
    if kill -0 -- "$pid" 2>/dev/null; then
        kill -TERM -- "$pid" 2>/dev/null
        for i in 1 2 3 4 5 6 7 8; do kill -0 -- "$pid" 2>/dev/null || break; sleep 2; done
    fi
    if kill -0 -- "$pid" 2>/dev/null; then
        log "Still alive; sending SIGKILL as last resort."
        kill -KILL -- "$pid" 2>/dev/null
        sleep 2
    fi
    kill -0 -- "$pid" 2>/dev/null && bad "pid $pid still present." || ok "stuck process ended."
else
    ok "no apt-get process found; already clear."
fi
rm -f /usr/sbin/policy-rc.d
fuser -k /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock 2>/dev/null || true
sleep 1

printf '\n===== STEP 2: PRESEED GRUB-PC SO IT DOES NOT PROMPT =====\n'
bootdev=$(findmnt -n -o SOURCE /boot 2>/dev/null || findmnt -n -o SOURCE / 2>/dev/null)
disk=$(lsblk -no PKNAME "$bootdev" 2>/dev/null | head -n1)
[[ -n "$disk" ]] && disk="/dev/$disk" || disk="$bootdev"
if [[ -n "$disk" ]]; then
    log "Using existing boot disk: $disk"
    debconf-set-selections <<EOF
grub-pc grub-pc/install_devices multiselect $disk
grub-pc grub-pc/install_devices_empty boolean false
grub-pc grub-pc/install_devices_failed boolean true
EOF
    ok "grub-pc debconf answers preseeded to the current boot disk."
else
    bad "could not determine boot disk; grub-pc may prompt again."
fi
apt-mark hold grub-pc >/dev/null 2>&1 && ok "grub-pc held (won't be touched by future upgrades)." || log "grub-pc hold: n/a"

printf '\n===== STEP 3: REPAIR DPKG STATE =====\n'
if timeout 600 dpkg --configure -a > /root/afa-recover-dpkg-configure.log 2>&1; then
    ok "dpkg --configure -a completed."
else
    bad "dpkg --configure -a reported an error; see /root/afa-recover-dpkg-configure.log"
fi
timeout 300 apt-get -o DPkg::Lock::Timeout=60 -y -f install > /root/afa-recover-fix-install.log 2>&1
audit=$(dpkg --audit 2>&1)
[[ -z "$audit" ]] && ok "dpkg --audit clean." || { bad "dpkg --audit:"; printf '%s\n' "$audit" | sed 's/^/  /'; }

printf '\n===== STEP 4: FINISH REMAINING UPGRADES (grub-pc excluded) =====\n'
timeout 900 apt-get -o DPkg::Lock::Timeout=60 -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold --no-install-recommends -y upgrade \
    > /root/afa-recover-upgrade.log 2>&1
remaining=$(apt-get -s upgrade 2>/dev/null | grep -c '^Inst ')
log "Packages still eligible for upgrade: $remaining (grub-pc on hold; kernel intentionally held back)"
check_core && ok "required services active after upgrade pass." || bad "a required service needs attention."

printf '\n===== STEP 5: INSTALL CLAMAV =====\n'
if dpkg-query -W -f='${db:Status-Status}' clamav 2>/dev/null | grep -qx installed; then
    ok "clamav already installed."
else
    plan=$(apt-get -s --no-install-recommends install clamav clamav-daemon 2>/dev/null)
    if grep -qE '^Remv ' <<< "$plan"; then
        bad "install plan includes a removal; skipping clamav for safety."
    else
        if timeout 600 apt-get -o DPkg::Lock::Timeout=60 --no-install-recommends -y install clamav clamav-daemon \
            > /root/afa-recover-clamav.log 2>&1; then
            ok "clamav and clamav-daemon installed."
            systemctl stop clamav-freshclam >/dev/null 2>&1
            timeout 120 freshclam > /root/afa-recover-freshclam.log 2>&1 && ok "signatures updated." || bad "freshclam did not complete; see log."
            systemctl enable --now clamav-freshclam >/dev/null 2>&1 && ok "clamav-freshclam enabled." || bad "could not enable clamav-freshclam."
        else
            bad "clamav installation failed; see /root/afa-recover-clamav.log"
        fi
    fi
fi

printf '\n===== FINAL VERIFICATION =====\n'
[[ -z "$(dpkg --audit 2>&1)" ]] && ok "package database clean." || bad "package database still needs review."
check_core && ok "gdm/postfix/ssh/ccsclient/ufw all healthy." || bad "a required service is down -- check immediately."
for p in 22 25; do
    l=$(ss -H -ltn "sport = :$p"); [[ -n "$l" ]] && ok "TCP $p listening." || bad "TCP $p NOT listening."
done
dpkg-query -W -f='${db:Status-Status}\n' clamav clamav-daemon 2>/dev/null
printf 'Packages still upgradable (grub-pc/kernel excluded by design): %s\n' "$remaining"
printf '\nRecovery and ClamAV pass complete.\n'
