#!/usr/bin/env bash
# Read-only Apache directory context audit. No document content is printed.
set -uo pipefail
export LC_ALL=C
(( EUID == 0 )) || exit 2
includes=$(apache2ctl -t -D DUMP_INCLUDES 2>/dev/null) || exit 2
mapfile -t files < <(awk '$NF ~ /^\/etc\/apache2\/[a-zA-Z0-9._\/-]+$/ && !seen[$NF]++ {print $NF}' <<<"$includes")
(( ${#files[@]} )) || exit 2
awk '
    /^[[:space:]]*#/ {next}
    tolower($1)=="<directory" {context=$0}
    tolower($1)=="</directory>" {context=""}
    tolower($1)=="options" {
        for(i=2;i<=NF;i++) if(tolower($i)~/^(\+?indexes|\+?all)$/) {
            printf "Directory listing rule at %s:%d\n",FILENAME,FNR
            if (context ~ /^[[:space:]]*<Directory[[:space:]]+"?\/var\/www\/?"?>[[:space:]]*$/)
                print "Context: standard /var/www directory"
            else print "Context: another directory or global scope; inspect locally"
            # Print only recognized Apache option tokens.
            printf "Options:"
            for(j=2;j<=NF;j++) if($j~/^[+-]?(Indexes|FollowSymLinks|SymLinksIfOwnerMatch|Includes|IncludesNOEXEC|ExecCGI|MultiViews|All|None)$/) printf " %s",$j
            print ""
        }
    }
' "${files[@]}"
for location in / /docs/ /documents/ /uploads/ /files/; do
    result=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 \
        --max-time 5 -sS -w '\n%{http_code}' "http://wiki.arcfoundry.local$location" 2>/dev/null) || continue
    code=${result##*$'\n'}
    body=${result%$'\n'*}
    [[ $code =~ ^[0-9]{3}$ ]] || continue
    listing=no
    if grep -Eiq '<title>Index of |<h1>Index of ' <<<"$body"; then listing=yes; fi
    printf 'Wiki path %s HTTP %s; auto-generated directory listing: %s\n' "$location" "$code" "$listing"
done
