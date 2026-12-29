#!/usr/bin/env bash
# pg-checksums.sh — data checksums for a Postgres that was created without them.
#
# With checksums Postgres notices a page the disk returned damaged; without them the damage is read as
# data and copied into the backups. They can only be switched while Postgres is stopped, so the POS is
# down for the run (seconds for this database; `check` prints the size and an estimate).
# A new host needs none of this: docker-compose.yml creates its database with checksums.
#
# Usage, as `deploy` on the host:
#   ./pg-checksums.sh check   look only: on or off, size, estimate, is there a fresh backup
#   ./pg-checksums.sh on      switch on.  Undo: ./pg-checksums.sh off
#   ./pg-checksums.sh off     switch off
#
# Refuses without a backup younger than 60 minutes whose checksum is right: run backup-db.sh first.
# Whatever happens after the stop, Postgres and the app services that were running are started again.
# A run cut off half way leaves checksums off and the data as it was (pg_checksums writes the switch last).
#
# Environment: APP_DIR (default /opt/pos), BACKUP_MAX_AGE_MIN (default 60)
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/pos}"
BACKUP_MAX_AGE_MIN="${BACKUP_MAX_AGE_MIN:-60}"
PGDATA_DIR=/var/lib/postgresql/data
mode="${1:-}"
case "$mode" in check | on | off) ;; *) sed -n '9,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2 ;; esac
die() { echo "REFUSED: $*" >&2; exit 1; }

cd "$APP_DIR"
if [[ -z "${IMAGE_TAG:-}" && -f .current_sha ]]; then
  IMAGE_TAG="$(tr -d '[:space:]' <.current_sha)"
  export IMAGE_TAG
fi
COMPOSE_ARGS=(-f docker-compose.yml)
[[ ! -f vm.override.yml ]] || COMPOSE_ARGS+=(-f vm.override.yml)
dc() { docker compose "${COMPOSE_ARGS[@]}" "$@"; }
sql() { dc exec -T postgres psql -U postgres -d pos -XAtc "$1" | tr -d '\r'; }
# A one-off container on the same volume, as the user that owns the files.
offline() { dc run --rm --no-deps -T --user postgres --entrypoint "$1" postgres "${@:2}"; }

now="$(sql 'SHOW data_checksums')" || die "Postgres does not answer"
size_mb="$(sql 'SELECT (sum(pg_database_size(oid)) / 1048576)::int FROM pg_database')"
echo "data checksums: $now · databases: $size_mb MB · estimate: $((size_mb / 20 + 10)) s stopped (at 20 MB/s)"

backup="$(find backups -maxdepth 1 -name 'pos_backup_*.sql.gz' -mmin "-$BACKUP_MAX_AGE_MIN" | sort | tail -1)"
backup_ok=no
if [[ -n "$backup" ]] && gzip -t "$backup" && (cd backups && sha256sum --quiet -c "$(basename "$backup").sha256"); then
  backup_ok=yes
fi
echo "backup younger than $BACKUP_MAX_AGE_MIN min: ${backup:-none} (usable: $backup_ok)"

[[ "$mode" != check ]] || exit 0
if [[ "$now" == "$mode" ]]; then echo "already $mode — nothing to do"; exit 0; fi
[[ "$backup_ok" == yes ]] || die "no usable backup from the last $BACKUP_MAX_AGE_MIN minutes — run backup-db.sh first. Nothing was stopped."

running="$(dc ps --status running --services)"
apps=()
for svc in api-1 api-2 api-3 worker bull-board; do
  if grep -qx "$svc" <<<"$running"; then apps+=("$svc"); fi
done

# From here on the shop is down. A closed SSH window must not end the run between stop and start.
start_again() {
  local rc=$?
  trap - EXIT
  echo "Starting Postgres and ${apps[*]:-no app service}..."
  # `up`, not `start`, for the apps: see restore-db.sh (no migrate container on a deployed host).
  if ! dc up -d --no-deps --wait --wait-timeout 120 postgres ||
    { ((${#apps[@]})) && ! dc up -d --no-deps "${apps[@]}"; }; then
    echo "::error::start them by hand: cd $APP_DIR && IMAGE_TAG=${IMAGE_TAG:-} docker compose ${COMPOSE_ARGS[*]} up -d --no-deps postgres ${apps[*]:-}" >&2
    exit 1
  fi
  now="$(sql 'SHOW data_checksums')"
  echo "data checksums: $now, app stopped for $((SECONDS - t0)) s"
  if [[ "$now" != "$mode" ]]; then
    echo "::error::NOT switched $mode (exit $rc); the database runs as before" >&2
    exit 1
  fi
  exit 0
}
trap '' HUP
trap 'exit 130' INT TERM
trap start_again EXIT
t0=$SECONDS
((${#apps[@]} == 0)) || dc stop "${apps[@]}"
dc stop -t 60 postgres
state="$(offline pg_controldata "$PGDATA_DIR" | sed -n 's/^Database cluster state: *//p')"
[[ "$state" == "shut down" ]] || die "Postgres did not stop cleanly (state: ${state:-unknown})"
case "$mode" in
  on) offline pg_checksums --enable -D "$PGDATA_DIR" ;;
  off) offline pg_checksums --disable -D "$PGDATA_DIR" ;;
esac
