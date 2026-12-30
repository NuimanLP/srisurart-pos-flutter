#!/usr/bin/env bash
# deploy-rehearsal.sh — the way a release reaches the shop, end to end, on a throwaway machine:
#
#   1. deploy the newest release of main that has its images on GHCR, with ITS OWN playbook and compose files
#   2. upgrade it to this checkout                       → its data is still there, and it sells
#   3. deploy a release that is healthy but broken       → refused by the smoke test, rolled back by
#      (login answers 500, worker crash-loops)             itself, the data untouched, and it sells
#   4. back up, destroy the host's stack and volumes, deploy on the empty host, restore
#                                                        → every row, image and photo is back
#
# Everything is the real thing: pos-deploy.sh, deploy.yml, the compose files, backup-db.sh,
# restore-db.sh. Three differences, all needed because this release is not on GitHub/GHCR yet:
# pos-deploy fetches from a local clone; the new release's vm.override.yml says `pull_policy: never`
# (its images exist only here); the web image is the live release's, retagged (Flutter CI tests that
# half). Monitoring is off: monitoring-alerting.test.sh boots it.
#
# 🔴 Destroys /opt/pos and every srisurart-pos volume of the machine it runs on. It refuses to start
# unless REHEARSAL_THROWAWAY_HOST=yes and neither exists yet.
#
# Needs: root, systemd, docker + compose, ansible-core, git, curl, jq, openssl, python3, 127.0.0.1:80/443 free, and the
# full git history. SERVER_IMAGE = an image built from this checkout (built here when unset).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SERVER=ghcr.io/nuimanlp/srisurart-pos-server
WEB=ghcr.io/nuimanlp/srisurart-pos-web
APP=/opt/pos
WORK=/srv/rehearsal

step() { echo; echo "=== [$((SECONDS / 60))m$((SECONDS % 60))s] $*"; }
die() { echo "::error::rehearsal: $*"; exit 1; }

[[ "${REHEARSAL_THROWAWAY_HOST:-}" == yes ]] || die "refusing to run: set REHEARSAL_THROWAWAY_HOST=yes on a machine you can lose"
[[ "$(id -u)" == 0 ]] || die "must run as root"
[[ ! -e "$APP" ]] || die "$APP exists: this is not a throwaway machine"
[[ -z "$(docker volume ls -q --filter name=srisurart-pos_)" ]] || die "srisurart-pos volumes exist: this is not a throwaway machine"

git config --global --add safe.directory '*'
mkdir -p "$WORK"

# ── the live release and the two that follow it ───────────────────────────────────────────────────
step "images and git history"
pull() { for _ in 1 2 3; do docker pull -q "$1" && return 0; sleep 5; done; die "could not pull $1"; }
# For some 20 minutes after a merge the head of main has no images yet, and a docs commit never gets any.
LIVE=
for sha in $(git -C "$REPO" rev-list --first-parent --max-count 10 origin/main); do
  if docker manifest inspect "$SERVER:$sha" >/dev/null && docker manifest inspect "$WEB:$sha" >/dev/null; then
    LIVE="$sha"
    break
  fi
  echo "no server and web image for $sha"
done
[[ -n "$LIVE" ]] || die "none of the last 10 commits on main has a server and a web image"
echo "starting from $(git -C "$REPO" log -1 --format='%H %s' "$LIVE")"
pull "$SERVER:$LIVE"
pull "$WEB:$LIVE"
if [[ -z "${SERVER_IMAGE:-}" ]]; then
  SERVER_IMAGE=rehearsal-server:new
  docker build -q -t "$SERVER_IMAGE" "$REPO/server"
fi

