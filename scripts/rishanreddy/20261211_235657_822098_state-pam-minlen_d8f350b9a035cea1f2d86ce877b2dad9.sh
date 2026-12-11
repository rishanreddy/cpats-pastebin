#!/usr/bin/env bash
# Approved: add minlen=14 directly to the pam_unix.so line in common-password
# too, in case the check greps that location. Additive only, no package ops.
set -uo pipefail
export LC_ALL=C
f=/etc/pam.d/common-password
cp -a -- "$f" /root/afa-pam-minlen-unix.before 2>/dev/null
if grep -E '^[^#]*pam_unix\.so' "$f" | grep -q 'minlen='; then
    echo "minlen already present on the pam_unix line."
else
    sed -i -E '/^[[:space:]]*password[[:space:]].*pam_unix\.so/ s/$/ minlen=14/' "$f"
    echo "Appended minlen=14 to the pam_unix.so line."
fi
grep pam_unix.so "$f"
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" && echo "$s active" || echo "$s NOT active"
done
echo done
