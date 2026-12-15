#!/usr/bin/env bash
# Firewall rules: allow only SSH, HTTP, HTTPS. Backend ports 8002-8004 are blocked.
set -e

ufw allow 22/tcp            # SSH first, so we don't lock ourselves out
ufw allow 80/tcp            # HTTP (redirects to HTTPS)
ufw allow 443/tcp           # HTTPS
ufw deny 8002:8004/tcp      # explicit: backend services are never public
ufw default deny incoming   # block everything else coming in
ufw default allow outgoing  # server may still reach the internet (apt, etc.)
ufw --force enable          # --force = don't ask "are you sure?"
ufw status verbose
