#!/usr/bin/env bash
# Sets up the whole demo on Ubuntu 22.04/24.04: three backend services,
# the frontend, fake sensitive files, the hardened Nginx config, ufw and
# fail2ban.
#
# Usage: sudo ./setup.sh
#
# Idempotent: every step either checks the current state first or
# overwrites with the same result, so running it twice is safe.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVICES_DIR=/opt/services
FRONTEND_DIR=/var/www/app-frontend/build
SVC_USER=demo-svc
CERT=/etc/ssl/certs/selfsigned.crt
KEY=/etc/ssl/private/selfsigned.key
DOMAIN=portal.example.com

# name:port of each backend
SERVICES=(service-a:8002 service-b:8003 service-c:8004)

PACKAGES=(nginx libnginx-mod-http-headers-more-filter python3-flask gunicorn
          curl ufw openssl fail2ban)

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

preflight() {
    [[ $EUID -eq 0 ]] || die "run as root: sudo ./setup.sh"

    # shellcheck source=/dev/null
    . /etc/os-release
    [[ ${ID:-} == ubuntu ]] || die "this script supports Ubuntu only (found: ${ID:-unknown})"

    [[ -d /run/systemd/system ]] \
        || die "systemd is not running (on WSL2 set 'systemd=true' in /etc/wsl.conf and restart WSL)"

    for f in nginx/hardened.conf systemd/demo-service.service.in firewall/ufw-rules.sh; do
        [[ -f $REPO/$f ]] || die "missing $f - run this script from a full checkout"
    done
}

install_packages() {
    log "Installing packages"
    local missing=() p
    for p in "${PACKAGES[@]}"; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" \
            || missing+=("$p")
    done

    if (( ${#missing[@]} == 0 )); then
        info "all packages already installed"
        return
    fi
    info "installing: ${missing[*]}"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
}

create_service_user() {
    log "Creating service user '$SVC_USER'"
    if id "$SVC_USER" &>/dev/null; then
        info "already exists"
    else
        # System account: no home directory, no login shell.
        useradd --system --no-create-home --shell /usr/sbin/nologin "$SVC_USER"
        info "created"
    fi
}

# Fake secrets for testing. Created here, not committed: a nested .git folder
# can't be committed, and committing .env files (even fake ones) is a bad habit.
make_dummy_files() {
    local dir=$1 secret=$2 f
    echo "$secret" > "$dir/.env"
    mkdir -p "$dir/.git"
    echo "[core] fake=1" > "$dir/.git/config"
    for f in config.bak db.sql backup.zip 'index.html~' .config.swp settings.old; do
        echo "fake $f" > "$dir/$f"
    done
}

install_services() {
    log "Installing backend services to $SERVICES_DIR"
    local entry name
    install -d -m 755 "$SERVICES_DIR"
    for entry in "${SERVICES[@]}"; do
        name=${entry%%:*}
        # Fresh copy each run so no stale files are left behind.
        rm -rf "${SERVICES_DIR:?}/$name"
        install -d -m 755 "$SERVICES_DIR/$name"
        install -m 644 "$REPO/services/$name/app.py" "$SERVICES_DIR/$name/app.py"
    done
    # Owned by root, readable by everyone: the service user can run the code
    # but cannot change it.
    make_dummy_files "$SERVICES_DIR/service-a" "API_KEY=fake-service-key-456"
    info "done (fake secrets placed in service-a)"
}

install_frontend() {
    log "Installing frontend to $FRONTEND_DIR"
    rm -rf "$FRONTEND_DIR"
    install -d -m 755 "$FRONTEND_DIR"
    cp -r "$REPO/frontend/build/." "$FRONTEND_DIR/"
    make_dummy_files "$FRONTEND_DIR" "DB_PASSWORD=fake-secret-123"
    info "done (fake secrets placed in the build folder)"
}

install_units() {
    log "Installing systemd units"
    local entry name port names=()
    for entry in "${SERVICES[@]}"; do
        name=${entry%%:*}
        port=${entry##*:}
        sed -e "s/@NAME@/$name/g" -e "s/@PORT@/$port/g" \
            "$REPO/systemd/demo-service.service.in" > "/etc/systemd/system/$name.service"
        names+=("$name")
        info "$name -> 127.0.0.1:$port"
    done
    systemctl daemon-reload
    systemctl enable --quiet "${names[@]}"
    systemctl restart "${names[@]}"
}

wait_for_services() {
    log "Waiting for services to answer on localhost"
    local entry name port i
    for entry in "${SERVICES[@]}"; do
        name=${entry%%:*}
        port=${entry##*:}
        for i in {1..20}; do
            curl -fs -o /dev/null "http://127.0.0.1:$port/health" && break
            (( i == 20 )) && die "$name did not start - see: journalctl -u $name"
            sleep 0.5
        done
        info "$name ok"
    done
}

create_certificate() {
    log "Self-signed TLS certificate"
    # Regenerate if missing, or if it lacks a SAN (modern clients ignore the CN).
    if openssl x509 -in "$CERT" -noout -ext subjectAltName 2>/dev/null | grep -q "DNS:$DOMAIN"; then
        info "already present"
        return
    fi
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
        -keyout "$KEY" -out "$CERT" \
        -subj "/CN=$DOMAIN" \
        -addext "subjectAltName=DNS:$DOMAIN,DNS:localhost" 2>/dev/null
    chmod 600 "$KEY"
    info "created $CERT"
}

configure_nginx() {
    log "Configuring Nginx"
    install -m 644 "$REPO"/nginx/snippets/*.conf /etc/nginx/snippets/
    install -m 644 "$REPO/nginx/hardened.conf" /etc/nginx/sites-available/app
    ln -sfn /etc/nginx/sites-available/app /etc/nginx/sites-enabled/app
    # The stock site is also a default_server on :80 and would clash.
    rm -f /etc/nginx/sites-enabled/default

    # Left to nginx, blocked.log is created root-owned and world-readable.
    # Match access.log (www-data:adm 0640), which is also what Ubuntu's
    # logrotate rule for /var/log/nginx/*.log recreates it with.
    touch /var/log/nginx/blocked.log
    chown www-data:adm /var/log/nginx/blocked.log
    chmod 640 /var/log/nginx/blocked.log

    nginx -t
    systemctl enable --quiet nginx
    if systemctl is-active --quiet nginx; then
        systemctl reload nginx
    else
        systemctl start nginx
    fi
}

configure_firewall() {
    log "Applying firewall rules"
    bash "$REPO/firewall/ufw-rules.sh"
}

configure_fail2ban() {
    log "Configuring fail2ban (bans IPs that keep hitting blocked paths)"
    install -m 644 "$REPO/fail2ban/filter.d/nginx-blocked.conf" /etc/fail2ban/filter.d/
    install -m 644 "$REPO/fail2ban/jail.d/nginx-blocked.local" /etc/fail2ban/jail.d/
    systemctl enable --quiet fail2ban
    # restart (not reload): also starts it if it is not running yet
    systemctl restart fail2ban
    local i
    for i in {1..20}; do
        fail2ban-client status nginx-blocked &>/dev/null && break
        (( i == 20 )) && die "fail2ban jail did not start - see: journalctl -u fail2ban"
        sleep 0.5
    done
    info "jail nginx-blocked active"
}

main() {
    preflight
    install_packages
    create_service_user
    install_services
    install_frontend
    install_units
    wait_for_services
    create_certificate
    configure_nginx
    configure_firewall
    configure_fail2ban

    log "Setup complete"
    info "Run the checks:  sudo ./tests/security-check.sh"
}

main "$@"
