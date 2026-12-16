#!/usr/bin/env bash
# Runs the assignment's example requests and prints each command with its
# full output. Used to produce tests/before.txt and tests/after.txt, so the
# evidence in the README comes from real runs, not from memory.
#
# Usage: ./tests/capture-evidence.sh HOST > tests/after.txt
set -uo pipefail

HOST=${1:?usage: $0 HOST}

run() {
    printf '$ %s\n' "$*"
    "$@" 2>&1
    printf '\n\n'
}

echo "# Captured $(date -u '+%Y-%m-%d %H:%M UTC') against $HOST"
echo

run curl -sI  "http://$HOST/"
run curl -si  "http://$HOST/.env"
run curl -sI  "http://$HOST/.git/config"
run curl -si  "http://$HOST/db.sql"
run curl -sI  "http://$HOST/nothing.bak"
run curl -si  "http://$HOST/service-a/.env"
run curl -si  "http://$HOST/%2eenv"
run curl -si  --path-as-is "http://$HOST/x/../.env"
run curl -sI  "http://$HOST/does-not-exist"
run curl -sS -m 5 -I "http://$HOST:8002/"
run curl -skI "https://$HOST/"
run curl -ski "https://$HOST/.env"
run curl -ski "https://$HOST/service-a/health"
