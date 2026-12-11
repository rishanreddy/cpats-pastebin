#!/usr/bin/env bash
# Read-only: identify SMTP overrides and potential directly connected mail LANs.
# Print counts and policy names; do not publish IP addresses or mail log contents.
set -eu
export LC_ALL=C

printf '===== SMTP SERVICE POLICY =====\n'
if postconf -M smtp/inet >/dev/null 2>&1; then
    printf 'Standard Postfix smtp/inet service is configured.\n'
else
    printf 'No standard smtp/inet service definition found.\n'
fi
postconf -P | awk -F' = ' '
    $1 ~ /^smtp\/inet\/(mynetworks|mynetworks_style|smtpd_(client|recipient|relay)_restrictions|smtpd_relay_before_recipient_restrictions|disable_vrfy_command)$/ {
        print "SMTP-specific override:", $1
        found=1
    }
    END { if (!found) print "No SMTP-specific override of the inspected policy settings." }
'
postconf -n | awk '
    $1 ~ /^(mynetworks|mynetworks_style|relay_domains|smtpd_relay_restrictions|smtpd_recipient_restrictions|disable_vrfy_command)$/ {
        print "Explicit Postfix parameter:", $1
    }
'

printf '\n===== DIRECTLY CONNECTED NETWORKS =====\n'
ip -o -4 route show table main scope link | awk '
    $1 ~ /^[0-9.]+\/[0-9]+$/ && / proto kernel / {
        split($1, net, "/"); split(net[1], octet, ".")
        prefix=net[2]+0
        if ((octet[1]==10 && prefix>=8) ||
            (octet[1]==172 && octet[2]>=16 && octet[2]<=31 && prefix>=12) ||
            (octet[1]==192 && octet[2]==168 && prefix>=16)) {
            private_count++
            printf "Directly connected private IPv4 network; prefix length /%d.\n", prefix
        } else {
            other_count++
        }
    }
    END { printf "IPv4 networks: private=%d, other=%d.\n", private_count+0, other_count+0 }
'
ip -o -6 route show table main | awk '
    $1 ~ /\// && / proto kernel / {
        if (tolower($1) ~ /^f[cd][0-9a-f][0-9a-f]:/) ula++
        else if (tolower($1) !~ /^fe80:/) other++
    }
    END { printf "IPv6 networks: unique local=%d, other non-link-local=%d.\n", ula+0, other+0 }
'

printf '\n===== SSH PORTS TO PRESERVE IF UFW IS ENABLED =====\n'
ss -H -ltnp | awk '/"sshd"/ && $4 ~ /:[0-9]+$/ { port=$4; sub(/^.*:/,"",port); if (!seen[port]++) print "SSH TCP port:",port }'
