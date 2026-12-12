#!/usr/bin/env bash
# Approved: disable GDM XDMCP in daemon.conf. Does NOT restart GDM (that would end
# the logged-in desktop session). Backs up first and rolls back if verification fails.
set -Eeuo pipefail
export LC_ALL=C
umask 077

f=/etc/gdm3/daemon.conf
backup=''
temp=''
changed=false
verified=false
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

cleanup() {
    local status=$?
    trap - EXIT
    set +e
    [[ -n $temp ]] && rm -f -- "$temp"
    if (( status != 0 )) && [[ $changed == true && $verified == false && -f $backup/daemon.conf.before ]]; then
        temp=$(mktemp /etc/gdm3/.afa-restore.XXXXXXXX)
        cp -a -- "$backup/daemon.conf.before" "$temp" && mv -fT -- "$temp" "$f" && printf 'Restored the original daemon.conf.\n' >&2
    fi
    (( status != 0 )) && [[ -n $backup ]] && printf 'Private backup: %s\n' "$backup" >&2
    exit "$status"
}
trap cleanup EXIT

(( EUID == 0 )) || fail 'Run through the root runner.'
[[ -f $f && ! -L $f ]] || fail 'Unexpected daemon.conf.'
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" || fail "$s is not active."
done

backup=$(mktemp -d /root/afa-state-xdmcp.XXXXXXXX)
cp -a -- "$f" "$backup/daemon.conf.before"
printf 'Private backup: %s\n' "$backup"

printf 'Before: [xdmcp] section present: %s; Enable lines in it: %s\n' \
    "$(grep -cE '^\[xdmcp\]' "$f")" \
    "$(awk '/^\[/ {s=$0} s=="[xdmcp]" && /^[[:space:]]*#?[[:space:]]*Enable[[:space:]]*=/ {n++} END {print n+0}' "$f")"
awk '/^\[/ {s=$0} s=="[xdmcp]" && /^[[:space:]]*Enable[[:space:]]*=/ {print "Before value:", $0}' "$f"

# Rewrite: set an active Enable=false in [xdmcp], replacing any active/commented Enable line there,
# or adding the line (and the section if absent). Everything else is copied unchanged.
awk '
    function flush_missing() { if (in_x && !done) { print "Enable=false"; done=1 } }
    /^\[/ { flush_missing(); in_x = ($0 == "[xdmcp]"); if (in_x) seen=1 }
    in_x && /^[[:space:]]*#?[[:space:]]*Enable[[:space:]]*=/ { if (!done) { print "Enable=false"; done=1 } next }
    { print }
    END { flush_missing(); if (!seen) { print ""; print "[xdmcp]"; print "Enable=false" } }
' "$backup/daemon.conf.before" > "$backup/daemon.conf.staged"

# Only the xdmcp Enable setting may differ.
diff <(grep -vE '^\[xdmcp\]$|^[[:space:]]*#?[[:space:]]*Enable[[:space:]]*=' "$backup/daemon.conf.before" | grep -v '^$') \
     <(grep -vE '^\[xdmcp\]$|^[[:space:]]*#?[[:space:]]*Enable[[:space:]]*=' "$backup/daemon.conf.staged" | grep -v '^$') >/dev/null ||
    fail 'The staged file changed more than the XDMCP setting.'
awk '/^\[/ {s=$0} s=="[xdmcp]" && /^Enable=false$/ {n++} END {exit !(n==1)}' "$backup/daemon.conf.staged" || fail 'Staged file does not contain exactly one Enable=false in [xdmcp].'
grep -E '^[[:space:]]*AutomaticLoginEnable[[:space:]]*=[[:space:]]*true' "$backup/daemon.conf.staged" >/dev/null || fail 'Auto-login line would be lost.'

cmp -s -- "$f" "$backup/daemon.conf.before" || fail 'daemon.conf changed during staging.'
temp=$(mktemp /etc/gdm3/.afa-xdmcp.XXXXXXXX)
cp -a -- "$f" "$temp"; cat "$backup/daemon.conf.staged" > "$temp"
mv -fT -- "$temp" "$f"; temp=''
changed=true

awk '/^\[/ {s=$0} s=="[xdmcp]" && /^Enable=false$/ {n++} END {exit !(n==1)}' "$f" || fail 'Verification of the new setting failed.'
awk '/^\[/ {s=$0} s=="[security]" && /^[[:space:]]*AllowRoot[[:space:]]*=[[:space:]]*false/ {n++} END {exit !(n==1)}' "$f" || fail 'The earlier AllowRoot=false setting is no longer intact.'
grep -E '^[[:space:]]*AutomaticLogin[[:space:]]*=[[:space:]]*pparker' "$f" >/dev/null || fail 'The primary automatic login changed.'
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" || fail "$s is not active after the change."
done
verified=true
printf 'After: XDMCP Enable=false is set; AllowRoot=false and pparker auto-login are intact.\n'
printf 'GDM was NOT restarted. UDP 177 listener now: %s (it closes when GDM next restarts).\n' "$(ss -H -ulnp 'sport = :177' | awk '{print $5}' | head -n1)"
printf 'Undo: restore %s/daemon.conf.before to /etc/gdm3/daemon.conf.\n' "$backup"
