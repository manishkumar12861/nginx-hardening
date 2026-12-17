#!/usr/bin/env bash
# Automated security checks for the hardened Nginx setup.
#
# Usage: [sudo] ./tests/security-check.sh [HOST]
#   HOST  IPv4 address of the server (default: this machine's first IP)
#
# Two checks need root and are reported as SKIP without it: the custom 5xx
# page (briefly stops service-c) and the blocked.log entry.
# Exit code: 0 if nothing failed, 1 otherwise.

# No "set -e": one failing check must not stop the rest of the run.
set -uo pipefail

HOST=${1:-$(hostname -I | awk '{print $1}')}
if [[ ! $HOST =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
    echo "usage: $0 [IPv4-address]" >&2
    exit 2
fi

NAME=portal.example.com
HTTPS="https://$NAME"
HTTP="http://$NAME"
# Connect to $HOST but send the real name in the Host header and TLS SNI,
# the same as a browser would. No /etc/hosts edits needed.
RESOLVE=(--resolve "$NAME:80:$HOST" --resolve "$NAME:443:$HOST")

if [[ -t 1 ]]; then
    GREEN=$'\e[32m' RED=$'\e[31m' YELLOW=$'\e[33m' BOLD=$'\e[1m' RESET=$'\e[0m'
else
    GREEN='' RED='' YELLOW='' BOLD='' RESET=''
fi

PASSED=0 FAILED=0 SKIPPED=0
pass()    { PASSED=$((PASSED + 1));   printf '%sPASS%s  %s\n' "$GREEN" "$RESET" "$*"; }
fail()    { FAILED=$((FAILED + 1));   printf '%sFAIL%s  %s\n' "$RED" "$RESET" "$*"; }
skip()    { SKIPPED=$((SKIPPED + 1)); printf '%sSKIP%s  %s\n' "$YELLOW" "$RESET" "$*"; }
section() { printf '\n%s== %s ==%s\n' "$BOLD" "$*" "$RESET"; }

# -k: self-signed cert. --path-as-is: send ../ and // exactly as written,
# otherwise curl would clean them up and we'd never test nginx.
req() { curl -sk --path-as-is -m 5 "${RESOLVE[@]}" "$@"; }

# expect_code <expected-status> <url> [extra curl args]
expect_code() {
    local expected=$1 url=$2 code
    shift 2
    code=$(req -o /dev/null -w '%{http_code}' "$@" "$url")
    if [[ $code == "$expected" ]]; then
        pass "[$code] $url"
    else
        fail "[$code, expected $expected] $url"
    fi
}

# expect_dropped <description> <url> [extra curl args]
# 444 means nginx closes the connection without a reply: curl exit code 52.
expect_dropped() {
    local desc=$1 url=$2 rc
    shift 2
    curl -sk -m 5 -o /dev/null "$@" "$url"
    rc=$?
    if (( rc == 52 )); then
        pass "connection closed without reply: $desc"
    else
        fail "expected empty reply (curl exit 52), got curl exit $rc: $desc"
    fi
}

# expect_header <present|absent> <header-name> <headers-text>
expect_header() {
    local want=$1 name=$2 headers=$3 got=absent
    grep -qi "^$name:" <<<"$headers" && got=present
    if [[ $got == "$want" ]]; then
        pass "$name header $got"
    else
        fail "$name header $got, expected $want"
    fi
}

echo "Target: $HOST (as $NAME)"

section "Sensitive files on the frontend must be 404"
for path in /.env /.git/config /.htaccess /.DS_Store /.config.swp \
            /config.bak /db.sql /backup.zip "/index.html~" /settings.old \
            /nothing.bak /app.log /php.ini /production.env; do
    expect_code 404 "$HTTPS$path"
done

section "Sensitive files behind the service paths must be 404"
for path in /service-a/.env /service-a/.git/config /service-a/db.sql \
            /service-a/config.bak /service-b/.env /service-c/.env; do
    expect_code 404 "$HTTPS$path"
done

section "Encoding and path tricks must not bypass the block"
for path in /%2eenv /%2Eenv /.ENV /DB.SQL //.env "/.env?x=1" /x/../.env \
            /x/%2e%2e/.env /service-a/x/../.env /service-a/%2eenv \
            /service-a/..%2f.env /.well-known/../.env /.well-known/.env \
            /index.html%7e; do
    expect_code 404 "$HTTPS$path"
done

section "Plain HTTP blocks too (no redirect first)"
for path in /.env /.git/config /service-a/.env /db.sql; do
    expect_code 404 "$HTTP$path"
done

section "Assignment commands, using the raw IP as Host"
expect_code 404 "http://$HOST/.env" -I
expect_code 404 "http://$HOST/service-a/.env" -I
expect_code 200 "https://$HOST/"

section "Normal traffic must keep working"
for path in / /service-a/ /service-a/health /service-b/health \
            /service-c/health /.well-known/test.txt /some/client/route; do
    expect_code 200 "$HTTPS$path"
done
expect_code 301 "$HTTPS/service-a"
expect_code 301 "$HTTP/"
location=$(req -o /dev/null -w '%{redirect_url}' "$HTTP/")
if [[ $location == "$HTTPS/" ]]; then
    pass "HTTP redirects to $location"
else
    fail "HTTP redirect target is '$location', expected $HTTPS/"
fi

section "Unknown host names are dropped (444)"
expect_dropped "HTTP,  Host: evil.example" "http://$HOST/" -H "Host: evil.example"
expect_dropped "HTTPS, SNI+Host: evil.example" "https://evil.example/" \
    --resolve "evil.example:443:$HOST"

section "Backend ports must not be reachable from the network"
if [[ $HOST == 127.* ]]; then
    skip "ports 8002-8004: run against the server's network IP, not loopback"
else
    for port in 8002 8003 8004; do
        curl -s -m 3 -o /dev/null "http://$HOST:$port/"
        rc=$?
        case $rc in
            7)  pass "port $port: connection refused" ;;
            28) pass "port $port: timed out (dropped by firewall)" ;;
            *)  fail "port $port: reachable or unexpected result (curl exit $rc)" ;;
        esac
    done
