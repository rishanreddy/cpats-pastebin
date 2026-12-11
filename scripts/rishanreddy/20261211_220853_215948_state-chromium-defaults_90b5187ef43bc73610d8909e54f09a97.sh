#!/usr/bin/env bash
# Approved: Chromium handles HTTP, HTTPS and HTML system-wide and for all
# authorized users. Preserve unrelated MIME entries and browser profiles.
set -Eeuo pipefail
export LC_ALL=C
umask 077

users=(pparker tstark ppotts hhogan nfury cxavier rrichards bbanner swilson sstrange
       slang cdanvers elensherr ssummers hmccoy kwagner rlebeau sstorm jstorm clang)
mimes=(x-scheme-handler/http x-scheme-handler/https text/html)
launcher=/usr/bin/chromium
changed_paths=()
changed_owners=()
changed_records=()
serial=0
backup=''
alt_changed=false
alt_mode=''
alt_value=''

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
as_owner() {
    local owner="$1"
    shift
    if [[ "$owner" == root ]]; then "$@"; else runuser -u "$owner" -- "$@"; fi
}

write_config() {
    # For per-user files, all writes happen as that user.
    as_owner "$1" bash -c '
        set -euo pipefail
        target=$1
        mode=$2
        [[ ! -L "$target" ]]
        tmp=$(mktemp "${target%/*}/.afa-mimeapps.XXXXXXXX")
        trap '\''rm -f -- "$tmp"'\'' EXIT
        if [[ -f "$target" ]]; then cp -p -- "$target" "$tmp"; else chmod "$mode" "$tmp"; fi
        cat > "$tmp"
        mv -fT -- "$tmp" "$target"
    ' bash "$2" "$3" < "$4"
}

