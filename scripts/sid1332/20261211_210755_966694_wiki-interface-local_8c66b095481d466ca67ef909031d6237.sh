#!/usr/bin/env bash
# Read-only search. Display engineering evidence only on the VM console.
set -u
export LC_ALL=C
if ! { exec 3>/dev/tty; } 2>/dev/null; then
    echo 'A local interactive VM terminal is required.'
    exit 2
fi
matches=0
files=0
scan() {
    awk '
    {gsub(/<[^>]*>/," "); gsub(/&nbsp;/," "); gsub(/[[:space:]]+/," "); text=text " " $0}
    END {
      lower=tolower(text)
      while(match(lower,/bus[ -]+voltage|load[ -]+profiles?/)) {
        pos=RSTART; start=pos>145?pos-145:1
        s=substr(text,start,pos-start+160)
        if(tolower(s) ~ /bus[ -]+voltage/ && tolower(s) ~ /load[ -]+profiles?/ && tolower(s) !~ /password|token|secret|private key|forensics question|what interface/) {
          gsub(/[[:cntrl:]]/," ",s); print s; exit
        }
        skip=pos+RLENGTH; text=substr(text,skip); lower=substr(lower,skip)
      }
    }'
}
roots=()
for dir in /var/www /srv /opt /home; do [[ ! -d $dir ]] || roots+=("$dir"); done
while IFS= read -r -d '' f; do
    case "${f,,}" in *forensic*|*readme*|*/.ssh/*|*/.config/*|*/.cache/*|*/node_modules/*) continue ;; esac
    ((files++))
    case "${f,,}" in
       *.pdf) command -v pdftotext >/dev/null || continue
          snippet=$(pdftotext "$f" - 2>/dev/null | head -c 2000000 | scan) ;;
       *.docx) command -v unzip >/dev/null || continue
          snippet=$(unzip -p "$f" word/document.xml 2>/dev/null | head -c 2000000 | scan) ;;
       *) snippet=$(scan < "$f" 2>/dev/null) ;;
    esac
    if [[ -n $snippet ]]; then printf '\nDocument match (%q): %s\n' "$f" "$snippet" >&3; ((matches++)); fi
    (( matches < 6 )) || break
done < <(find "${roots[@]}" -xdev -type f -size -2M \( -iname '*.html' -o -iname '*.htm' -o -iname '*.md' -o -iname '*.txt' -o -iname '*.pdf' -o -iname '*.docx' -o -iname '*.wiki' \) -print0 2>/dev/null)
if (( matches == 0 )) && command -v curl >/dev/null; then
    # Read only from this VM's Apache vhost. Follow ordinary local page links.
    base=http://wiki.arcfoundry.local
    queue=(/)
    declare -A visited=( [/]=1 )
    for ((i=0; i<${#queue[@]} && i<100; i++)); do
        page=${queue[i]}
        html=$(curl --noproxy '*' --resolve wiki.arcfoundry.local:80:127.0.0.1 -fsS --max-time 3 "$base$page" 2>/dev/null | head -c 1000000)
        [[ -n $html ]] || continue
        snippet=$(printf '%s' "$html" | scan)
        if [[ -n $snippet ]]; then printf '\nWiki match (%q): %s\n' "$page" "$snippet" >&3; ((matches++)); break; fi
        while IFS= read -r link; do
            link=${link#*=}; link=${link:1:-1}; link=${link#"$base"}; link=${link%%#*}
            [[ -n $link && $link != //* && $link != *:* && $link != *'..'* ]] || continue
            [[ $link == /* ]] || link="${page%/*}/$link"
            [[ $link =~ ^/[a-zA-Z0-9_./%?=-]+$ && -z ${visited[$link]+x} ]] || continue
            case "${link,,}" in *logout*|*login*|*action=*|*delete*|*edit*|*admin*|*.zip|*.pdf|*.docx) continue ;; esac
            visited[$link]=1; queue+=("$link")
            (( ${#queue[@]} < 100 )) || break
        done < <(printf '%s' "$html" | grep -Eio 'href="[^"]+"' | head -n 200)
    done
fi
printf 'Candidate files found: %s; matches: %s\n' "$files" "$matches" >&3
echo 'Search complete. Read the results in the VM terminal.'
