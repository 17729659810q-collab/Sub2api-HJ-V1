#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
export LC_ALL=C.UTF-8
export DEBIAN_FRONTEND=noninteractive
umask 077
app=/opt/sub2api-hj
etc=/etc/sub2api-hj
units=/etc/systemd/system
origin=https://__HJ_IPV4__:8443
certdir=/var/lib/sub2link-ip/data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/__HJ_IPV4__
old=/opt/sub2link-ip
read -r initial
read -r accesskey
fail() { echo "HJ_ERROR $*" >&2; echo "HJ_FAILURE $*" ; exit 1; }
trap 'echo "HJ_FAILURE line=$LINENO"' ERR
[[ $initial =~ ^Hj9![A-F0-9]{36}$ && $accesskey =~ ^ssh-ed25519\ [A-Za-z0-9+/]{68}\ hj-access$ ]] || fail input
[[ $EUID == 0 && $(uname -m) == x86_64 && -f /etc/debian_version && $(cut -d. -f1 /etc/debian_version) == 12 ]] || fail platform
[[ -e "$certdir/__HJ_IPV4__.crt" && -e "$certdir/__HJ_IPV4__.key" && -x $old/caddy ]] || fail original-https
systemctl is-active --quiet sub2link-ip.service || fail original-service
exec 9>/run/lock/sub2api-hj.lock
flock -n 9 || fail installation-in-progress
for unit in hj-app hj-edge hj-cert-refresh; do
    if [[ -e $units/$unit.service && ! -f $etc/managed-v1 ]]; then fail "existing-unit $unit"; fi
done
if [[ -e $etc/complete ]]; then fail already-installed; fi
# Check again under the lock in case another installer ran after inspect.sh.
if [[ -f $etc/managed-v1 && -f $app/sub2api ]]; then
    [[ ${1:-} == resume ]] || fail resume-required
    cmp -s "$app/sub2api" sub2api || fail binary-mismatch
elif [[ ${1:-} != install ]]; then
    fail missing-resume-binary
fi
if [[ -e $units/hj-cert-refresh.timer && ! -f $etc/managed-v1 ]]; then fail existing-timer; fi
if [[ ! -f $etc/managed-v1 ]]; then
    for path in "$app" "$etc" /var/lib/hjaccess /etc/redis/redis.conf /etc/postgresql/15/main /var/lib/postgresql/15/main; do
        [[ ! -e $path ]] || fail "existing-path $path"
    done
    if id hjapp &>/dev/null || id hjaccess &>/dev/null; then fail existing-user; fi
    if command -v pg_lsclusters >/dev/null || command -v redis-server >/dev/null; then fail existing-database; fi
    ports=$(ss -H -lnt '( sport = :8443 or sport = :18082 or sport = :15482 or sport = :16382 or sport = :5432 or sport = :6379 )') || fail port-check
    [[ -z $ports ]] || fail occupied-port
    install -d -m 0700 "$etc"
    touch "$etc/managed-v1"
fi
echo HJ_INSTALL_PACKAGES
if [[ ! -f $etc/packages ]]; then
    umask 022
    apt-get -o Acquire::Retries=3 -qq update >"$etc/apt.log" 2>&1 || echo HJ_APT_USING_EXISTING_INDEX
    apt-get -o Acquire::Retries=3 -o DPkg::Lock::Timeout=100 -qq -y --no-install-recommends install postgresql-15 redis-server ca-certificates curl python3 openssl >>"$etc/apt.log" 2>&1 || {
        tail -15 "$etc/apt.log"; fail apt-install
    }
    umask 077
    touch "$etc/packages"
fi
install -d -m 0755 "$app"
if ! id hjapp &>/dev/null; then
    useradd --system --user-group --home-dir "$app/data" --no-create-home --shell /usr/sbin/nologin hjapp