git clone --quiet --bare --no-hardlinks "$REPO" "$WORK/origin.git"
git -C "$WORK/origin.git" fetch --quiet "$REPO" "$LIVE"
git clone --quiet --no-checkout "$WORK/origin.git" "$WORK/tree"
cd "$WORK/tree"
git config user.name rehearsal
git config user.email rehearsal@example.invalid
git checkout --quiet --detach "$(git -C "$REPO" rev-parse HEAD)"
sed -i -E 's#^( +)(image: ghcr\.io/.*)$#\1\2\n\1pull_policy: never#' deploy/compose/vm.override.yml
git add -A
# A release is a merge commit on main whose first parent is the live one.
NEW=$(git commit-tree "$(git write-tree)" -p "$LIVE" -p "$(git -C "$REPO" rev-parse HEAD)" -m "release under test")
BROKEN=$(git commit-tree "$NEW^{tree}" -p "$NEW" -m "healthy but broken")
git push --quiet --force origin "$BROKEN:refs/heads/main"

docker tag "$SERVER_IMAGE" "$SERVER:$NEW"
docker tag "$WEB:$LIVE" "$WEB:$NEW"
docker tag "$WEB:$LIVE" "$WEB:$BROKEN"
docker build -q -t "$SERVER:$BROKEN" - <<DOCKERFILE
FROM $SERVER:$NEW
RUN printf '\n%s\n' 'AuthService.prototype.login = async () => { throw new Error("rehearsal"); };' >> dist/auth/auth.service.js \
 && echo 'process.exit(1);' > dist/worker.js
DOCKERFILE

# ── the host, as provision.yml and setup-mob04-runner.sh leave it ─────────────────────────────────
step "host"
# Some GitHub runners have a proxy of their own on 127.0.0.2:443, and "443:443" asks for port 443 of every
# address: nginx could not start (seen 2026-12-29). So on this machine "every address" is 127.0.0.1.
[[ ! -e /etc/docker/daemon.json ]] || cp /etc/docker/daemon.json "$WORK/daemon.json"
[[ -s "$WORK/daemon.json" ]] || echo '{}' > "$WORK/daemon.json"
jq '."default-network-opts".bridge."com.docker.network.bridge.host_binding_ipv4" = "127.0.0.1"' \
  "$WORK/daemon.json" > /etc/docker/daemon.json
systemctl restart docker
getent group docker >/dev/null || groupadd docker
id deploy >/dev/null 2>&1 || useradd --create-home --shell /bin/bash deploy
usermod -aG docker deploy
chgrp docker /var/run/docker.sock
chown -R deploy "$WORK"
sed -e "s#^readonly REPO_URL=.*#readonly REPO_URL=$WORK/origin.git#" \
  "$REPO/deploy/scripts/pos-deploy.sh" > /usr/local/bin/pos-deploy
grep -qF "REPO_URL=$WORK/origin.git" /usr/local/bin/pos-deploy || die "pos-deploy.sh no longer has a REPO_URL line to point at the local clone"
chmod 0755 /usr/local/bin/pos-deploy

secret() { openssl rand -hex 16; }
PLATFORM_PASSWORD=$(secret)
OWNER_PASSWORD=$(secret)
export PLATFORM_PASSWORD OWNER_PASSWORD
openssl genrsa -out "$WORK/jwt.key" 2048 2>/dev/null
# Every key the live hosts have. A release that needs one more stops here, as it would there.
{
  for key in POSTGRES_PASSWORD POS_APP_PASSWORD REDIS_PASSWORD ETCD_ROOT_PASSWORD JWT_PLATFORM_SECRET \
    BULL_BOARD_PASSWORD K6_REMOTE_WRITE_BASIC_AUTH_PASSWORD; do
    echo "$key=$(secret)"
  done
  echo "K6_REMOTE_WRITE_BASIC_AUTH_USER=k6"
  echo "PLATFORM_ADMINS=rehearsal:$PLATFORM_PASSWORD"
  echo "JWT_PRIVATE_KEY=\"$(cat "$WORK/jwt.key")\""
  echo "JWT_PUBLIC_KEYS=\"$(openssl rsa -in "$WORK/jwt.key" -pubout 2>/dev/null)\""
} > "$WORK/env"

