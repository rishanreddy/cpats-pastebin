#!/usr/bin/env bash
set -uo pipefail
export LC_ALL=C
dpkg-query -W -f='${Package} ${db:Status-Status} ${Version}\n' clamav clamav-daemon 2>/dev/null
systemctl stop clamav-freshclam >/dev/null 2>&1
timeout 90 freshclam 2>&1 | tail -n 10
systemctl enable --now clamav-freshclam >/dev/null 2>&1
echo "freshclam service: $(systemctl is-active clamav-freshclam 2>/dev/null)"
ls -la /var/lib/clamav/*.cvd /var/lib/clamav/*.cld 2>/dev/null
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" && echo "$s active" || echo "$s NOT active"
done
echo done
