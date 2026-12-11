#!/usr/bin/env bash
# Approved Debian 12 batch of seven changes. Each step runs in isolation and
# rolls back only its own change if it or the post-step service check fails.
# 1 root authorized_keys  2 GDM AllowRoot  3 ManaPlus  4 Postfix hardening
# 5 adm/lpadmin groups    6 LOG_UNKFAIL_ENAB  7 cups-browsed and avahi
set -uo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077

admins=(pparker tstark ppotts hhogan nfury cxavier rrichards)
users=("${admins[@]}" bbanner swilson sstrange slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
keyring=/usr/share/keyrings/debian-archive-keyring.gpg
network=(-o Acquire::Retries=1 -o Acquire::http::Timeout=25 -o Acquire::https::Timeout=25
         -o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false
         -o APT::Get::AllowUnauthenticated=false -o APT::Update::Error-Mode=any)
backup=''
results=()

say() { printf '%s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

check_core() {
    local s p l
    for s in gdm.service postfix@-.service ccsclient.service ssh.service; do
        systemctl is-active --quiet "$s" || die "$s is not active."
    done
    for p in 22 25; do
        l=$(ss -H -ltn "sport = :$p"); [[ -n "$l" ]] || die "TCP $p is not listening."
    done
    ufw status | grep -Fx 'Status: active' >/dev/null || die 'UFW is not active.'
}

smtp_addresses() { ss -H -ltn 'sport = :25' | awk '$1=="LISTEN" {print $4} $2=="LISTEN" {print $5}' | sort -u; }
smtp_master() {
    ss -H -ltnp 'sport = :25' | awk '
        { if (!match($0, /"master",pid=[0-9]+/)) { bad=1; next }
          o=substr($0,RSTART,RLENGTH); sub(/^.*pid=/,"",o); if (pid && o!=pid) bad=1; pid=o }
        END { if (bad || !pid) exit 1; print pid }'
}
smtp_ehlo() {
    timeout 12 bash -c '
        exec 3<>/dev/tcp/127.0.0.1/25 || exit 1
        IFS= read -r -t 8 line <&3 || exit 1
        case "$line" in 220*) ;; *) exit 1 ;; esac
        printf "EHLO localhost\r\n" >&3
        while IFS= read -r -t 8 line <&3; do
            printf "%s\n" "$line"
            case "$line" in 250\ *) break ;; 250-*) ;; *) exit 1 ;; esac
        done
        printf "QUIT\r\n" >&3
    ' | tr -d '\r'
}
atomic_install() { # atomic_install SOURCE TARGET  (keeps TARGET's owner and mode)
    local source="$1" target="$2" temp
    temp=$(mktemp "${target%/*}/.afa-big.XXXXXXXX") || return 1
    cp -a -- "$target" "$temp" && cat -- "$source" > "$temp" && mv -fT -- "$temp" "$target" || { rm -f -- "$temp"; return 1; }
}

# ---------- Step 1: root authorized_keys ----------
step1_do() {
    local f=/root/.ssh/authorized_keys
    if [[ ! -f $f || -L $f ]]; then say 'No root authorized_keys file; nothing to remove.'; return 0; fi
    cp -a -- "$f" "$backup/root-authorized_keys.before"
    cmp -s -- "$f" "$backup/root-authorized_keys.before" || die 'The key backup did not match.'
    rm -- "$f"
    [[ ! -e $f ]] || die 'The file is still present.'
    say 'Removed root authorized_keys (3 keys labelled matt, harrison and kali@kali). SSH root login was already disabled.'
}
step1_undo() {
    local f=/root/.ssh/authorized_keys
    if [[ -f $backup/root-authorized_keys.before && ! -e $f ]]; then
        mkdir -p -m 700 /root/.ssh && cp -a -- "$backup/root-authorized_keys.before" "$f"
    fi
}