new_host() { # an empty /opt/pos: what provision.yml creates
  mkdir -p "$APP/scripts" "$APP/backups"
  cp "$WORK/env" "$APP/.env"
  cp "$REPO/deploy/scripts/backup-db.sh" "$REPO/deploy/scripts/restore-db.sh" "$APP/scripts/"
  chown -R deploy "$APP"
}
as_deploy() { sudo -u deploy env "PATH=$PATH" HOME=/home/deploy "$@"; }
compose() { (cd "$APP" && IMAGE_TAG="$(cat .current_sha)" docker compose -f docker-compose.yml -f vm.override.yml "$@"); }

pos_deploy() { # <auto|manual> <sha> [VAR=value ...]; the log is $WORK/deploy.log
  local mode="$1" sha="$2" rc=0
  shift 2
  # 10 s instead of 30: every deploy here waits for it, and the broken worker exits at once.
  as_deploy ENABLE_MONITORING=false SMOKE_SETTLE_SECONDS=10 "$@" /usr/local/bin/pos-deploy "$mode" "$sha" > "$WORK/deploy.log" 2>&1 || rc=$?
  return "$rc"
}
must_deploy() {
  local rc=0
  pos_deploy "$@" || rc=$?
  if [[ "$rc" != 0 ]] && grep -q 'address already in use' "$WORK/deploy.log"; then
    echo "who has the port:"
    ss -ltnp '( sport = :80 or sport = :443 )'
  fi
  if [[ "$rc" != 0 ]]; then
    # The log ends with the rollback, a whole playbook of its own: say first which task failed.
    echo "what failed:"
    grep -B 2 -A 15 -E '^(fatal|failed): |::error::' "$WORK/deploy.log" | cut -c 1-3000 | head -n 120 || true
    tail -n 80 "$WORK/deploy.log"
    die "deploying $2 failed"
  fi
  [[ "$(cat "$APP/.current_sha")" == "$2" ]] || { tail -n 80 "$WORK/deploy.log"; die ".current_sha is not $2"; }
}
shop() { # <seed|sell>
  compose exec -T -e ACTION="$1" -e PLATFORM_PASSWORD -e OWNER_PASSWORD -e DEVICE_TOKEN api-1 \
    node --input-type=module - < "$REPO/deploy/scripts/test/deploy-rehearsal.mjs"
}

# One line per table (rows + checksum of every row), the sums a shop would check by hand, and the
# checksum of every stored file. platform_admins is left out: the API re-reads it from .env at boot.
fingerprint() {
  compose exec -T postgres psql -U postgres -d pos -tAq -v ON_ERROR_STOP=1 <<'SQL'
SELECT format('SELECT %L || count(*) || '' rows '' || coalesce(md5(string_agg(t::text, '','' ORDER BY t::text)), ''-'') FROM %I t',
              'table ' || tablename || ': ', tablename)
  FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'platform_admins' ORDER BY tablename \gexec
SQL
  sums
  local dir
  for dir in product-images sale-photos; do
    compose exec -T worker sh -c "cd /app/$dir && find . -type f | sort | xargs -r sha256sum" | sed "s#^#$dir #"
  done
}
sums() {
  compose exec -T postgres psql -U postgres -d pos -tAq -v ON_ERROR_STOP=1 <<'SQL'
SELECT 'sales ' || count(*) || ' = ' || sum(total) FROM sales;
SELECT 'lines ' || count(*) || ' qty ' || sum(qty) FROM sale_items;
SELECT 'stock ' || count(*) || ' = ' || sum(stock) FROM products;
SELECT 'customers ' || count(*) || ' mechanics ' || (SELECT count(*) || ' credit ' || sum(credit_balance) FROM mechanics) FROM customers;
SQL
}
same() { # <what> <file before> <file after>
  diff "$2" "$3" || die "$1: the shop's data changed"
  echo "$1: identical ($(wc -l < "$3") lines)"
}

