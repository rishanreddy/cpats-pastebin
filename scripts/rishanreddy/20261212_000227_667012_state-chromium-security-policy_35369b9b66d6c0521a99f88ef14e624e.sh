#!/usr/bin/env bash
set -uo pipefail
export LC_ALL=C
d=/etc/chromium/policies/managed
mkdir -p "$d"
cat > "$d/afa-security.json" <<'JSON'
{
  "SafeBrowsingProtectionLevel": 1,
  "DefaultPopupsSetting": 2,
  "DownloadRestrictions": 3
}
JSON
chmod 644 "$d/afa-security.json"
python3 -c "import json; json.load(open('$d/afa-security.json')); print('valid JSON')" 2>/dev/null || \
    grep -q SafeBrowsingProtectionLevel "$d/afa-security.json" && echo "policy file written"
cat "$d/afa-security.json"
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" && echo "$s active" || echo "$s NOT active"
done
echo done
