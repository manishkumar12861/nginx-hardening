# Nginx Hardening – Blocking .env / Hidden Files, Hiding Version, Closing Backend Ports

## 1. Overview
✍️ 2–3 lines: what this project does (3 APIs + frontend behind Nginx, then hardened).

Architecture:
```
Client ──► Nginx :80 (redirect) / :443 (HTTPS)
             ├── /            → frontend (/var/www/app-frontend/build)
             ├── /service-a/  → 127.0.0.1:8002
             ├── /service-b/  → 127.0.0.1:8003
             └── /service-c/  → 127.0.0.1:8004
Ports 8002–8004: bound to 127.0.0.1 + blocked by ufw
```

Tech: Ubuntu 24.04 (WSL2), Nginx 1.24, Python Flask + Gunicorn, systemd, ufw.

## 2. Repository structure
```
services/        3 Flask APIs (same code, name/port set by systemd)
frontend/build/  index.html, error.html, .well-known/test.txt
systemd/         unit files for the 3 services
nginx/           original.conf (given), hardened.conf (final), snippets/proxy-common.conf
firewall/        ufw-rules.sh
tests/           security-check.sh, before.txt, after.txt, final-check.txt, screenshots/
setup.sh         one-command setup
```

## 3. Setup
Requirements: Ubuntu 22.04/24.04 (VM, cloud or WSL2) with sudo.
```bash
git clone <your-repo-url>
cd nginx-hardening
sudo ./setup.sh
./tests/security-check.sh
```
✍️ 1 line: what setup.sh does.
✍️ 1 line: why the fake secret files are created by setup.sh and not committed to git.

## 4. Problems found in the given config
| # | Problem | Why it is dangerous | Fix |
|---|---|---|---|
| 1 | `try_files ... /index.html` fallback | ✍️ | ✍️ |
| 2 | No rule blocking dotfiles (.env, .git) | ✍️ | ✍️ |
| 3 | No rule blocking backups (.bak, .sql, .zip, ~) | ✍️ | ✍️ |
| 4 | `/service-a/.env` is proxied to the backend | ✍️ | ✍️ |
| 5 | `server_tokens` not off → version leaked | ✍️ | ✍️ |
| 6 | Backends not forced to listen on 127.0.0.1 | ✍️ | ✍️ |
| 7 | `proxy_set_header` at server level (inheritance trap) | ✍️ | ✍️ |
| 8 | `X-Forwarded-For $proxy_add_x_forwarded_for` trusts client value | ✍️ | ✍️ |
| 9 | No HTTPS, no security headers, no rate limit | ✍️ | ✍️ |

## 5. What I secured and how

### 5.1 Blocking hidden and backup files
✍️ Explain the 2 regex rules in your own words.
✍️ Explain why regex locations also catch /service-a/.env (location matching order).
✍️ Explain why blocked files now return a real 404 and not 200 + index.html.
✍️ Explain why %2eenv and /x/../.env don't bypass it (Nginx decodes + normalises URI first).
✍️ Explain why /.well-known/ still works.

### 5.2 Hiding the Nginx version
✍️ server_tokens off + headers-more `more_clear_headers Server` + custom error page.

### 5.3 Closing ports 8002–8004
✍️ Layer 1: services bound to 127.0.0.1 (systemd `BIND=127.0.0.1:800x`).
✍️ Layer 2: ufw default deny + explicit deny 8002:8004.
✍️ Why I chose this (defense in depth) and why not Docker.
✍️ Note: Docker port mappings bypass ufw – not applicable here since I don't use Docker.

### 5.4 Bonus
- HTTPS (self-signed), HTTP → HTTPS redirect, TLS 1.2/1.3 only
- Security headers: HSTS, X-Frame-Options, X-Content-Type-Options, Referrer-Policy
- Rate limiting: 10 req/s per IP, burst 20, returns 429
- Blocked requests logged to /var/log/nginx/blocked.log
- Automatic check script: tests/security-check.sh

## 6. Test results

### Before (original config)
| Test | Result |
|---|---|
| `curl -I http://<ip>/` | `Server: nginx/1.24.0 (Ubuntu)` |
| `curl -i http://<ip>/.env` | 200 – `DB_PASSWORD=fake-secret-123` leaked |
| `curl -i http://<ip>/.git/config` | 200 – leaked |
| `curl -i http://<ip>/db.sql` | 200 – leaked |
| `curl -i http://<ip>/nothing.bak` | 200 – frontend page (fake 200) |
| `curl -i http://<ip>/service-a/.env` | 200 – `API_KEY=...` leaked via backend |
| `curl -i http://<ip>/%2eenv` | 200 – leaked |
| `curl -i --path-as-is http://<ip>/x/../.env` | 200 – leaked |
| `curl -i http://<ip>:8002/health` | 200 – backend reachable directly |

Full output: [tests/before.txt](tests/before.txt)

### After (hardened config)
| Test | Result |
|---|---|
| Server header | removed |
| `/.env`, `/.git/config`, `/db.sql`, `/nothing.bak` | 404 |
| `/service-a/.env` | 404 |
| `/%2eenv`, `/x/../.env` | 404 |
| `/`, `/service-a/health`, `/.well-known/test.txt` | 200 |
| `:8002` from inside the server | connection refused (bound to 127.0.0.1) |
| `:8002` from Windows host | timed out (dropped by ufw) |

Full output: [tests/after.txt](tests/after.txt), [tests/final-check.txt](tests/final-check.txt)

Screenshots: ✍️ add your screenshot file names, e.g. ![before](tests/screenshots/before-port-8002.png)

Automatic check: **26 passed, 0 failed**.

## 7. Limitations and improvements
✍️ Write 4–6 points in your own words. Ideas:
- Self-signed certificate (use Let's Encrypt with a real domain)
- WSL2 IP changes on restart
- Blocking `.zip`/`.gz` also blocks legitimate downloads
- fail2ban not set up (could ban IPs that hit blocked.log)
- Backend still serves files from its folder – should be fixed in the app too
- Could use Docker Compose with an internal network instead