# ── 1 ─────────────────────────────────────────────────────────────────────────────────────────────
step "1. deploy the live release $LIVE on an empty host"
new_host
must_deploy manual "$LIVE"
compose cp "$REPO/frontend/test/fixtures/synthetic_snapshot_small.json" api-1:/tmp/snapshot.json 2>/dev/null
DEVICE_TOKEN=$(shop seed | tail -n 1)
export DEVICE_TOKEN
for dir in product-images sale-photos; do
  head -c 4096 /dev/urandom | compose exec -T worker sh -c "mkdir -p /app/$dir/shop && cat > /app/$dir/shop/one.webp"
done
sums | tee "$WORK/sums.live"
grep -Eq '^sales [1-9]' "$WORK/sums.live" || die "the seed left no sales, so nothing below would prove anything"

# ── 2 ─────────────────────────────────────────────────────────────────────────────────────────────
step "2. upgrade to this checkout"
must_deploy auto "$NEW"
sums > "$WORK/sums.new"
same "after the upgrade" "$WORK/sums.live" "$WORK/sums.new"
shop sell

# ── 3 ─────────────────────────────────────────────────────────────────────────────────────────────
step "3. a release that is healthy but broken"
fingerprint > "$WORK/before"
if pos_deploy auto "$BROKEN" SMOKE_GIVE_UP_SECONDS=0 SMOKE_PAUSE_SECONDS=5; then # still three rounds
  tail -n 40 "$WORK/deploy.log"
  die "a release with a dead worker and a broken login was accepted"
fi
grep -oE 'SMOKE: [^"\\]*' "$WORK/deploy.log" | sort -u
for want in 'login of an unknown user answered HTTP 500' 'SMOKE: worker ' "rolled back to $NEW"; do
  grep -qF "$want" "$WORK/deploy.log" || { tail -n 80 "$WORK/deploy.log"; die "the deploy log does not say '$want'"; }
done
[[ "$(cat "$APP/.current_sha")" == "$NEW" ]] || die ".current_sha is not the release rolled back to"
fingerprint > "$WORK/after"
same "after the rollback" "$WORK/before" "$WORK/after"
IMAGE_TAG="$NEW" SMOKE_SETTLE_SECONDS=10 "$REPO/deploy/scripts/post-deploy-smoke.sh" || die "the release rolled back to does not work"
shop sell

# ── 4 ─────────────────────────────────────────────────────────────────────────────────────────────
step "4. back up, lose the host, restore"
fingerprint > "$WORK/before"
as_deploy "$APP/scripts/backup-db.sh" "$APP/backups" > "$WORK/backup.log" 2>&1 || { cat "$WORK/backup.log"; die "backup-db.sh failed"; }
cp -a "$APP/backups" "$WORK/backups"
compose down --volumes --timeout 5 > /dev/null 2>&1
rm -rf "$APP"
[[ -z "$(docker volume ls -q --filter name=srisurart-pos_)" ]] || die "volumes survived the disaster"

new_host
must_deploy manual "$NEW"
[[ "$(compose exec -T postgres psql -U postgres -d pos -tAc 'SELECT count(*) FROM tenants')" == 0 ]] || die "the new host is not empty"
cp -a "$WORK/backups/." "$APP/backups/"
dump=$(ls "$APP"/backups/pos_backup_*.sql.gz)
as_deploy "$APP/scripts/restore-db.sh" "$dump" > "$WORK/restore.log" 2>&1 || { cat "$WORK/restore.log"; die "restore-db.sh failed"; }
IMAGE_TAG="$NEW" SMOKE_SETTLE_SECONDS=10 "$REPO/deploy/scripts/post-deploy-smoke.sh" || die "the restored shop does not work"
fingerprint > "$WORK/after"
same "after the restore" "$WORK/before" "$WORK/after"
shop sell

step "rehearsal passed"
