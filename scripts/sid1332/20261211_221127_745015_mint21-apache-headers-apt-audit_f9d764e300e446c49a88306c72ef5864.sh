#!/usr/bin/env bash
# Arc Foundry Mint 21. Limit Apache version disclosure and audit cached Ubuntu suites.
set -uo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
review() { printf 'REVIEW  %s\n' "$*"; return 1; }
(( EUID == 0 )) && grep -Exq 'ID="?linuxmint"?' /etc/os-release &&
    grep -Exq 'VERSION_ID="?21([.][0-9]+)?"?' /etc/os-release ||
    { review 'Expected root on Mint 21.x.'; exit 2; }
exec 9>/run/mint21-checklist-batch.lock
flock -n 9 || exit 2

wiki_headers() {
    curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        -sS -D - -o /dev/null --max-time 5 http://wiki.arcfoundry.local/ 2>/dev/null | tr -d '\r'
}
http_ok() { awk '$1~/^HTTP\// {code=$2} END{exit code!=200}' <<<"$1"; }
version_hidden() {
    awk 'tolower($1)=="server:" {seen++; if($2!="Apache" || NF!=2) bad=1} END{exit(seen!=1 || bad)}' <<<"$1"
}
harden_apache() {
    local name=zz-mint21-information-disclosure hdr backup available enabled retry
    available=/etc/apache2/conf-available/$name.conf
    enabled=/etc/apache2/conf-enabled/$name.conf
    systemctl is-active --quiet apache2.service && apache2ctl configtest >/dev/null 2>&1 ||
        { review 'Apache preflight failed.'; return 1; }
    hdr=$(wiki_headers) && http_ok "$hdr" ||
        { review 'Expected HTTP 200 from the wiki before making changes.'; return 1; }
    if [[ -f $available && -L $enabled ]] && version_hidden "$hdr" &&
        cmp -s "$available" <(printf 'ServerTokens Prod\nServerSignature Off\n'); then
        echo 'OK      Apache disclosure settings already in place. Wiki returns HTTP 200.'
        return 0
    fi
    [[ ! -e $available && ! -L $available && ! -e $enabled && ! -L $enabled ]] ||
        { review 'An existing managed disclosure file needs review.'; return 1; }
    backup=$(mktemp -d /root/mint21-apache.XXXXXXXX) || return 1
    printf 'ServerTokens Prod\nServerSignature Off\n' >"$backup/disclosure.conf"
    printf 'Private validation log directory: %s\n' "$backup"
    install -m 0644 "$backup/disclosure.conf" "$available" ||
        { review 'Could not create Apache disclosure config.'; return 1; }
    if a2enconf "$name" >"$backup/apache.log" 2>&1 &&
        apache2ctl configtest >>"$backup/apache.log" 2>&1 &&
        systemctl reload apache2.service >>"$backup/apache.log" 2>&1; then
        for retry in 1 2 3; do
            if hdr=$(wiki_headers) && http_ok "$hdr" && version_hidden "$hdr"; then
                echo 'OK      Apache reloaded with a version-free Server header. Wiki returns HTTP 200.'
                configs=(/etc/apache2/sites-enabled/*.conf)
                if (( ${#configs[@]} )) &&
                    grep -Eiq '^[[:blank:]]*ServerSignature[[:blank:]]+(On|EMail)([[:space:]]|$)' "${configs[@]}"; then
                    echo 'REVIEW  An enabled site explicitly overrides the global generated-page signature setting.'
                else echo 'OK      Global generated-page signatures are disabled.'; fi
                return 0
            fi
            sleep 1
        done
    fi
    if [[ -L $enabled ]]; then
        a2disconf "$name" >>"$backup/apache.log" 2>&1 ||
            { review 'Rollback needs local attention. See Apache validation log.'; return 1; }
    fi
    cmp -s "$available" "$backup/disclosure.conf" && rm -- "$available" &&
        apache2ctl configtest >>"$backup/apache.log" 2>&1 &&
        systemctl reload apache2.service >>"$backup/apache.log" 2>&1 &&
        hdr=$(wiki_headers) && http_ok "$hdr" ||
        { review 'Could not verify rollback. See Apache validation log.'; return 1; }
    review 'Apache disclosure change failed verification. Prior configuration restored.'
}

audit_apt() {
    local policy suite
    policy=$(apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy 2>/dev/null) ||
        { review 'APT policy unavailable.'; return 1; }
    echo 'Cached official Ubuntu suites:'
    for suite in jammy jammy-updates jammy-security; do
        if awk -v suite="$suite" '
            $1=="release" {
                sub(/^[[:blank:]]*release[[:blank:]]+/, "")
                if ($0 ~ /(^|,)o=Ubuntu(,|$)/ && $0 ~ ("(^|,)a=" suite "(,|$)")) found=1
            }
            END{exit !found}
        ' <<<"$policy"; then printf '%s: present\n' "$suite"; else printf '%s: absent\n' "$suite"; fi
    done
    if apt-get -s --no-remove upgrade 2>/dev/null |
        awk '/^Inst / {n++} END {printf "Packages scheduled by simulated APT upgrade: %d\n", n}'; then
        return 0
    fi
    review 'Could not simulate an APT upgrade.'
}
failed=0
harden_apache || failed=1
audit_apt || failed=1
exit "$failed"
