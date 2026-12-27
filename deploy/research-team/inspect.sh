#!/bin/bash
# Report prerequisites without exposing firewall rules, container names or database logs.
set -eu
test "$(id -u)" = 0
echo HJ_INSPECT
grep '^PRETTY_NAME=' /etc/os-release
uname -m
nproc
free -m
df -h / /opt /var
for x in apt-get ss flock pg_lsclusters redis-server; do
    command -v "$x" || true
done
systemctl is-active sub2link-ip.service || true
test ! -d /opt/sub2api-hj || echo HJ_DIRECTORY_EXISTS
if [[ -f /etc/sub2api-hj/complete ]]; then
    echo HJ_ALREADY_INSTALLED
elif [[ -f /etc/sub2api-hj/managed-v1 ]]; then
    if [[ -f /opt/sub2api-hj/sub2api ]]; then echo HJ_MANAGED; else echo HJ_PENDING_BINARY; fi
else
    echo HJ_FRESH
fi
cert=/var/lib/sub2link-ip/data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/__HJ_IPV4__/__HJ_IPV4__
if [[ -f "$cert.crt" && -f "$cert.key" ]]; then echo HJ_CERT_FOUND; else echo HJ_CERT_MISSING; fi
test ! -x /opt/sub2link-ip/caddy || /opt/sub2link-ip/caddy version
echo HJ_INSPECT_COMPLETE