fi
install -d -o hjapp -g hjapp -m 0700 "$app/data"
install -m 0755 sub2api "$app/sub2api"
install -m 0755 "$old/caddy" "$app/caddy"
install -m 0644 Caddyfile "$app/Caddyfile"
install -m 0755 refresh-cert.sh "$app/refresh-cert.sh"
install -d -m 0755 "$app/resources/model-pricing"
install -m 0644 resources/model-pricing/* "$app/resources/model-pricing/"
install -m 0644 SOURCE.txt "$app/SOURCE.txt"
install -m 0644 hj-app.service hj-edge.service "$units/"
realcert=$(realpath "$certdir")
sed -i "s|$certdir/|$realcert/|g" "$units/hj-edge.service"
cat >"$units/hj-cert-refresh.service" <<'EOF'
[Unit]
Description=Synchronize renewed IP certificate to the HJ listener
After=sub2link-ip.service
[Service]
Type=oneshot
ExecStart=/opt/sub2api-hj/refresh-cert.sh
EOF
cat >"$units/hj-cert-refresh.timer" <<'EOF'
[Unit]
Description=Check for renewed HJ TLS certificate
[Timer]
OnBootSec=5min
OnUnitActiveSec=30min
Unit=hj-cert-refresh.service
[Install]
WantedBy=timers.target
EOF
chmod 0644 "$units"/hj-cert-refresh.{service,timer}
if [[ ! -f $etc/app.env ]]; then
    cat >"$etc/app.env.new" <<EOF
DATABASE_HOST=127.0.0.1
DATABASE_PORT=15482
DATABASE_USER=hjapp
DATABASE_DBNAME=hjapp
DATABASE_PASSWORD=$(openssl rand -hex 32)
DATABASE_SSLMODE=disable
DATABASE_MAX_OPEN_CONNS=30
DATABASE_MAX_IDLE_CONNS=5
REDIS_HOST=127.0.0.1
REDIS_PORT=16382
REDIS_PASSWORD=$(openssl rand -hex 32)
REDIS_DB=0
REDIS_POOL_SIZE=64
REDIS_MIN_IDLE_CONNS=4
JWT_SECRET=$(openssl rand -hex 32)
TOTP_ENCRYPTION_KEY=$(openssl rand -hex 32)
EOF
    mv "$etc/app.env.new" "$etc/app.env"
fi
# This root-only file is generated above and contains no shell syntax.
source "$etc/app.env"
[[ $DATABASE_PASSWORD =~ ^[a-f0-9]{64}$ && $REDIS_PASSWORD =~ ^[a-f0-9]{64}$ && $JWT_SECRET =~ ^[a-f0-9]{64}$ && $TOTP_ENCRYPTION_KEY =~ ^[a-f0-9]{64}$ ]] || fail credentials
cd /
echo HJ_CONFIGURE_DATABASE
if [[ ! -f /etc/postgresql/15/main/postgresql.conf ]]; then
    pg_createcluster 15 main --port 15482 >"$etc/pg-init.log"
fi
pg_conftool 15 main set port 15482
printf "listen_addresses = '127.0.0.1'\n" > /etc/postgresql/15/main/conf.d/hj-local.conf
chown postgres:postgres /etc/postgresql/15/main/conf.d/hj-local.conf
chmod 0640 /etc/postgresql/15/main/conf.d/hj-local.conf
systemctl enable postgresql.service redis-server.service >/dev/null
systemctl restart postgresql@15-main.service
psql_cmd() { runuser -u postgres -- psql -p 15482 -X -qAt -v ON_ERROR_STOP=1 "$@"; }
if [[ $(psql_cmd -c "SELECT count(*) FROM pg_roles WHERE rolname='hjapp'") == 0 ]]; then
    psql_cmd <<EOF
CREATE ROLE hjapp WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD '$DATABASE_PASSWORD';
EOF
fi
if [[ $(psql_cmd -c "SELECT count(*) FROM pg_database WHERE datname='hjapp'") == 0 ]]; then
    runuser -u postgres -- createdb -p 15482 -O hjapp -E UTF8 --locale=C.UTF-8 -T template0 hjapp
fi
[[ $(psql_cmd -d hjapp -c 'SHOW server_encoding') == UTF8 ]] || fail database-encoding
psql_cmd -d hjapp -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm;'
cat >/etc/redis/hj-local.conf <<EOF
bind 127.0.0.1
port 16382
protected-mode yes
requirepass $REDIS_PASSWORD
appendonly yes
appendfsync everysec
EOF
chown root:redis /etc/redis/hj-local.conf
chmod 0640 /etc/redis/hj-local.conf
grep -qFx 'include /etc/redis/hj-local.conf' /etc/redis/redis.conf || echo 'include /etc/redis/hj-local.conf' >>/etc/redis/redis.conf
systemctl restart redis-server.service
[[ $(REDISCLI_AUTH=$REDIS_PASSWORD redis-cli -h 127.0.0.1 -p 16382 ping) == PONG ]] || fail redis
[[ $(PGPASSWORD=$DATABASE_PASSWORD psql -h 127.0.0.1 -p 15482 -U hjapp -d hjapp -XAtqc 'select 1') == 1 ]] || fail postgres
echo HJ_DATABASE_READY
if [[ ! -f "$app/data/.installed" ]]; then
    printf 'AUTO_SETUP=true\nADMIN_EMAIL=admin@hj.local\nADMIN_PASSWORD=%s\nSETUP_MIGRATION_TIMEOUT_SECONDS=300\n' "$initial" >"$etc/first.env"
fi
unset initial
systemctl daemon-reload
systemctl enable hj-app.service >/dev/null
wait_app() {
    for n in $(seq 1 180); do
        if curl -qfs --max-time 3 -o /dev/null http://127.0.0.1:18082/health && [[ -f "$app/data/.installed" ]]; then return 0; fi
        if (( n % 20 == 0 )); then echo "HJ_STARTING $n"; fi
        sleep 1
    done
    journalctl -u hj-app.service -n 45 --no-pager >"$etc/last-error.log"
    grep -Eio 'fatal|panic|out of memory|[a-z_0-9-]+\.sql|permission denied|connection refused|SQLSTATE [0-9A-Z]{5}|address already in use|invalid config|migration failed|database does not exist|failed to initialize' "$etc/last-error.log" | tail -12 || true
    fail app-startup
}
echo HJ_START_MIGRATIONS
systemctl restart hj-app.service
wait_app
[[ $(psql_cmd -d hjapp -c "SELECT count(*) FROM users WHERE role='admin' AND email='admin@hj.local'") == 1 ]] || fail admin
[[ $(psql_cmd -d hjapp -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename LIKE 'hj_supplier_%'") -ge 4 ]] || fail missing-supplier
systemctl stop hj-app.service
rm -f -- "$etc/first.env"
psql_cmd -d hjapp <<EOF
INSERT INTO settings (key, value) VALUES
 ('registration_enabled','false'),
 ('site_name','Sub2API HJ'),
 ('frontend_url','$origin'),
 ('api_base_url','$origin')
ON CONFLICT (key) DO UPDATE SET value=EXCLUDED.value,updated_at=now();
EOF
systemctl start hj-app.service
wait_app
curl -qfsS --max-time 10 http://127.0.0.1:18082/api/v1/settings/public | python3 -c 'import sys,json; s=json.load(sys.stdin)["data"]; assert s["registration_enabled"] is False and s["site_name"]=="Sub2API HJ"; print("HJ_SETTINGS_OK")'
echo HJ_CONFIGURE_TUNNEL
if ! id hjaccess &>/dev/null; then
    useradd --system --no-create-home --home-dir /var/lib/hjaccess --shell /usr/sbin/nologin hjaccess
fi
[[ $(getent passwd hjaccess | cut -d: -f6) == /var/lib/hjaccess ]] || fail tunnel-home
install -d -m 0755 /var/lib/hjaccess /var/lib/hjaccess/.ssh
auth=/var/lib/hjaccess/.ssh/authorized_keys
entry='restrict,port-forwarding,permitopen="127.0.0.1:18082",permitlisten="127.0.0.1:1",command="/bin/false" '
if [[ -f $auth ]]; then
    [[ $(cat "$auth") == "$entry$accesskey" ]] || fail access-key-mismatch
else
    printf '%s%s\n' "$entry" "$accesskey" >"$auth"
    chmod 0644 "$auth"
fi
echo HJ_START_TLS
systemctl enable hj-edge.service >/dev/null
systemctl restart hj-edge.service
for n in $(seq 1 20); do
    if curl -qfs --connect-to __HJ_IPV4__:8443:127.0.0.1:8443 --max-time 6 -o /dev/null "$origin/health"; then
        echo HJ_HTTPS_OK
        break
    fi
    sleep 1
done
if ! curl -qfsS --connect-to __HJ_IPV4__:8443:127.0.0.1:8443 --max-time 8 -o /dev/null "$origin/health"; then
    journalctl -u hj-edge.service -n 12 --no-pager
    fail https
fi
systemctl enable --now hj-cert-refresh.timer >/dev/null
systemctl start hj-cert-refresh.service
for unit in hj-edge.service hj-app.service sub2link-ip.service postgresql@15-main.service redis-server.service hj-cert-refresh.timer; do
    systemctl is-active --quiet "$unit" || fail "inactive-unit $unit"
done
echo "HJ_TABLES $(psql_cmd -d hjapp -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename LIKE 'hj_supplier_%'")"
touch "$etc/complete"
echo HJ_READY
