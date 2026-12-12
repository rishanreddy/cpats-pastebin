#!/usr/bin/env bash
# READ-ONLY. Security-relevant Chromium profile settings: booleans, numbers and short
# plain values only. No URLs, history, cookies, tokens or credentials are printed.
set -u
export LC_ALL=C
p=/home/pparker/.config/chromium/Default/Preferences
[[ -f $p ]] || { echo "no Preferences file"; exit 0; }
printf 'file mtime: %s\n' "$(stat -c %y "$p" | cut -d. -f1)"
printf 'chromium running processes: %s\n' "$(pgrep -c -x chromium 2>/dev/null)"
python3 - "$p" <<'PY'
import json, sys, re
d = json.load(open(sys.argv[1]))
want = ("safebrowsing", "credentials", "password", "autofill", "https_only", "dns_over_https", "enable_do_not_track",
        "net", "privacy_sandbox", "signin", "sync", "download", "extensions", "profile", "browser", "alternate_error_pages",
        "search", "translate", "payments", "webkit", "intl", "ntp", "session", "plugins", "media", "permissions",
        "safety_hub", "tracking_protection", "enterprise", "protection", "third_party")
skip_val = re.compile(r"^(https?:|file:|/|data:)", re.I)
def walk(node, path, out):
    if isinstance(node, dict):
        for k, v in node.items():
            walk(v, path + [k], out)
    elif isinstance(node, bool) or isinstance(node, (int, float)):
        out.append((".".join(path), node))
    elif isinstance(node, str) and len(node) <= 30 and not skip_val.search(node):
        out.append((".".join(path), node))
out = []
for top in d:
    if any(top.startswith(w) for w in want):
        walk(d[top], [top], out)
bad_words = ("time", "stamp", "last", "count", "version", "id", "seed", "hash", "mac", "token", "email", "gaia", "name", "hostname")
shown = 0
for path, val in out:
    low = path.lower()
    if any(w in low.split(".")[-1] for w in bad_words) or "extensions.settings" in low or "extensions.commands" in low:
        continue
    print(f"  {path} = {val}")
    shown += 1
    if shown >= 140:
        print("  ... (truncated)")
        break
ext = d.get("extensions", {}).get("settings", {})
print("extension ids:", sorted(ext.keys()))
for eid, e in ext.items():
    print(f"  {eid}: location={e.get('location')} state={e.get('state')} from_webstore={e.get('from_webstore')} disable_reasons={e.get('disable_reasons')}")
PY
echo done