fi

section "No version or server software disclosed"
headers=$(req -sI "$HTTPS/")
expect_header absent Server "$headers"
leaks=0
for url in "$HTTPS/.env" "$HTTP/" "$HTTP/.env" "http://$HOST/.env" "$HTTPS/service-a"; do
    if req -si "$url" | grep -qiE 'nginx/[0-9]|ubuntu'; then
        fail "version string found in response: $url"
        leaks=1
    fi
done
(( leaks == 0 )) && pass "no 'nginx/<version>' in headers or error pages"

section "Security headers on HTTPS"
for h in Strict-Transport-Security X-Frame-Options X-Content-Type-Options \
         Referrer-Policy Content-Security-Policy; do
    expect_header present "$h" "$headers"
done

section "Blocked files look exactly like missing files"
blocked=$(req "$HTTPS/.env")
missing=$(req "$HTTPS/.well-known/does-not-exist.txt")
if [[ -n $blocked && $blocked == "$missing" ]]; then
    pass "same body for a blocked file and a missing file"
else
    fail "blocked and missing responses differ"
fi

section "Request size limit"
code=$(head -c 2000000 /dev/zero \
       | req -o /dev/null -w '%{http_code}' --data-binary @- "$HTTPS/service-a/health")
if [[ $code == 413 ]]; then
    pass "[413] 2 MB request body rejected"
else
    fail "[$code, expected 413] 2 MB request body"
fi

section "Checks that need root"
if (( EUID != 0 )); then
    skip "blocked.log entry (run with sudo)"
    skip "fail2ban jail (run with sudo)"
    skip "custom 5xx page (run with sudo)"
else
    marker="/.probe-$$-$RANDOM"
    req -o /dev/null "$HTTPS$marker"
    line=$(grep -F "$marker" /var/log/nginx/blocked.log)
    if [[ -n $line ]]; then
        pass "blocked request written to /var/log/nginx/blocked.log"
    else
        fail "blocked request not found in /var/log/nginx/blocked.log"
    fi

    # The jail must be running, and its filter must match a real blocked.log
    # line, otherwise fail2ban would silently never ban anyone.
    if fail2ban-client status nginx-blocked &>/dev/null \
       && fail2ban-regex "$line" /etc/fail2ban/filter.d/nginx-blocked.conf | grep -q '1 matched'; then
        pass "fail2ban jail nginx-blocked active and its filter matches blocked.log"
    else
        fail "fail2ban jail nginx-blocked not active or filter does not match"
    fi

    # Make sure service-c comes back even if the script is interrupted.
    trap 'systemctl start service-c' EXIT
    systemctl stop service-c
    body=$(req -w '\n%{http_code}' "$HTTPS/service-c/health")
    systemctl start service-c
    trap - EXIT
    code=${body##*$'\n'}
    if [[ $code == 502 && $body == *"Service temporarily unavailable"* ]]; then
        pass "[502] backend down shows the custom 50x page"
    else
        fail "[$code] backend down: expected 502 with the custom 50x page"
    fi
    for _ in {1..20}; do
        curl -fs -o /dev/null http://127.0.0.1:8004/health && break
        sleep 0.5
    done
fi

# Last, so the 429s can't affect the checks above.
section "Rate limiting on the APIs"
count=$(for _ in {1..50}; do
            req -o /dev/null -w '%{http_code}\n' "$HTTPS/service-a/health"
        done | grep -c '^429$')
if (( count > 0 )); then
    pass "$count of 50 rapid requests got 429"
else
    fail "no 429 after 50 rapid requests"
fi

printf '\n%sResult: %d passed, %d failed, %d skipped%s\n' \
    "$BOLD" "$PASSED" "$FAILED" "$SKIPPED" "$RESET"
(( FAILED == 0 ))
