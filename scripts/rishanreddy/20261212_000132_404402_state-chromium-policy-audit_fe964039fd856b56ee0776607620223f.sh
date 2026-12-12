#!/usr/bin/env bash
# READ-ONLY. Check Chromium's enforced policy state and one profile's current prefs.
set -u
export LC_ALL=C
printf '===== EXISTING CHROMIUM POLICY FILES =====\n'
for d in /etc/chromium/policies/managed /etc/chromium/policies/recommended /etc/opt/chrome/policies/managed; do
    if [[ -d $d ]]; then
        printf '%s exists, files: %s\n' "$d" "$(ls "$d" 2>/dev/null | tr '\n' ' ')"
    else
        printf '%s: absent\n' "$d"
    fi
done
printf '\n===== PPARKER PROFILE: KEY PREFERENCE VALUES =====\n'
p=/home/pparker/.config/chromium/Default/Preferences
if [[ -f $p ]]; then
    python3 - "$p" <<'PY' 2>/dev/null || grep -oE '"(credentials_enable_service|safebrowsing|password_manager)[^,]{0,60}' "$p" | head -20
import json,sys
d=json.load(open(sys.argv[1]))
def g(*keys):
    cur=d
    for k in keys:
        cur=cur.get(k,{}) if isinstance(cur,dict) else {}
    return cur
print("credentials_enable_service:", d.get("credentials_enable_service"))
print("safebrowsing.enabled:", d.get("safebrowsing",{}).get("enabled"))
print("profile.default_content_setting_values.popups:", d.get("profile",{}).get("default_content_setting_values",{}).get("popups"))
print("extensions.ui.developer_mode:", d.get("extensions",{}).get("ui",{}).get("developer_mode"))
ext = d.get("extensions",{}).get("settings",{})
print("installed extension ids:", list(ext.keys()))
PY
else
    echo "no Preferences file for pparker yet"
fi
printf '\n===== INSTALLED CHROMIUM EXTENSIONS ON DISK (any user) =====\n'
find /home/*/.config/chromium/*/Extensions -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sed 's#.*/Extensions/##'
printf '\n===== CHROMIUM VERSION =====\n'
dpkg-query -W -f='${Version}\n' chromium 2>/dev/null
echo done