# ---------- Step 2: GDM AllowRoot ----------
step2_do() {
    local f=/etc/gdm3/daemon.conf n
    [[ -f $f && ! -L $f ]] || die 'Unexpected GDM daemon.conf.'
    cp -a -- "$f" "$backup/daemon.conf.before"
    n=$(awk '/^\[/ {s=$0} s=="[security]" && /^[[:space:]]*AllowRoot[[:space:]]*=/ {c++} END {print c+0}' "$f")
    [[ $n == 1 ]] || die "Expected one AllowRoot line in [security]; found $n."
    awk '/^\[/ {s=$0} s=="[security]" && /^[[:space:]]*AllowRoot[[:space:]]*=/ {print "AllowRoot=false"; next} {print}' \
        "$backup/daemon.conf.before" > "$backup/daemon.conf.staged"
    diff <(grep -v '^[[:space:]]*AllowRoot' "$backup/daemon.conf.before") \
         <(grep -v '^[[:space:]]*AllowRoot' "$backup/daemon.conf.staged") >/dev/null || die 'Staged GDM file changed more than AllowRoot.'
    cmp -s "$f" "$backup/daemon.conf.before" || die 'daemon.conf changed during staging.'
    atomic_install "$backup/daemon.conf.staged" "$f" || die 'Could not install the new GDM file.'
    awk '/^\[/ {s=$0} s=="[security]" && /^[[:space:]]*AllowRoot=false[[:space:]]*$/ {ok++} END {exit !(ok==1)}' "$f" || die 'AllowRoot=false failed verification.'
    awk '/^[[:space:]]*AutomaticLoginEnable[[:space:]]*=[[:space:]]*true/ {a++} /^[[:space:]]*AutomaticLogin[[:space:]]*=[[:space:]]*pparker/ {b++} END {exit !(a==1 && b==1)}' "$f" ||
        die 'The primary automatic login was changed.'
    say 'GDM AllowRoot=false. pparker automatic login is unchanged. GDM was not restarted.'
}
step2_undo() {
    local f=/etc/gdm3/daemon.conf
    if [[ -f $backup/daemon.conf.staged ]] && cmp -s "$f" "$backup/daemon.conf.staged"; then
        atomic_install "$backup/daemon.conf.before" "$f"
    fi
}

# ---------- Step 3: ManaPlus ----------
step3_do() {
    local pkg=manaplus ver=2.1.3.17-5 state plan archive
    state=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$pkg" 2>/dev/null) || state=absent
    [[ $state == "installed $ver" ]] || die "Unexpected ManaPlus state: $state"
    if ps -eo comm= | grep -Eix '[[:space:]]*manaplus[[:space:]]*' >/dev/null; then die 'ManaPlus is running.'; fi
    mkdir -p "$backup/manaplus"
    if ! ( cd "$backup/manaplus" && timeout 120 apt-get "${network[@]}" download "$pkg=$ver" ) >> "$backup/manaplus.log" 2>&1; then
        [[ -r $keyring ]] || die 'Debian archive keyring is missing.'
        mkdir -p "$backup/snap/partial"
        printf 'deb [signed-by=%s] https://snapshot.debian.org/archive/debian/20230611/ bookworm main\n' "$keyring" > "$backup/snap.list"
        local snap=(-o "Dir::Etc::sourcelist=$backup/snap.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$backup/snap"
                    -o "Dir::Cache::pkgcache=$backup/snap.pkgcache" -o "Dir::Cache::srcpkgcache=$backup/snap.srcpkgcache"
                    -o Acquire::Check-Valid-Until=false -o Acquire::Languages=none -o APT::Sandbox::User=root)
        timeout 180 apt-get "${network[@]}" "${snap[@]}" update >> "$backup/manaplus.log" 2>&1 || die 'Could not load signed metadata for the rollback copy.'
        ( cd "$backup/manaplus" && timeout 120 apt-get "${network[@]}" "${snap[@]}" download "$pkg=$ver" ) >> "$backup/manaplus.log" 2>&1 ||
            die 'Could not save the rollback package; nothing was removed.'
    fi
    archive=("$backup/manaplus/${pkg}_"*.deb)
    [[ ${#archive[@]} == 1 && -s ${archive[0]} && "$(dpkg-deb -f "${archive[0]}" Version)" == "$ver" ]] || die 'Rollback package did not validate.'
    plan=$(apt-get -s -o Debug::NoLocking=1 remove "$pkg" 2>/dev/null) || die 'Removal simulation failed.'
    awk -v p="$pkg" '/^(Inst|Purg|Conf) / {bad=1} /^Remv / {if ($2==p) r++; else bad=1} END {exit !(r==1 && !bad)}' <<< "$plan" ||
        die 'The removal plan includes other packages.'
    dpkg --remove -- "$pkg" >> "$backup/manaplus.log" 2>&1 || die 'dpkg could not remove ManaPlus.'
    state=$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) || state=absent
    case $state in absent|not-installed|config-files) ;; *) die 'ManaPlus is still installed.';; esac
    [[ -z "$(dpkg --audit)" ]] || die 'The package database needs review.'
    say 'Removed ManaPlus (rollback package saved).'
}
step3_undo() {
    local archive=("$backup/manaplus/manaplus_"*.deb) state
    state=$(dpkg-query -W -f='${db:Status-Status}' manaplus 2>/dev/null) || state=absent
    if [[ $state != installed && -s ${archive[0]:-/nonexistent} ]]; then dpkg -i -- "${archive[0]}"; fi
}

