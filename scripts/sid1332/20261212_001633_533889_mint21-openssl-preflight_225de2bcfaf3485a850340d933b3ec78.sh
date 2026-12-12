#!/usr/bin/env bash
# READ ONLY: OpenSSL exact package plan and recovery URL metadata; no package files downloaded.
set -uo pipefail
export LC_ALL=C
echo '=== Current package versions and candidates ==='
for pkg in openssl libssl3 libssl-dev; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null) == installed ]] || continue
    dpkg-query -W -f='${binary:Package} ${Version} ${Architecture}\n' "$pkg"
    apt-cache -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= policy "$pkg" | awk '/Installed:|Candidate:/ || /https:\/\/security.ubuntu.com\/ubuntu.*jammy-security/'
done
echo '=== Exact two-package simulation ==='
plan=$(apt-get -s -o Debug::NoLocking=1 --only-upgrade --no-remove install openssl=3.0.2-0ubuntu1.31 libssl3=3.0.2-0ubuntu1.31 2>&1)
rc=$?
printf 'Simulation exit: %s\n' "$rc"
awk '/^(Inst|Conf|Remv|Purg) /{print}' <<<"$plan"
echo '=== Official historical recovery artifact availability ==='
base=https://launchpad.net/~ubuntu-security/+archive/ubuntu/ppa/+build/24138256/+files
for pkg in openssl libssl3; do
    code=$(curl -I -L -s --max-time 20 -o /dev/null -w '%{http_code}' "$base/${pkg}_3.0.2-0ubuntu1.6_amd64.deb")
    printf '%s exact recovery archive HTTP %s\n' "$pkg" "$code"
done
echo '=== Baseline services and TLS connectivity ==='
apache2ctl configtest >/dev/null 2>&1 && echo 'Apache config validates.'
for path in / /docs/; do curl --noproxy '*' -s -o /dev/null --max-time 10 -w "Wiki $path HTTP %{http_code}\n" "http://wiki.arcfoundry.local$path"; done
curl -s -o /dev/null --max-time 20 -w 'GitHub HTTPS HTTP %{http_code}\n' https://raw.githubusercontent.com/rishanreddy/cpats-pastebin/main/runner.sh
printf 'Root filesystem free KiB: '
df -Pk / | awk 'NR==2{print $4}'
echo 'No source, package, or service changed.'
