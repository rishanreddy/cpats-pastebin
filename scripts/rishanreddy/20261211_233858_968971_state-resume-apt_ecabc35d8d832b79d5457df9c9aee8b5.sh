#!/usr/bin/env bash
# Approved: resume the single stopped apt-get process (SIGCONT only) so the
# in-progress upgrade can finish. Kills nothing, removes nothing.
set -u
export LC_ALL=C
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

(( EUID == 0 )) || fail 'Run through the root runner.'
mapfile -t rows < <(ps -eo pid=,comm=,stat= | awk '$2=="apt-get"')
(( ${#rows[@]} == 1 )) || fail "Expected exactly one apt-get process; found ${#rows[@]}. Not touching anything."
read -r pid comm stat <<< "${rows[0]}"
[[ "$stat" == T* ]] || fail "The apt-get process (pid $pid) is not in stopped state ($stat). Not sending a signal."
fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 || fail 'The dpkg lock is not held; nothing to resume.'
printf 'Resuming pid %s (was state %s).\n' "$pid" "$stat"
kill -CONT -- "$pid" || fail 'Could not send SIGCONT.'
sleep 3
newstat=$(ps -o stat= -p "$pid" 2>/dev/null) || fail 'The process is gone after resuming; check manually.'
printf 'New state: %s\n' "$newstat"
case "$newstat" in
    R*|S*|D*) printf 'The process is running again.\n' ;;
    T*) fail 'The process is still stopped after SIGCONT; do not retry blindly, investigate the owning terminal/job control.' ;;
    *) printf 'Unrecognized state; check manually: %s\n' "$newstat" ;;
esac
for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
    systemctl is-active --quiet "$s" || fail "$s is not active after resuming."
done
printf 'Required services remain active. Let it continue; check back with a read-only progress script, not another upgrade attempt.\n'