cleanup() {
    local status=$? index path owner record restored=true
    trap - EXIT
    set +e
    if (( status != 0 )) && [[ -n "$backup" ]]; then
        for index in "${!changed_paths[@]}"; do
            path="${changed_paths[index]}"
            owner="${changed_owners[index]}"
            record="${changed_records[index]}"
            if ! cmp -s "$path" "$record.staged"; then
                restored=false
            elif [[ -f "$record.before" ]]; then
                write_config "$owner" "$path" 644 "$record.before" || restored=false
            else
                as_owner "$owner" rm -f -- "$path" || restored=false
            fi
        done
        if [[ "$alt_changed" == true ]]; then
            if [[ "$alt_mode" == auto ]]; then
                update-alternatives --auto x-www-browser > "$backup/alternative-rollback.log" 2>&1 || restored=false
            else
                update-alternatives --set x-www-browser "$alt_value" > "$backup/alternative-rollback.log" 2>&1 || restored=false
            fi
        fi
        if [[ "$restored" == false ]]; then printf 'Browser-default rollback needs review.\n' >&2; fi
        printf 'Private backup: %s\n' "$backup" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

set_defaults() {
    local owner="$1" path="$2" source=/dev/null mode=600 record
    serial=$((serial + 1))
    record="$backup/$serial"
    if [[ "$owner" == root ]]; then mode=644; fi
    if [[ -e "$path" || -L "$path" ]]; then
        [[ -f "$path" && ! -L "$path" && "$(stat -c '%U' -- "$path")" == "$owner" ]] ||
            fail "Unexpected MIME configuration ownership or path: $path"
        cp -a -- "$path" "$record.before"
        source="$record.before"
    fi
    awk '
        BEGIN { key["x-scheme-handler/http"]=key["x-scheme-handler/https"]=key["text/html"]=1 }
        function defaults() {
            print "x-scheme-handler/http=chromium.desktop;"
            print "x-scheme-handler/https=chromium.desktop;"
            print "text/html=chromium.desktop;"
        }
        /^[[:space:]]*\[/ {
            section=$0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", section)
            print
            if (section=="[Default Applications]" && !printed++) defaults()
            next
        }
        {
            split($0, fields, "="); name=fields[1]
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
            if (name in key && section=="[Default Applications]") next
            if (name in key && section=="[Removed Associations]") {
                n=split(fields[2], apps, ";"); remaining=""; remove=0
                for (i=1;i<=n;i++) {
                    app=apps[i]; gsub(/^[[:space:]]+|[[:space:]]+$/, "", app)
                    if (app=="chromium.desktop") remove=1
                    else if (app!="") remaining=remaining app ";"
                }
                if (remove) { if (remaining!="") print name "=" remaining; next }
            }
            print
        }
        END { if (!printed) { if (NR) print ""; print "[Default Applications]"; defaults() } }
    ' "$source" > "$record.staged"
    if cmp -s "$source" "$record.staged"; then return; fi
    if [[ "$source" == /dev/null ]]; then
        [[ ! -e "$path" && ! -L "$path" ]] || fail "MIME configuration appeared during staging: $path"
    else
        cmp -s "$source" "$path" || fail "MIME configuration changed during staging: $path"
    fi
    printf '%s\t%s\t%s\n' "${record##*/}" "$owner" "$path" >> "$backup/files.tsv"
    write_config "$owner" "$path" "$mode" "$record.staged" || fail "Could not set MIME defaults: $path"
    changed_paths+=("$path")
    changed_owners+=("$owner")
    changed_records+=("$record")
}

defaults_match() {
    local owner="$1" home="$2" mime answer
    for mime in "${mimes[@]}"; do
        answer=$(as_owner "$owner" timeout 5 env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C \
            "HOME=$home" "XDG_CONFIG_HOME=$home/.config" "XDG_DATA_HOME=$home/.local/share" \
            XDG_CURRENT_DESKTOP=GNOME gio mime "$mime" 2>/dev/null) || return 1
        awk '/^Default application for / && $NF=="chromium.desktop" { found=1 } END { exit !found }' \
            <<< "$answer" || return 1
    done
}

printf '===== PREFLIGHT =====\n'
(( EUID == 0 )) || fail 'Run through the root runner.'
grep -qx 'ID=debian' /etc/os-release || fail 'Debian is required.'
grep -Eq '^VERSION_ID="?12"?$' /etc/os-release || fail 'Debian 12 is required.'
[[ -x "$launcher" && -f /usr/share/applications/chromium.desktop ]] || fail 'Chromium desktop launcher is missing.'
alt=$(update-alternatives --query x-www-browser)
grep -Fx "Alternative: $launcher" >/dev/null <<< "$alt" || fail 'Chromium is not registered as a system browser alternative.'
alt_mode=$(awk '$1=="Status:" {print $2}' <<< "$alt")
alt_value=$(awk '$1=="Value:" {print $2}' <<< "$alt")
[[ "$alt_mode" == auto || "$alt_mode" == manual ]] || fail 'Unexpected system browser alternative mode.'
[[ "$alt_value" == /usr/bin/* ]] || fail 'Unexpected initial system browser alternative.'
for name in "${users[@]}"; do
    home="/home/$name"
    getent passwd "$name" | awk -F: -v home="$home" '$6==home {found=1} END {exit !found}' ||
        fail "Account home differs from the approved inventory: $name"
    [[ -d "$home" && ! -L "$home" ]] || fail "Unexpected home directory path: $name"
done

printf '\n===== SYSTEM-WIDE DEFAULTS =====\n'
backup=$(mktemp -d /root/afa-state-browser.XXXXXXXX)
printf '%s\n' "$alt" > "$backup/x-www-browser.before"
printf 'Private backup: %s\n' "$backup"
if [[ "$alt_value" != "$launcher" || "$alt_mode" != manual ]]; then
    alt_changed=true
    update-alternatives --set x-www-browser "$launcher" > "$backup/alternative.log" 2>&1 ||
        fail 'Could not set the Chromium browser alternative.'
fi
set_defaults root /etc/xdg/mimeapps.list
if ! defaults_match root /nonexistent; then
    set_defaults root /etc/xdg/gnome-mimeapps.list
    defaults_match root /nonexistent || fail 'GNOME does not see the configured system-wide MIME defaults.'
fi

printf '\n===== CHECK USER DEFAULTS AND CORRECT OVERRIDES IF NEEDED =====\n'
corrected=0
for name in "${users[@]}"; do
    home="/home/$name"
    if defaults_match "$name" "$home"; then continue; fi
    dir="$home/.config"
    if [[ ! -e "$dir" && ! -L "$dir" ]]; then
        as_owner "$name" mkdir -m 700 -- "$dir"
    fi
    [[ -d "$dir" && ! -L "$dir" && "$(stat -c '%U' -- "$dir")" == "$name" ]] ||
        fail "Unexpected user configuration directory: $name"
    set_defaults "$name" "$dir/mimeapps.list"
    if ! defaults_match "$name" "$home" && [[ -f "$dir/gnome-mimeapps.list" ]]; then
        set_defaults "$name" "$dir/gnome-mimeapps.list"
    fi
    defaults_match "$name" "$home" || fail "Could not confirm the Chromium defaults for $name."
    corrected=$((corrected + 1))
done
[[ "$(update-alternatives --query x-www-browser | awk '$1=="Value:" {print $2}')" == "$launcher" ]] ||
    fail 'The system browser alternative differs from Chromium.'
printf 'Chromium handles HTTP, HTTPS and HTML for all 20 authorized accounts. User-specific overrides corrected: %d.\n' "$corrected"
printf 'Undo: the previous alternative and backed-up MIME files (with their original paths) are in %s.\n' "$backup"
