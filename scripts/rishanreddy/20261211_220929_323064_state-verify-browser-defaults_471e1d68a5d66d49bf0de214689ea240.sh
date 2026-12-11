#!/usr/bin/env bash
# Read-only verification of sudo, Chromium and per-user web defaults.
set -uo pipefail
export LC_ALL=C

failures=0
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures + 1)); }
admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
users=("${admins[@]}" bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner
       rlebeau sstorm jstorm clang)

printf '===== PACKAGE AND SERVICE VERIFICATION =====\n'
for package in sudo chromium chromium-common chromium-sandbox; do
    installed=$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null)
    candidate=$(apt-cache policy "$package" | awk '$1 == "Candidate:" { print $2 }')
    if [[ -n "$installed" && "$installed" == "$candidate" ]]; then
        pass "$package matches the official candidate ($installed)."
    else
        fail "$package does not match the current candidate."
    fi
done
if audit=$(dpkg --audit 2>&1) && [[ -z "$audit" ]]; then pass 'Package database audit is clean.'
else fail 'Package database needs review.'; fi
if visudo -c >/dev/null 2>&1; then pass 'Sudo configuration validates.'
else fail 'Sudo configuration did not validate.'; fi
for name in "${admins[@]}"; do
    sudo -n -l -U "$name" -- /usr/bin/true >/dev/null 2>&1 || fail "Expected sudo policy missing: $name"
done
for service in ssh.service gdm.service postfix@-.service ccsclient.service; do
    if systemctl is-active --quiet "$service"; then pass "$service is active."
    else fail "$service is not active."; fi
done
if ufw status | grep -Fx 'Status: active' >/dev/null; then pass 'UFW is active.'
else fail 'UFW is inactive.'; fi

printf '\n===== CHROMIUM DEFAULT HANDLERS =====\n'
browser=$(readlink -f /etc/alternatives/x-www-browser 2>/dev/null)
if [[ "$browser" == /usr/bin/chromium ]]; then pass 'The system web-browser alternative is Chromium.'
else printf 'REVIEW: The system x-www-browser alternative does not resolve to /usr/bin/chromium.\n'; fi

defaults_ok=0
for name in "${users[@]}"; do
    mismatch=false
    for mime in x-scheme-handler/http x-scheme-handler/https text/html; do
        reply=$(timeout 3 runuser -u "$name" -- env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C \
            "HOME=/home/$name" "USER=$name" XDG_CURRENT_DESKTOP=GNOME gio mime "$mime" 2>/dev/null)
        handler=$(awk '/^Default application for / { print $NF; exit }' <<< "$reply")
        if [[ "$handler" != chromium.desktop ]]; then
            printf 'REVIEW: %s does not resolve to Chromium for %s.\n' "$name" "$mime"
            mismatch=true
        fi
    done
    if [[ "$mismatch" == false ]]; then defaults_ok=$((defaults_ok + 1)); fi
done
printf 'Authorized users with Chromium for HTTP, HTTPS and HTML: %d/%d\n' "$defaults_ok" "${#users[@]}"
printf 'Package and service verification failures: %d\n' "$failures"
(( failures == 0 ))