# ---------- Step 4: Postfix ----------
step4_do() {
    local cfg=/etc/postfix/main.cf key cert tls=false before_master before_listen settings=() ehlo i
    local watch=(mynetworks smtpd_relay_restrictions disable_vrfy_command inet_interfaces mydestination)
    [[ -f $cfg && ! -L $cfg ]] || die 'Unexpected Postfix main.cf.'
    before_master=$(smtp_master) || die 'Could not identify the Postfix master process.'
    before_listen=$(smtp_addresses)
    smtp_ehlo > /dev/null || die 'SMTP did not answer before the change.'
    cp -a -- "$cfg" "$backup/main.cf.before"
    postconf -h "${watch[@]}" > "$backup/postfix-policy.before"
    cert=$(postconf -hx smtpd_tls_cert_file); key=$(postconf -hx smtpd_tls_key_file)
    if [[ $cert == /* && $key == /* ]] && runuser -u postfix -- test -r "$cert" 2>/dev/null && runuser -u postfix -- test -r "$key" 2>/dev/null; then
        tls=true
    else
        say 'The postfix user cannot read the TLS key; the TLS settings are skipped.'
    fi
    settings=(smtpd_helo_required=yes)
    if [[ $tls == true ]]; then settings+=(smtpd_tls_security_level=may smtpd_tls_auth_only=yes smtp_tls_security_level=may); fi
    cp -a /etc/postfix "$backup/staged-etc"
    postconf -c "$backup/staged-etc" -e "${settings[@]}" >> "$backup/postfix.log" 2>&1 || die 'Could not stage the Postfix settings.'
    cmp -s "$cfg" "$backup/main.cf.before" || die 'main.cf changed during staging.'
    atomic_install "$backup/staged-etc/main.cf" "$cfg" || die 'Could not install the staged main.cf.'
    postfix check >> "$backup/postfix.log" 2>&1 || die 'postfix check failed.'
    for i in "${settings[@]}"; do
        [[ "$(postconf -h "${i%%=*}")" == "${i#*=}" ]] || die "Setting ${i%%=*} did not take effect."
    done
    postconf -h "${watch[@]}" | cmp -s - "$backup/postfix-policy.before" || die 'A protected relay setting changed.'
    systemctl reload postfix@-.service >> "$backup/postfix.log" 2>&1 || die 'Postfix reload failed.'
    sleep 3
    [[ "$(smtp_master)" == "$before_master" && "$(smtp_addresses)" == "$before_listen" ]] || die 'The SMTP master or listener changed.'
    ehlo=$(smtp_ehlo) || die 'SMTP did not answer after the reload.'
    if [[ $tls == true ]]; then
        grep -Eix '250[- ]STARTTLS' >/dev/null <<< "$ehlo" || die 'STARTTLS is not offered after the change.'
    fi
    say "Postfix: HELO required$([[ $tls == true ]] && printf ', STARTTLS offered, authentication only over TLS'). Relay settings and the same listener preserved."
}
step4_undo() {
    local cfg=/etc/postfix/main.cf
    if [[ -f $backup/main.cf.before ]] && ! cmp -s "$cfg" "$backup/main.cf.before"; then
        atomic_install "$backup/main.cf.before" "$cfg" || return 1
    fi
    postfix check && systemctl reload postfix@-.service
}

# ---------- Step 5: adm and lpadmin groups ----------
step5_do() {
    local u g expected actual
    cp -a /etc/group "$backup/group.before"; cp -a /etc/gshadow "$backup/gshadow.before"
    : > "$backup/removed-memberships"
    for u in slang elensherr; do
        getent passwd "$u" >/dev/null || die "Authorized account missing: $u"
        for g in adm lpadmin; do
            if [[ " $(id -nG "$u") " == *" $g "* ]]; then
                [[ "$(id -gn "$u")" != "$g" ]] || die "$g is the primary group of $u."
                gpasswd -d "$u" "$g" >> "$backup/gpasswd.log" 2>&1 || die "Could not remove $u from $g."
                printf '%s %s\n' "$u" "$g" >> "$backup/removed-memberships"
            fi
        done
    done
    for u in slang elensherr; do
        for g in adm lpadmin; do
            if [[ " $(id -nG "$u") " == *" $g "* ]]; then die "$u is still in $g."; fi
        done
    done
    expected=$(printf '%s\n' "${admins[@]}" | sort | paste -sd, -)
    actual=$(getent group sudo | awk -F: '{print $4}' | tr ',' '\n' | sort | paste -sd, -)
    [[ $expected == "$actual" ]] || die 'The sudo group no longer matches the seven authorized administrators.'
    for u in "${users[@]}"; do getent passwd "$u" >/dev/null || die "Authorized account missing: $u"; done
    say 'slang and elensherr are no longer in adm or lpadmin. The seven administrators keep sudo.'
}
step5_undo() {
    local u g
    if [[ -r $backup/removed-memberships ]]; then
        while read -r u g; do gpasswd -a "$u" "$g"; done < "$backup/removed-memberships"
    fi
}

# ---------- Step 6: LOG_UNKFAIL_ENAB ----------
step6_do() {
    local f=/etc/login.defs
    [[ -f $f && ! -L $f ]] || die 'Unexpected login.defs.'
    cp -a -- "$f" "$backup/login.defs.before"
    awk '$1=="LOG_UNKFAIL_ENAB" && !d {print "LOG_UNKFAIL_ENAB\tyes"; d=1; next} {print} END {if (!d) print "LOG_UNKFAIL_ENAB\tyes"}' \
        "$backup/login.defs.before" > "$backup/login.defs.staged"
    diff <(awk '$1!="LOG_UNKFAIL_ENAB"' "$backup/login.defs.before") <(awk '$1!="LOG_UNKFAIL_ENAB"' "$backup/login.defs.staged") >/dev/null ||
        die 'The staged file changed more than one setting.'
    cmp -s "$f" "$backup/login.defs.before" || die 'login.defs changed during staging.'
    atomic_install "$backup/login.defs.staged" "$f" || die 'Could not install login.defs.'
    awk '$1=="LOG_UNKFAIL_ENAB" {c++; if ($2=="yes") y++} END {exit !(c==1 && y==1)}' "$f" || die 'LOG_UNKFAIL_ENAB did not verify.'
    say 'LOG_UNKFAIL_ENAB is yes.'
}
step6_undo() {
    local f=/etc/login.defs
    if [[ -f $backup/login.defs.staged ]] && cmp -s "$f" "$backup/login.defs.staged"; then atomic_install "$backup/login.defs.before" "$f"; fi
}

# ---------- Step 7: cups-browsed and avahi ----------
step7_units=(avahi-daemon.socket avahi-daemon.service cups-browsed.service)
step7_do() {
    local u present=() l
    : > "$backup/unit-states"
    for u in "${step7_units[@]}"; do
        if systemctl cat "$u" >/dev/null 2>&1; then
            present+=("$u")
            printf '%s %s %s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null || true)" "$(systemctl is-active "$u" 2>/dev/null || true)" >> "$backup/unit-states"
        fi
    done
    for u in "${present[@]}"; do
        systemctl disable --now "$u" >> "$backup/units.log" 2>&1 || die "Could not disable $u."
    done
    for u in "${present[@]}"; do
        if systemctl is-active --quiet "$u"; then die "$u is still active."; fi
        if [[ "$(systemctl is-enabled "$u" 2>/dev/null || true)" == enabled ]]; then die "$u is still enabled."; fi
    done
    l=$(ss -H -ulnp | grep -E '"(avahi-daemon|cups-browsed)"' || true)
    [[ -z $l ]] || die 'An avahi or cups-browsed listener remains.'
    say "Stopped and disabled: ${present[*]:-none}. The local print service is unchanged."
}
step7_undo() {
    local u en ac
    if [[ -r $backup/unit-states ]]; then
        while read -r u en ac; do
            if [[ $en == enabled ]]; then systemctl enable "$u"; fi
            if [[ $ac == active ]]; then systemctl start "$u"; fi
        done < "$backup/unit-states"
    fi
}

run_step() {
    local n="$1" title="$2" rc rc2
    printf '\n===== STEP %s: %s =====\n' "$n" "$title"
    ( set -e; "step${n}_do" ); rc=$?
    if (( rc == 0 )); then ( set -e; check_core ); rc2=$?; else rc2=$rc; fi
    if (( rc == 0 && rc2 == 0 )); then
        results+=("Step $n: applied")
    else
        say "Step $n failed (change status $rc, service check status $rc2). Rolling back only this change."
        ( set +e; "step${n}_undo" )
        if ( set -e; check_core ); then results+=("Step $n: FAILED and rolled back"); else results+=("Step $n: FAILED, rollback needs review"); fi
    fi
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || die 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || die 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || die 'Debian 12 is required.'
( set -e; check_core ) || die 'A required service is not healthy; nothing was changed.'
[[ -z "$(dpkg --audit)" ]] || die 'The package database needs review; nothing was changed.'
backup=$(mktemp -d /root/afa-state-bigbatch.XXXXXXXX)
printf 'Private backup directory: %s\n' "$backup"

run_step 1 'Remove root authorized_keys'
run_step 2 'GDM AllowRoot=false'
run_step 3 'Remove the ManaPlus game client'
run_step 4 'Postfix HELO and TLS settings'
run_step 5 'Remove slang and elensherr from adm and lpadmin'
run_step 6 'LOG_UNKFAIL_ENAB yes'
run_step 7 'Disable cups-browsed and avahi'

printf '\n===== SUMMARY =====\n'
printf '%s\n' "${results[@]}"
failed=0
for r in "${results[@]}"; do [[ $r == *FAILED* ]] && failed=1; done
printf 'Private backups for every step: %s\n' "$backup"
exit "$failed"
