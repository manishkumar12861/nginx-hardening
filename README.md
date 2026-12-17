# Nginx Hardening: blocking `.env` / hidden files, hiding the version, closing backend ports

[![CI](https://github.com/manishkumar12861/nginx-hardening/actions/workflows/ci.yml/badge.svg)](https://github.com/manishkumar12861/nginx-hardening/actions/workflows/ci.yml)

Three small Flask APIs and a static frontend behind Nginx, first set up with
the given config ([`nginx/original.conf`](nginx/original.conf)), then
hardened ([`nginx/hardened.conf`](nginx/hardened.conf)) so that:

- `.env`, `.git` and backup/dump files return a real **404**, on the frontend
  and on `/service-a/`, `/service-b/`, `/service-c/`, including tricks like
  `/%2eenv` and `/x/../.env`; `/.well-known/` keeps working.
- The Nginx version is not disclosed (the `Server` header is removed entirely).
- Ports 8002-8004 are not reachable from the network.

Everything is installed by one idempotent script and verified by
[`tests/security-check.sh`](tests/security-check.sh) (69 checks).

> Built with the help of an AI assistant (Claude), with the hiring team's
> permission. I reviewed, ran and can explain every line.

## Contents

- [Architecture](#architecture)
- [Quick start](#quick-start)
- [Repository layout](#repository-layout)
- [Problems found in the given config](#problems-found-in-the-given-config)
- [What was secured and how](#what-was-secured-and-how)
- [Design decisions](#design-decisions)
- [Before / after](#before--after)
- [How to verify](#how-to-verify)
- [Limitations](#limitations)
- [Future work](#future-work)

## Architecture

```mermaid
flowchart LR
    client([Client])

    subgraph host["Ubuntu 24.04 host"]
        ufw{{"ufw: allow 22 (limited), 80, 443<br/>deny everything else"}}

        subgraph nginx["Nginx"]
            catch["catch-all :80/:443<br/>unknown Host → 444"]
            http[":80 portal.example.com<br/>block → 404<br/>/.well-known/ served<br/>else → 301 HTTPS"]
            https[":443 portal.example.com<br/>block → 404<br/>security headers, rate limit"]
        end

        fe["/var/www/app-frontend/build"]
        a["service-a<br/>127.0.0.1:8002"]
        b["service-b<br/>127.0.0.1:8003"]
        c["service-c<br/>127.0.0.1:8004"]
    end

    client --> ufw --> nginx
    https -- "/" --> fe
    https -- "/service-a/" --> a
    https -- "/service-b/" --> b
    https -- "/service-c/" --> c
```

The services run under systemd as the unprivileged `demo-svc` user, listen
on `127.0.0.1` only, and are sandboxed (`systemd-analyze security`:
**9.2 UNSAFE → 1.7 OK**).

## Quick start

Requirements: Ubuntu 22.04 or 24.04 with systemd (VM, cloud server, or WSL2
with `systemd=true` in `/etc/wsl.conf`) and sudo.

```bash
git clone https://github.com/manishkumar12861/nginx-hardening.git
cd nginx-hardening
sudo ./setup.sh
sudo ./tests/security-check.sh        # optional argument: server IPv4
```

`setup.sh` installs the packages, creates the `demo-svc` user, deploys the
services and the frontend, creates the fake secret files, installs the
systemd units, generates a self-signed certificate, installs the Nginx
config and applies the firewall rules. Each step checks the current state
first, so running it again is safe.

The fake secrets (`.env`, `.git/config`, `db.sql`, ...) are created by
`setup.sh` rather than committed: a nested `.git` folder cannot be
committed, and committing `.env` files, even fake ones, is a bad habit.

The app answers to `portal.example.com`, `localhost` and the server's IP.
To use the name without editing `/etc/hosts`:

```bash
curl -k --resolve portal.example.com:443:<server-ip> https://portal.example.com/
```

## Repository layout

```
services/service-{a,b,c}/app.py   Flask APIs (GET / and /health; other paths serve
                                  files from their folder - a deliberate leak)
frontend/build/                   index.html, error.html, 50x.html, .well-known/test.txt
systemd/demo-service.service.in   one sandboxed unit template, rendered per service
nginx/original.conf               the given config, unchanged
nginx/hardened.conf               final config; every change marked "CHANGED:" with the reason
nginx/snippets/                   block-sensitive.conf, tls.conf, proxy-common.conf
nginx/CHANGES.diff                diff -u original.conf hardened.conf
firewall/ufw-rules.sh             host firewall
fail2ban/                         jail + filter: ban IPs that keep hitting blocked paths
setup.sh                          one-command, idempotent setup
tests/security-check.sh           69 automated checks, non-zero exit on failure
tests/capture-evidence.sh         produces before.txt / after.txt
tests/before.txt, after.txt       real output, original vs hardened
tests/final-check.txt             real output of security-check.sh
.github/workflows/ci.yml          shellcheck, nginx -t, and setup.sh + all checks on a fresh VM
```

## Problems found in the given config

| # | Issue in `original.conf` | Risk | Severity | Fix |
|---|---|---|---|---|
| 1 | No rule for dotfiles | `/.env` and `/.git/config` are served as static files: secrets and full source history leak | Critical | Regex `location ~ /\.(?!well-known/)` returns 404 |
| 2 | `/service-x/` proxies every path | `/service-a/.env` reaches the backend, which serves its own `.env` | Critical | The same regex locations win over the `/service-x/` prefix locations, so the request is never proxied |
| 3 | No rule for backup/dump files | `db.sql`, `config.bak`, `backup.zip`, `index.html~`, `.swp` are downloadable | High | Case-insensitive regex on backup, dump, archive, log and config extensions and `~` |
| 4 | Backend ports not restricted | If the apps listen on `0.0.0.0`, `:8002` bypasses Nginx and all its rules | High | Bind to `127.0.0.1` **and** ufw default deny with an explicit deny on 8002-8004 |
| 5 | Plain HTTP only | Credentials and cookies travel in clear text | High | HTTPS (TLS 1.2/1.3), HTTP → HTTPS redirect, HSTS |
| 6 | `try_files ... /index.html` everywhere | Every unknown path returns **200** with the frontend page, so blocked or missing files never look missing, and `/nothing.bak` "succeeds" | Medium | Blocked paths return 404 before reaching the fallback; `/.well-known/` uses `try_files $uri =404` |
| 7 | `server_tokens` not set | `Server: nginx/1.24.0 (Ubuntu)` and the version on every error page help attackers pick exploits | Medium | `server_tokens off` + `more_clear_headers Server`; custom error pages |
| 8 | `default_server` with `server_name ... _` | Answers for any Host header; `$host` is reflected in redirects (Host header injection) | Medium | Separate catch-all servers return 444; the app lists its names explicitly |
| 9 | `X-Forwarded-For $proxy_add_x_forwarded_for` | Appends to a client-supplied header, so a client can spoof its IP to the backend | Medium | Nginx is the first proxy: overwrite with `$remote_addr` |
| 10 | No rate limit, body limit or client timeouts | Brute force, large bodies, slow-loris connections | Medium | `limit_req` 10 r/s (burst 20, 429), `client_max_body_size 1m`, 10 s timeouts |
| 11 | `proxy_set_header` at server level | Inherited only while a location defines none of its own; adding one header later silently drops all of them | Low | Moved into `snippets/proxy-common.conf`, included in each proxied location |
| 12 | No security headers | Clickjacking, MIME sniffing, no CSP | Low | HSTS, X-Frame-Options, X-Content-Type-Options, Referrer-Policy, CSP |
| 13 | Nginx default error pages | Default look reveals the server software | Low | `error.html` (403/404) and `50x.html` (500/502/503/504) |

## What was secured and how

### Hidden and backup files
[`nginx/snippets/block-sensitive.conf`](nginx/snippets/block-sensitive.conf),
included in both the HTTP and the HTTPS server:

- `location ~ /\.(?!well-known/)` matches any path segment that starts with
  a dot, except `/.well-known/`.
- `location ~* (\.(bak|backup|old|orig|save|swp|swo|tmp|sql|dump|sqlite|db|zip|tar|gz|tgz|7z|rar|log|env|ini|conf|cfg)|~)$`
  matches backup, dump, archive, log and config files. It is case-insensitive.

Both locations `set $blocked 1; return 404;`. The bare `return 404` goes
through `error_page`, so a blocked file gets exactly the same response as a
missing one (`error.html`). `$blocked` makes the request appear in
`/var/log/nginx/blocked.log` as well as `access.log`.

### Version and server identity
`server_tokens off` (http level, so it covers every server including the
catch-alls) removes the version. `more_clear_headers Server`
(headers-more module) removes the header itself. Custom `error.html` and
`50x.html` replace nginx's default pages for 403/404/5xx.

### Ports 8002-8004
- **Layer 1:** gunicorn binds to `127.0.0.1:800x`
  ([systemd template](systemd/demo-service.service.in)). Nothing outside the
  host can connect, whatever the firewall says.
- **Layer 2:** [ufw](firewall/ufw-rules.sh) with `default deny incoming`,
  allowing only 22 (rate-limited), 80 and 443, plus an explicit
  `deny 8002:8004/tcp` so the intent shows in `ufw status`.

### Banning repeat offenders (fail2ban)
Every line in `blocked.log` is a blocked probe, so the
[filter](fail2ban/filter.d/nginx-blocked.conf) only extracts the client IP.
The [jail](fail2ban/jail.d/nginx-blocked.local) bans an IP after 5 probes in
10 minutes for 1 hour, as a ufw rule. `ignoreself` stops the server from
banning itself (the test script runs on it).

Tested from the Windows host: 6 requests for `/.env` (all 404), then a
normal request to `/` timed out, and `ufw status` showed
`REJECT 172.24.176.1 # by Fail2Ban after 5 attempts against nginx-blocked`.

### Bonus items
HTTPS with a self-signed certificate (Mozilla "intermediate" TLS settings
with a session cache), HTTP → HTTPS redirect, security headers, rate
limiting (429), body and timeout limits, 444 for unknown hosts, blocked-
request log with fail2ban, a custom 5xx page, sandboxed systemd units, the
automated check script, and CI that runs the full setup on a fresh VM.

## Design decisions

**127.0.0.1 binding + ufw (defense in depth).** Either one alone blocks the
ports. Together, a single mistake (someone changes the bind address to
`0.0.0.0`, or disables ufw while debugging) does not expose the services.
I chose binding + ufw over Docker because the services run directly on the
host. With Docker, published ports (`-p 8002:8002`) are written straight
into iptables and bypass ufw. There I would put the backends on an internal
network with no published ports, so only the Nginx container can reach them.

**404 instead of 403.** A 403 confirms the file exists and is merely
forbidden, which is useful information to an attacker. A 404 identical to a
genuinely missing file reveals nothing. The assignment accepts either.

**Why regex locations catch `/service-a/.env`.** Nginx finds the longest
matching prefix location (`/service-a/`), then checks regex locations in
order, and the first regex that matches wins unless the prefix was marked
`^~`. So the block rules apply to every path, including proxied ones,
without touching the proxy blocks.

**Why `/%2eenv` and `/x/../.env` don't bypass it.** Nginx matches locations
against the normalised URI: it decodes `%XX`, resolves `.` and `..`, and
merges `//` before matching. Both arrive as `/.env`. The tests also cover
`%2E`, `..%2f`, `//.env`, `/.env?x=1`, `.ENV` and `DB.SQL`.

**Why the IP still works as a host name.** The assignment tests with
`curl http://<ip>/.env`. A strict catch-all would answer that with 444
(empty reply), which looks like a failure. The app's `server_name` therefore
accepts `portal.example.com`, `localhost` and IPv4 literals; any other name
is dropped.

**Port 80 blocks before redirecting.** Otherwise `curl -I http://<ip>/.env`
returns `301`, which says nothing about whether the file is protected.

**No extra logrotate config.** Ubuntu's `/etc/logrotate.d/nginx` already
rotates `/var/log/nginx/*.log`, which includes `blocked.log`
(`logrotate -d` lists it). A second rule for the same file makes logrotate
fail with a "duplicate log entry" error. `setup.sh` creates the file as
`www-data:adm 0640`, the same as `access.log`.

**`ReadOnlyPaths=` not used.** `ProtectSystem=strict` already makes the
whole filesystem, including `/opt/services`, read-only for the service.

## Before / after

Real output: [tests/before.txt](tests/before.txt) (original config, backends
on `0.0.0.0`, ufw off) and [tests/after.txt](tests/after.txt) (hardened),
both produced by [tests/capture-evidence.sh](tests/capture-evidence.sh).

| Request | Before | After |
|---|---|---|
| `curl -I http://<ip>/` | 200, `Server: nginx/1.24.0 (Ubuntu)` | 301 to HTTPS, no `Server` header |
| `curl -i http://<ip>/.env` | **200** `DB_PASSWORD=fake-secret-123` | 404 |
| `curl -I http://<ip>/.git/config` | **200** | 404 |
| `curl -i http://<ip>/db.sql` | **200** `fake db.sql` | 404 |
| `curl -I http://<ip>/nothing.bak` | 200 (frontend page) | 404 |
| `curl -i http://<ip>/service-a/.env` | **200** `API_KEY=fake-service-key-456` | 404 |
| `curl -i http://<ip>/%2eenv` | **200** (leaked) | 404 |
| `curl -i --path-as-is http://<ip>/x/../.env` | **200** (leaked) | 404 |
| `curl -I http://<ip>:8002/` from the server | 200 `Server: gunicorn` | connection refused (bound to 127.0.0.1) |
| `curl -i http://<ip>:8002/health` from the Windows host | **200** | timed out (dropped by ufw) |
| `curl -kI https://<ip>/` | no response (no HTTPS) | 200 with HSTS, CSP, X-Frame-Options, ... |

Automated checks: **69 passed, 0 failed, 0 skipped** ([tests/final-check.txt](tests/final-check.txt)).

### Screenshots

Port 8002 from another machine, before hardening:

![Port 8002 reachable before hardening](tests/screenshots/before-port-8002.png)

Port 8002 from another machine, after hardening:

![Port 8002 blocked after hardening](tests/screenshots/after-port-8002.png)

## How to verify

```bash
sudo ./tests/security-check.sh               # all 69 checks, against this host's IP
./tests/security-check.sh 192.0.2.10         # as a normal user: root-only checks are SKIP
sudo nginx -t                                # config syntax
systemd-analyze security service-a           # sandbox score
sudo ufw status verbose                      # firewall
ss -ltn | grep -E ':800[234]'                # services listen on 127.0.0.1 only
sudo tail -f /var/log/nginx/blocked.log      # blocked attempts
sudo fail2ban-client status nginx-blocked    # banned IPs
```

From **another machine**, `curl -m 5 http://<server-ip>:8002/` must time out.

Run as root, the script also stops `service-c` for a moment to check the
custom 502 page, checks that blocked requests reach `blocked.log`, and that
the fail2ban jail is running and its filter matches those lines. The
rate-limit check runs last so its 429s don't affect the other checks.

CI runs the same thing on every push: `setup.sh` twice (idempotency) and
then all checks, on a fresh Ubuntu 24.04 VM.

## Limitations

- **Self-signed certificate.** Browsers warn, and HSTS is ignored on an
  untrusted certificate. A real domain would use Let's Encrypt (the HTTP-01
  challenge path `/.well-known/` is already kept open).
- **The backends still leak by design.** `app.py` serves any file from its
  folder, to simulate a leaky app; Nginx is the only thing in front of it.
  In production the app itself must not serve its working directory.
- **Extension blocking is broad.** `.zip`, `.gz`, `.log`, `.conf` are blocked
  everywhere. A site that offers real downloads would need an allow-listed
  path for them.
- **SPA fallback.** Unknown, non-sensitive paths still return 200 with
  `index.html`; that is required for client-side routing.
- **"nginx" in built-in bodies.** Nginx-generated 301/413/429 pages still
  contain the word `nginx` (without the version). Hiding that would need an
  `error_page` for every status code.
- **IP access is allowed** so the assignment's `curl http://<ip>/...` works,
  so a scanner that uses the IP as Host still reaches the app (and gets the
  same 404s).
- **WSL2 specifics.** The WSL2 IP changes on restart. From inside the VM,
  the port check only proves layer 1 (ufw does not filter local traffic);
  layer 2 is shown by the test from the Windows host.
- **fail2ban bans by IP.** Users behind one shared NAT address can be
  banned together for an hour if one of them probes. Behind a load balancer
  or CDN the real client IP would first have to be restored (`real_ip`).
- **CSP** is `default-src 'self'`. A real React build with inline scripts or
  a CDN would need it extended.

## Future work

- **Ansible role** instead of `setup.sh`, to apply the same setup to many
  servers declaratively.
- **Let's Encrypt** with automatic renewal, then HSTS `preload`.
- **Docker Compose** with an internal network for the backends (no
  published ports) as an alternative to host binding + ufw.
- **WAF** (ModSecurity + OWASP Core Rule Set) for broader request filtering.
- Centralised logging and alerting on `blocked.log` and 5xx rates.

## License

[MIT](LICENSE)
