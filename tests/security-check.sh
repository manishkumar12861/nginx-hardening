#!/usr/bin/env bash
# Runs all security checks against the server and prints PASS/FAIL.
# Usage: ./security-check.sh [host]   (default: this machine's IP)

HOST="${1:-$(hostname -I | awk '{print $1}')}"
BASE="https://$HOST"
PASS=0
FAIL=0

# check <name> <expected_http_code> <url>
check() {
  local name="$1" expected="$2" url="$3"
  local code
  code=$(curl -sk --path-as-is -o /dev/null -m 5 -w "%{http_code}" "$url")
  if [ "$code" = "$expected" ]; then
    echo "PASS  [$code] $name"
    PASS=$((PASS+1))
  else
    echo "FAIL  [$code, expected $expected] $name"
    FAIL=$((FAIL+1))
  fi
}

echo "Target: $HOST"
echo

echo "== Sensitive files must be blocked (404) =="
for path in /.env /.git/config /.config.swp /config.bak /db.sql /backup.zip \
            "/index.html~" /settings.old /nothing.bak \
            /service-a/.env /service-a/.git/config /service-a/db.sql \
            "/%2eenv" "/x/../.env" "/service-a/x/../.env"; do
  check "$path" 404 "$BASE$path"
done
echo

echo "== Normal pages must still work (200) =="
for path in / /service-a/health /service-b/health /service-c/health /.well-known/test.txt; do
  check "$path" 200 "$BASE$path"
done
echo

echo "== HTTP must redirect to HTTPS (301) =="
check "http://$HOST/" 301 "http://$HOST/"
echo

echo "== Backend ports must be closed (000 = no connection) =="
for port in 8002 8003 8004; do
  check "port $port" 000 "http://$HOST:$port/"
done
echo

echo "== Server header must be hidden =="
if curl -skI "$BASE/" | grep -qi '^server:'; then
  echo "FAIL  Server header is present"
  FAIL=$((FAIL+1))
else
  echo "PASS  No Server header"
  PASS=$((PASS+1))
fi
echo

echo "== Rate limiting must kick in (some 429) =="
count=$(for i in $(seq 1 50); do
  curl -sk -o /dev/null -w "%{http_code}\n" "$BASE/service-a/health"
done | grep -c 429)
if [ "$count" -gt 0 ]; then
  echo "PASS  $count of 50 fast requests got 429"
  PASS=$((PASS+1))
else
  echo "FAIL  no 429 after 50 fast requests"
  FAIL=$((FAIL+1))
fi
echo

echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
