#!/bin/bash
# Read the certificate maintained by the original IP site. Only restart HJ after a verified renewal.
set -euo pipefail
src=/var/lib/sub2link-ip/data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/__HJ_IPV4__/__HJ_IPV4__
openssl x509 -in "$src.crt" -noout -checkend 900 >/dev/null
openssl x509 -in "$src.crt" -noout -checkip __HJ_IPV4__ | grep -q 'does match'
test "$(openssl x509 -in "$src.crt" -pubkey -noout)" = "$(openssl pkey -in "$src.key" -pubout)"
next=$(openssl x509 -in "$src.crt" -noout -fingerprint -sha256)
live=$(timeout 8 openssl s_client -connect 127.0.0.1:8443 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null) || true
if [[ "$next" != "$live" ]]; then
    systemctl restart hj-edge.service
fi
