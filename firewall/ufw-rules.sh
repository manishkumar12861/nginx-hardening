#!/usr/bin/env bash
# Host firewall: only SSH, HTTP and HTTPS are reachable from outside.
#
# Layer 2 of closing ports 8002-8004. Layer 1 is the services listening on
# 127.0.0.1 only (see systemd/demo-service.service.in). Either layer alone
# blocks outside access; both together survive one of them being
# misconfigured (e.g. someone changes a bind address to 0.0.0.0).
#
# Usage: sudo ./firewall/ufw-rules.sh   (safe to run again)
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "ERROR: run as root" >&2; exit 1; }

# Policy first: drop anything not explicitly allowed below.
ufw default deny incoming
ufw default allow outgoing

# SSH before enabling, so a remote session is never locked out. "limit"
# rejects an IP that opens 6+ connections in 30 seconds (brute force).
ufw limit 22/tcp comment 'SSH'
ufw allow 80/tcp  comment 'HTTP (ACME + redirect to HTTPS)'
ufw allow 443/tcp comment 'HTTPS'

# Already covered by "deny incoming"; written out so the intent is visible
# in "ufw status" and survives someone loosening the default policy.
ufw deny 8002:8004/tcp comment 'backend services - via Nginx only'

ufw --force enable
ufw status verbose
