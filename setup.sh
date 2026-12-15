#!/usr/bin/env bash
# One-command setup for the Nginx hardening demo.
# Usage (on Ubuntu 22.04/24.04):  sudo ./setup.sh
set -e

if [ "$EUID" -ne 0 ]; then
  echo "Please run as root: sudo ./setup.sh"
  exit 1
fi

# Folder where this script lives (the repo), so it works from anywhere
REPO="$(cd "$(dirname "$0")" && pwd)"

echo "==> 1. Installing packages"
apt-get update
apt-get install -y nginx libnginx-mod-http-headers-more-filter \
                   python3-flask gunicorn curl ufw openssl

echo "==> 2. Installing the 3 backend services"
mkdir -p /opt/services
cp -r "$REPO"/services/* /opt/services/

echo "==> 3. Installing the frontend"
mkdir -p /var/www/app-frontend/build
cp -r "$REPO"/frontend/build/. /var/www/app-frontend/build/

echo "==> 4. Creating FAKE sensitive files for testing"
# Created here instead of committed to git: a nested .git folder cannot be
# committed, and committing .env files (even fake ones) is bad practice.
make_dummy_files() {
  local dir="$1" secret="$2"
  echo "$secret" > "$dir/.env"
  mkdir -p "$dir/.git"
  echo "[core] fake=1" > "$dir/.git/config"
  for f in config.bak db.sql backup.zip 'index.html~' .config.swp settings.old; do
    echo "fake $f" > "$dir/$f"
  done
}
make_dummy_files /var/www/app-frontend/build "DB_PASSWORD=fake-secret-123"
make_dummy_files /opt/services/service-a     "API_KEY=fake-service-key-456"

echo "==> 5. Starting services with systemd (bound to 127.0.0.1 only)"
cp "$REPO"/systemd/*.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now service-a service-b service-c
systemctl restart service-a service-b service-c

echo "==> 6. Creating self-signed TLS certificate"
if [ ! -f /etc/ssl/certs/selfsigned.crt ]; then
  openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
    -keyout /etc/ssl/private/selfsigned.key \
    -out /etc/ssl/certs/selfsigned.crt \
    -subj "/CN=portal.example.com"
fi

echo "==> 7. Configuring Nginx (hardened config)"
cp "$REPO"/nginx/snippets/proxy-common.conf /etc/nginx/snippets/
cp "$REPO"/nginx/hardened.conf /etc/nginx/sites-available/app
ln -sf /etc/nginx/sites-available/app /etc/nginx/sites-enabled/app
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl reload nginx || systemctl restart nginx

echo "==> 8. Applying firewall rules"
bash "$REPO"/firewall/ufw-rules.sh

echo
echo "Setup complete. Run the security checks with:"
echo "  ./tests/security-check.sh"
