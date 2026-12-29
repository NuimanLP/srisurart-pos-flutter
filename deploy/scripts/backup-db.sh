#!/usr/bin/env bash
# backup-db.sh — Automated PostgreSQL database backup for Srisurart POS (Slice 23 / #288, ADR-0013, 08_PHASE2_SPEC.md §17).
#
# Generates a timestamped, gzip-compressed PostgreSQL cluster backup using `pg_dump --create`.
# Invariant (#213 / migration 1788652802131): Preserves `pos_app` role-in-database ceiling settings
# (statement_timeout = 25s, idle_in_transaction_session_timeout = 5s) so that after restore,
# DbModule.warnIfRoleTimeoutsDiffer logs zero warnings.
#
# Usage:
#   ./backup-db.sh [backup_dir]
#
# Environment variables:
#   APP_DIR              Application directory (default: /opt/pos, fallback to repo root/server)
#   BACKUP_DIR           Target backup directory (default: $APP_DIR/backups)
#   BACKUP_KEEP_DAYS     Number of days to keep local backups (default: 7)
#   BACKUP_SCHEDULE      1 = started by the hourly cron: the shop's clock (UTC+7, whatever zone the host
#                        is in) decides. 10:00 and 19:00 = full run; 08:00-18:00 = database only, kept
#                        2 days as <db>_backup_<ts>_hourly.sql.gz; any other hour = exit 0 at once.
#   POSTGRES_DB          Database name to dump (default: pos)
#   POSTGRES_USER        Superuser name for pg_dump (default: postgres)
#   PRODUCT_IMAGES_DIR   Product-images directory to archive when no compose nginx mounts the
#                        `product-images` volume (tests, a bare host). Unset on the VM.
#   BACKUP_VOLUMES       1 (default) = also archive the product-images and sale-photos volumes.
#                        0 = database dump only (the pre-migration dump deploy.yml takes before
#                        `migrate`: a migration changes the schema, never those files, so the
#                        archives would only slow the deploy down). Anything but 0 means 1.
#   BACKUP_PRE_MIGRATE_KEEP_DAYS  Days a nightly run keeps $APP_DIR/backups-pre-migrate dumps
#                        (default: 30; see "Pre-migrate dumps" near the end).
#   SALE_PHOTOS_DIR      Sale-photos directory to archive when no compose worker mounts the
#                        `sale-photos` volume (tests, a bare host). Unset on the VM.
#   BACKUP_TEXTFILE_DIR  node-exporter textfile directory for the backup freshness gauge
#                        (default: $APP_DIR/node-textfile, created by provision.yml). See the end.
#
# Product images (contract §2) and sale photo evidence (10_SALE_PHOTO_EVIDENCE.md §5.4) live in two
# volumes, not in Postgres. The files never change once written, so each is copied ONCE A MONTH:
# the first run of a calendar month (UTC) archives every file, later runs only the names not archived
# yet, as ${POSTGRES_DB}_images_<ts>.tar.gz / ${POSTGRES_DB}_sale_photos_<ts>.tar.gz (+ .sha256). No new
# file = no archive. A dump therefore needs every archive from the first of its month up to its own <ts>
# (restore-db.sh picks them), and archives are kept 32 days longer than dumps.
# 🔴 Only provision.yml (or a manual `install`) updates /opt/pos/scripts — a CD deploy does not.
#
# Offsite upload (#363 — the dump above never left the VM before this):
#   BACKUP_RCLONE_REMOTE  rclone remote:path to copy each backup to, e.g. "supabase-backup:pos-backups/mob04".
#                         Unset by default = offsite upload DISABLED. rclone (not this script) is the
#                         pluggable part: the same `rclone copyto` call works against Supabase Storage,
#                         any S3-compatible bucket, or SFTP to a lab machine — whichever the owner
#                         configures as this remote in rclone.conf (#363 AC1, still an owner decision).
#   BACKUP_RCLONE_CONFIG  Path to rclone's config file holding the remote's credentials. Must live
#                         outside this repo (default: rclone's own lookup, $HOME/.config/rclone/rclone.conf).
#   BACKUP_RCLONE_KEEP_DAYS  Days to keep copies AT THE REMOTE (unset/empty = never delete there).
#                         Integer >= 7. Files older than that (photo archives: + 32 days) whose
#                         names are this script's own (<db>_backup_* / _images_* / _sale_photos_*, incl.
#                         .sha256) are deleted from the remote folder's top level -- nothing else. Also
#                         after a FAILED upload: a full remote is what makes uploads fail, and it was
#                         never emptied. Never when the remote holds fewer than 3 newer dumps, or when
#                         this dump holds no shop. On Google Drive "deleted" = moved to the trash, which
#                         Google empties after 30 days: until then it still counts against the quota.
#                         A failed delete warns; it never fails a backup.
#   Any of these may instead be a line in $APP_DIR/.env (read, never sourced); the environment wins.
#                         Never commit this file. See docs/Backend_design/07_CICD_DEPLOY.md §7a.
#
# Offsite upload is OPTIONAL, but never optional-and-silent (owner decision, 2026-09-21):
#   * BACKUP_RCLONE_REMOTE unset/empty  -> offsite is DISABLED. The local dump, checksum and prune
#     run exactly as they did before #363, one `::warning::` line says offsite upload is off, and
#     the script EXITS 0. The nightly cron on mob04 is in this state until the owner picks a
#     destination, and a nightly job that fails every night until then trains everyone to ignore
#     backup-cron.log — which is worse than the honest warning.
#   * BACKUP_RCLONE_REMOTE set, but `rclone` missing / BACKUP_RCLONE_CONFIG missing / `copyto`
#     fails -> loud `::error::` and a NON-ZERO exit. A destination that was configured and then
#     silently failed is the exact bug #363 exists for; do not soften this half.
# Either way the local .sql.gz/.sha256 are produced and kept.
# While offsite is unconfigured, local pruning below is unchanged (age-based, as before this ticket)
# so an indefinitely-long "not configured yet" period does not fill the disk. Once BACKUP_RCLONE_REMOTE
# is set, pruning switches to only removing backups with a confirmed `.uploaded` marker, so a local
# copy is never deleted before its offsite copy is confirmed to exist.
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/pos}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [[ ! -d "$APP_DIR" && -d "$REPO_ROOT/server" ]]; then
  APP_DIR="$REPO_ROOT/server"
fi

BACKUP_DIR="${1:-${BACKUP_DIR:-$APP_DIR/backups}}"
BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-7}"
POSTGRES_DB="${POSTGRES_DB:-pos}"
POSTGRES_USER="${POSTGRES_USER:-postgres}"

# The offsite pair may also come from $APP_DIR/.env (per host; provision.yml rewrites it from the
# owner's own copy, so it survives re-provisioning — a value baked into the cron line would vanish
# the first time provision.yml ran without it). The environment wins, *including an explicit
# empty value*: deploy.yml's pre-migrate dump passes BACKUP_RCLONE_REMOTE="" so it never uploads.
# Only these three keys are read (never sourced), and their values are never printed. The stack has
# no `env_file:`, so a key here reaches no container.
if [[ -z "${BACKUP_RCLONE_REMOTE+set}" && -f "$APP_DIR/.env" ]]; then
  for key in BACKUP_RCLONE_REMOTE BACKUP_RCLONE_CONFIG BACKUP_RCLONE_KEEP_DAYS; do
    [[ -z "${!key+set}" ]] || continue
    line="$(grep -m1 -E "^${key}=" "$APP_DIR/.env" || true)"
    [[ -n "$line" ]] || continue
    value="${line#*=}"
    value="${value%\"}"; value="${value#\"}"
    printf -v "$key" '%s' "$value"
  done
  unset key line value
fi

HOURLY=""
if [[ "${BACKUP_SCHEDULE:-0}" == 1 ]]; then
  case $(((10#$(date -u +%H) + 7) % 24)) in
    10 | 19) ;;
    8 | 9 | 1[1-8]) HOURLY=_hourly BACKUP_VOLUMES=0 ;;
    *) exit 0 ;;
  esac
fi

mkdir -p "$BACKUP_DIR"
chmod 0700 "$BACKUP_DIR"

TIMESTAMP="$(date -u +%Y%m%d_%H%M%SZ)"
BACKUP_FILE="$BACKUP_DIR/${POSTGRES_DB}_backup_${TIMESTAMP}${HOURLY}.sql.gz"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"

# Determine compose files if running under docker compose
COMPOSE_ARGS=()
if [[ -f "$APP_DIR/docker-compose.yml" ]]; then
  COMPOSE_ARGS+=(-f "$APP_DIR/docker-compose.yml")
elif [[ -f "$REPO_ROOT/server/docker-compose.yml" ]]; then
  COMPOSE_ARGS+=(-f "$REPO_ROOT/server/docker-compose.yml")
fi

if [[ -f "$APP_DIR/vm.override.yml" ]]; then
  COMPOSE_ARGS+=(-f "$APP_DIR/vm.override.yml")
elif [[ -f "$REPO_ROOT/deploy/compose/vm.override.yml" ]]; then
  COMPOSE_ARGS+=(-f "$REPO_ROOT/deploy/compose/vm.override.yml")
fi

# vm.override.yml pins every image to ${IMAGE_TAG:?IMAGE_TAG is required}, but /opt/pos/.env never
# carries IMAGE_TAG by design (ticket-336) -- only /opt/pos/.current_sha does. Without this, any
# `docker compose ...` call below fails interpolation before it can even list services. Resolve it
# from .current_sha so the nightly cron (which sets no IMAGE_TAG) doesn't fail every night.
USES_VM_OVERRIDE=false
for arg in "${COMPOSE_ARGS[@]}"; do
  case "$arg" in
    */vm.override.yml) USES_VM_OVERRIDE=true ;;
  esac
done

if [[ -z "${IMAGE_TAG:-}" && -f "$APP_DIR/.current_sha" ]]; then
  IMAGE_TAG="$(tr -d '[:space:]' < "$APP_DIR/.current_sha")"
  if [[ -n "$IMAGE_TAG" ]]; then
    export IMAGE_TAG
    echo "IMAGE_TAG was unset; resolved from $APP_DIR/.current_sha: $IMAGE_TAG"
  fi
fi

if $USES_VM_OVERRIDE && [[ -z "${IMAGE_TAG:-}" ]]; then
  echo "::error::IMAGE_TAG is required by deploy/compose/vm.override.yml but is unset, and $APP_DIR/.current_sha is missing or empty. Set IMAGE_TAG (e.g. IMAGE_TAG=\$(cat $APP_DIR/.current_sha)) before running this script -- refusing to silently fall back to a local pg_dump on a VM." >&2
  exit 1
fi

echo "=== Srisurart POS Database Backup ==="
echo "  Timestamp:    $TIMESTAMP"
echo "  Target File:  $BACKUP_FILE"
echo "  Database:     $POSTGRES_DB"

exec_pg_dump() {
  if command -v docker >/dev/null 2>&1 && [[ ${#COMPOSE_ARGS[@]} -gt 0 ]]; then
    local services
    # Capture stdout+stderr and check the exit status explicitly (not via a pipeline, which used
    # to discard compose's own error -- e.g. a missing IMAGE_TAG -- and fall through to the
    # misleading "neither container nor pg_dump found" message below).
    if services="$(docker compose "${COMPOSE_ARGS[@]}" ps --services 2>&1)"; then
      if grep -q postgres <<<"$services"; then
        docker compose "${COMPOSE_ARGS[@]}" exec -T postgres pg_dump -U "$POSTGRES_USER" --create --clean --if-exists "$POSTGRES_DB"
        return
      fi
    else
      echo "::error::docker compose could not resolve the compose configuration (docker compose ${COMPOSE_ARGS[*]} ps --services):" >&2
      echo "$services" >&2
      exit 1
    fi
  fi
  if command -v pg_dump >/dev/null 2>&1; then
    pg_dump -U "$POSTGRES_USER" --create --clean --if-exists "$POSTGRES_DB"
  else
    echo "::error::Neither active docker compose postgres container nor local pg_dump command found." >&2
    exit 1
  fi
}

# Dump into "$BACKUP_FILE.partial" and rename only once the whole pipeline succeeded. Redirecting
# straight into $BACKUP_FILE created a ~20-byte empty gzip whenever pg_dump failed (seen on mob04,
# 2026-09-29): it passes `gzip -t`, has no .uploaded marker, and prune would keep it forever once
# offsite is on. `.partial` matches no upload glob; prune removes stale ones by age (SIGKILL case).
PARTIAL_FILE="${BACKUP_FILE}.partial"
# The product-images archive below uses the same `.partial` + `mv` pattern.
IMAGES_FILE="$BACKUP_DIR/${POSTGRES_DB}_images_${TIMESTAMP}.tar.gz"
IMAGES_CHECKSUM="${IMAGES_FILE}.sha256"
IMAGES_PARTIAL="${IMAGES_FILE}.partial"
# Sale photo evidence (10_SALE_PHOTO_EVIDENCE.md §5.4): its own volume, its own archive.
SALE_PHOTOS_FILE="$BACKUP_DIR/${POSTGRES_DB}_sale_photos_${TIMESTAMP}.tar.gz"
SALE_PHOTOS_CHECKSUM="${SALE_PHOTOS_FILE}.sha256"
SALE_PHOTOS_PARTIAL="${SALE_PHOTOS_FILE}.partial"
trap 'rm -f "$PARTIAL_FILE" "$IMAGES_PARTIAL" "$SALE_PHOTOS_PARTIAL"' EXIT

echo "Dumping database and appending role ceiling configuration (#213)..."
(
  # 1. Full schema, tables, sequences, data, and constraints
  exec_pg_dump

  # 2. Append role-in-database ceiling settings (#213 / migration 1788652802131)
  # Plain pg_dump does not carry entries from cluster-wide pg_db_role_setting.
  # Appending this ensures any restore directly satisfies DbModule's boot check.
  cat << 'EOF'

-- Role-in-database ceiling settings (#213 / migration 1788652802131)
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pos_app') THEN
    EXECUTE format('ALTER ROLE pos_app IN DATABASE %I SET statement_timeout = %L', current_database(), '25s');
    EXECUTE format('ALTER ROLE pos_app IN DATABASE %I SET idle_in_transaction_session_timeout = %L', current_database(), '5s');
  END IF;
END $$;
EOF
) | gzip -9 > "$PARTIAL_FILE"   # pipefail + set -e: a failed dump aborts here, the trap removes the partial
mv "$PARTIAL_FILE" "$BACKUP_FILE"

# Set strict permissions
chmod 0600 "$BACKUP_FILE"

echo "Calculating SHA256 checksum..."
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$BACKUP_DIR" && sha256sum "$(basename "$BACKUP_FILE")" > "$(basename "$CHECKSUM_FILE")")
elif command -v shasum >/dev/null 2>&1; then
  (cd "$BACKUP_DIR" && shasum -a 256 "$(basename "$BACKUP_FILE")" > "$(basename "$CHECKSUM_FILE")")
fi
if [[ -f "$CHECKSUM_FILE" ]]; then
  chmod 0600 "$CHECKSUM_FILE"
fi

# ls -lh is read only for the human-readable size of one file this script just wrote.
# shellcheck disable=SC2012
BACKUP_SIZE="$(ls -lh "$BACKUP_FILE" | awk '{print $5}')"
echo "  -> Backup created successfully ($BACKUP_SIZE)."

# What is IN the dump, counted from the file itself: a dump of an empty database is a perfectly good
# gzip, and used to be reported (and to push out the good copies) like any other.
ROWS="$(gzip -dc "$BACKUP_FILE" | awk '
  BEGIN { n["tenants"] = n["products"] = n["sales"] = 0 }
  t != "" { if ($0 == "\\.") t = ""; else n[t]++; next }
  /^COPY public\.(tenants|products|sales) / { t = substr($2, 8) }
  END { for (t in n) print t, n[t] }' | sort)"
echo "  -> Rows in the dump: $(paste -sd, - <<<"$ROWS")"
DUMP_HAS_SHOP=true
if grep -qx 'tenants 0' <<<"$ROWS"; then
  DUMP_HAS_SHOP=false
  echo "::warning::This dump holds NO SHOP (0 tenants). It is kept, and no older backup is deleted by this run." >&2
fi

# --- Product images (contract §2) -------------------------------------------------------------
# The images live in the `product-images` volume, not in Postgres, so pg_dump above does not
# carry them. Archived read-only through the nginx container (which mounts the volume `:ro` at
# /srv/product-images) as a tar.gz with its own sha256 sidecar; same `.partial` + `mv` and the same
# prune/offsite rules as the dump. Outside compose (tests, a bare host) PRODUCT_IMAGES_DIR names
# the directory instead.
#   * no volume to archive (no nginx service mounting it yet, no PRODUCT_IMAGES_DIR) -> one
#     `::warning::`, no archive, the run still exits 0 — a host whose deploy predates images.
#   * an archive that was attempted and failed -> loud `::error::` and a NON-ZERO exit at the end
#     (the dump above is kept either way).
#
# --- Sale photos (10_SALE_PHOTO_EVIDENCE.md §5.4) ----------------------------------------------
# Same rules for the `sale-photos` volume, read through the worker container (nginx never mounts
# it — the photos are private) at /app/sale-photos, or SALE_PHOTOS_DIR outside compose. One
# difference: when compose lists the worker but `exec` into it fails, that is a FAILED archive
# (`::error::`, non-zero exit), not "no volume" — every deploy since the sale-photos release has
# that mount, so an unreachable worker means the photos were not backed up.
#
# volume_source <service> <mount> <dir> <strict>: docker | dir | none | unreachable
# (`unreachable` only when strict = 1: the service is listed but `exec … test -d` failed)
volume_source() {
  if command -v docker >/dev/null 2>&1 && [[ ${#COMPOSE_ARGS[@]} -gt 0 ]]; then
    local services
    services="$(docker compose "${COMPOSE_ARGS[@]}" ps --services 2>/dev/null || true)"
    if grep -qx "$1" <<<"$services"; then
      if docker compose "${COMPOSE_ARGS[@]}" exec -T "$1" test -d "$2" >/dev/null 2>&1; then
        echo docker
        return
      fi
      if [[ "$4" == 1 ]]; then
        echo unreachable
        return
      fi
    fi
  fi
  if [[ -n "$3" && -d "$3" ]]; then
    echo dir
    return
  fi
  echo none
}

# volume_files <source> <service> <mount> <dir>: every file as ./<path>, sorted (no upload in progress)
volume_files() {
  {
    case "$1" in
      docker) docker compose "${COMPOSE_ARGS[@]}" exec -T "$2" find "$3" -type f ;;
      dir) find "$4" -type f ;;
    esac
  } | awk -v root="$([[ "$1" == docker ]] && echo "$3" || echo "$4")" \
    '!/\.tmp$/ { print "." substr($0, length(root) + 1) }' | LC_ALL=C sort
}

# volume_tar <source> <service> <mount> <dir>: the files named on stdin
volume_tar() {
  case "$1" in
    docker) docker compose "${COMPOSE_ARGS[@]}" exec -T "$2" tar -cf - -C "$3" -T - ;;
    dir) tar -cf - -C "$4" -T - ;;
  esac
}

# archive_volume <label> <volume> <service> <mount> <dir env name> <dir> <file> <checksum> <partial> <strict>
# Sets ARCHIVE_STATE to absent | ok | failed. <list> = the month's names archived so far; its first
# line names the archive that started it, so a month whose first archive is gone starts again in full.
archive_volume() {
  local label="$1" volume="$2" service="$3" mount="$4" dir_name="$5" dir="$6"
  local file="$7" checksum="$8" partial="$9" strict="${10}" src list first all new
  ARCHIVE_STATE=absent
  src="$(volume_source "$service" "$mount" "$dir" "$strict")"
  if [[ "$src" == none ]]; then
    echo "::warning::No ${volume} volume to archive (no running ${service} service mounting ${mount}, and ${dir_name} unset) — this backup has no ${label}." >&2
    return
  fi
  if [[ "$src" == unreachable ]]; then
    ARCHIVE_STATE=failed
    echo "::error::${label^^} ARCHIVE FAILED (compose lists the ${service} service but exec into it to read ${mount} failed) — this run's database dump is kept, but the ${label} are not backed up." >&2
    return
  fi
  list="${file%_"$TIMESTAMP".tar.gz}_${TIMESTAMP:0:6}.list"
  first="$(basename "$file")"
  if [[ -f "$list" ]] && first="$(head -n1 "$list")" && [[ ! -f "$BACKUP_DIR/$first" ]]; then
    rm -f "$list"
    first="$(basename "$file")"
  fi
  if ! all="$(volume_files "$src" "$service" "$mount" "$dir")"; then
    ARCHIVE_STATE=failed
    echo "::error::${label^^} ARCHIVE FAILED ($src: the files could not be listed) — this run's database dump is kept, but the ${label} are not backed up." >&2
    return
  fi
  new="$all"
  if [[ -f "$list" ]]; then new="$(LC_ALL=C comm -23 <(printf '%s\n' "$all") <(tail -n +2 "$list" | LC_ALL=C sort))"; fi
  if [[ -z "$new" ]]; then
    ARCHIVE_STATE=ok
    echo "No new ${label} since the last archive."
    return
  fi
  echo "Archiving ${label} ($src): $(wc -l <<<"$new" | tr -d ' ') new file(s)..."
  # WebP is already compressed: gzip -1 costs little and the archive is still a tar.gz.
  if volume_tar "$src" "$service" "$mount" "$dir" <<<"$new" | gzip -1 > "$partial"; then
    mv "$partial" "$file"
    { echo "$first"; [[ ! -f "$list" ]] || tail -n +2 "$list"; echo "$new"; } >"$list.tmp"
    mv "$list.tmp" "$list"
    find "$BACKUP_DIR" -maxdepth 1 -name "$(basename "${list%_*}")_*.list" ! -name "$(basename "$list")" -exec rm -f {} +
    chmod 0600 "$file"
    if command -v sha256sum >/dev/null 2>&1; then
      (cd "$BACKUP_DIR" && sha256sum "$(basename "$file")" > "$(basename "$checksum")")
    elif command -v shasum >/dev/null 2>&1; then
      (cd "$BACKUP_DIR" && shasum -a 256 "$(basename "$file")" > "$(basename "$checksum")")
    fi
    if [[ -f "$checksum" ]]; then
      chmod 0600 "$checksum"
    fi
    ARCHIVE_STATE=ok
    # shellcheck disable=SC2012
    echo "  -> ${label} archived ($(ls -lh "$file" | awk '{print $5}'))."
  else
    rm -f "$partial"
    ARCHIVE_STATE=failed
    echo "::error::${label^^} ARCHIVE FAILED ($src) — this run's database dump is kept, but the ${label} are not backed up." >&2
  fi
}

IMAGES_STATE=absent
SALE_PHOTOS_STATE=absent
if [[ "${BACKUP_VOLUMES:-1}" == 0 ]]; then
  echo "BACKUP_VOLUMES=0: database dump only -- product images and sale photos are not archived by this run."
else
  archive_volume "product images" product-images nginx /srv/product-images PRODUCT_IMAGES_DIR \
    "${PRODUCT_IMAGES_DIR:-}" "$IMAGES_FILE" "$IMAGES_CHECKSUM" "$IMAGES_PARTIAL" 0
  IMAGES_STATE="$ARCHIVE_STATE"
  archive_volume "sale photos" sale-photos worker /app/sale-photos SALE_PHOTOS_DIR \
    "${SALE_PHOTOS_DIR:-}" "$SALE_PHOTOS_FILE" "$SALE_PHOTOS_CHECKSUM" "$SALE_PHOTOS_PARTIAL" 1
  SALE_PHOTOS_STATE="$ARCHIVE_STATE"
fi

# --- Offsite upload (#363) ---------------------------------------------------------------------
# Copies this run's backup + checksum off the VM via rclone. Never echoes rclone.conf or any
# credential value -- only $OFFSITE_LABEL below (the configured remote's name; the secret lives in
# rclone.conf) appears in output.
# What every message below is allowed to print instead of $BACKUP_RCLONE_REMOTE. A named remote
# ("supabase-backup:pos-backups/mob04" — the documented shape, §7a) is printed as-is, but rclone
# also accepts an on-the-fly connection string (":s3,access_key_id=…,secret_access_key=…:bucket"),
# which would put a secret in backup-cron.log. Keep only the part before the first comma.
OFFSITE_LABEL="${BACKUP_RCLONE_REMOTE:-}"
if [[ "$OFFSITE_LABEL" == *,* ]]; then
  OFFSITE_LABEL="${OFFSITE_LABEL%%,*},<redacted>"
fi

# Copies one file to $BACKUP_RCLONE_REMOTE using the module-level $RCLONE_ARGS (same pattern as
# $COMPOSE_ARGS above for exec_pg_dump). Used by offsite_upload() below.
copy_offsite() {
  local file="$1"
  if ! rclone "${RCLONE_ARGS[@]}" copyto "$file" "${BACKUP_RCLONE_REMOTE%/}/$(basename "$file")"; then
    echo "::error::OFFSITE BACKUP FAILED — rclone could not copy $(basename "$file") to '$OFFSITE_LABEL'." >&2
    return 1
  fi
}

RCLONE_READY=false
# Called only when BACKUP_RCLONE_REMOTE is non-empty (see the OFFSITE_STATE block below), so every
# return path here is a *configured* destination failing: all of them are loud and fail the run.
offsite_upload() {
  if ! command -v rclone >/dev/null 2>&1; then
    echo "::error::OFFSITE BACKUP FAILED — BACKUP_RCLONE_REMOTE is set to '$OFFSITE_LABEL' but the 'rclone' binary is not installed on this host." >&2
    return 1
  fi
  if [[ -n "${BACKUP_RCLONE_CONFIG:-}" && ! -f "$BACKUP_RCLONE_CONFIG" ]]; then
    echo "::error::OFFSITE BACKUP FAILED — BACKUP_RCLONE_CONFIG='$BACKUP_RCLONE_CONFIG' does not exist." >&2
    return 1
  fi
  RCLONE_ARGS=()
  if [[ -n "${BACKUP_RCLONE_CONFIG:-}" ]]; then
    RCLONE_ARGS+=(--config "$BACKUP_RCLONE_CONFIG")
  fi
  RCLONE_READY=true
  # This run's dump first, then its archives, then whatever an earlier run could not send: an archive
  # holds files no later one repeats, so a failed upload must be made good, not only reported.
  local f pending=("$BACKUP_FILE")
  while IFS= read -r f; do
    [[ -z "$f" || "$f" == "$BACKUP_FILE" || -f "$f.uploaded" ]] || pending+=("$f")
  done < <(find "$BACKUP_DIR" -maxdepth 1 -type f \( -name "${POSTGRES_DB}_backup_*.sql.gz" -o -name "${POSTGRES_DB}_images_*.tar.gz" \
    -o -name "${POSTGRES_DB}_sale_photos_*.tar.gz" \) -mtime -"$((BACKUP_KEEP_DAYS > 0 ? BACKUP_KEEP_DAYS : 7))" | sort -r)
  for f in "${pending[@]}"; do
    echo "Uploading $(basename "$f") to '$OFFSITE_LABEL'..."
    copy_offsite "$f" || return 1
    if [[ -f "$f.sha256" ]]; then copy_offsite "$f.sha256" || return 1; fi
    : >"$f.uploaded"
    chmod 0600 "$f.uploaded"
  done
  echo "  -> Offsite upload confirmed ($OFFSITE_LABEL)."
}

# disabled = not configured (exit 0) · ok = uploaded (exit 0) · failed = configured and broken (exit 1).
# "disabled" is reachable ONLY from an empty BACKUP_RCLONE_REMOTE; every other path goes through
# offsite_upload(), so a configured destination can never be skipped quietly.
if [[ -z "${BACKUP_RCLONE_REMOTE:-}" ]]; then
  OFFSITE_STATE=disabled
  echo "::warning::Offsite upload is disabled (BACKUP_RCLONE_REMOTE is not set) — this backup stays on this VM only. Set BACKUP_RCLONE_REMOTE/BACKUP_RCLONE_CONFIG to enable it (#363 AC1; docs/Backend_design/07_CICD_DEPLOY.md §7a)." >&2
elif offsite_upload; then
  OFFSITE_STATE=ok
else
  OFFSITE_STATE=failed
fi

# --- Remote retention (BACKUP_RCLONE_KEEP_DAYS) ------------------------------------------------
# After a failed upload too (a full Drive stays full otherwise), but only while the remote itself shows
# enough newer copies. Validate first: a typo must not turn into "delete everything older than 0 days".
PHOTO_EXTRA_DAYS=32 # a dump needs the archives since the first of its month
REMOTE_PRUNE_NOTE=""
remote_count() { # <days> <name glob>; prints how many such files the remote holds that are newer
  local names
  names="$(rclone "${RCLONE_ARGS[@]}" lsf "${BACKUP_RCLONE_REMOTE%/}" --max-depth 1 --max-age "$1d" --include "$2")" || return 1
  grep -c . <<<"$names" || true
}
remote_delete() { # <days> <name glob>...
  local days="$1" glob includes=()
  shift
  for glob in "$@"; do includes+=(--include "$glob"); done
  rclone "${RCLONE_ARGS[@]}" delete "${BACKUP_RCLONE_REMOTE%/}" --max-depth 1 --min-age "${days}d" "${includes[@]}"
}
remote_prune() { # <days>
  local dumps photos fresh
  dumps="$(remote_count "$1" "${POSTGRES_DB}_backup_*.sql.gz")" || return 1
  if ((dumps < 3)); then
    echo "::warning::'$OFFSITE_LABEL' holds only $dumps dump(s) of the last $1 days -- nothing was deleted there." >&2
    REMOTE_PRUNE_NOTE=" (remote retention skipped: too few newer copies)"
    return
  fi
  remote_delete "$1" "${POSTGRES_DB}_backup_*" || return 1
  remote_delete 2 "${POSTGRES_DB}_backup_*_hourly.sql.gz*" || return 1
  for photos in images sale_photos; do
    # Every month starts with a full archive, so one younger than a month means the old ones are superseded.
    fresh="$(remote_count "$PHOTO_EXTRA_DAYS" "${POSTGRES_DB}_${photos}_*.tar.gz")" || return 1
    if ((fresh > 0)); then
      remote_delete $(($1 + PHOTO_EXTRA_DAYS)) "${POSTGRES_DB}_${photos}_*" || return 1
    fi
  done
  REMOTE_PRUNE_NOTE=" (remote keeps $1 days)"
}
if [[ "$OFFSITE_STATE" != disabled && -z "$HOURLY" && "$RCLONE_READY" == true && -n "${BACKUP_RCLONE_KEEP_DAYS:-}" ]]; then
  if ! [[ "$BACKUP_RCLONE_KEEP_DAYS" =~ ^[0-9]+$ ]] || (( 10#$BACKUP_RCLONE_KEEP_DAYS < 7 )); then
    echo "::warning::BACKUP_RCLONE_KEEP_DAYS must be a whole number of days >= 7 -- nothing was deleted at '$OFFSITE_LABEL'." >&2
    REMOTE_PRUNE_NOTE=" (remote retention skipped: invalid BACKUP_RCLONE_KEEP_DAYS)"
  elif ! $DUMP_HAS_SHOP; then
    REMOTE_PRUNE_NOTE=" (remote retention skipped: this dump holds no shop)"
  else
    echo "Deleting copies older than $((10#$BACKUP_RCLONE_KEEP_DAYS)) days at '$OFFSITE_LABEL'..."
    if ! remote_prune "$((10#$BACKUP_RCLONE_KEEP_DAYS))"; then
      echo "::warning::REMOTE RETENTION FAILED -- old copies at '$OFFSITE_LABEL' were not deleted; the remote will keep growing until this is fixed." >&2
      REMOTE_PRUNE_NOTE=" (remote retention FAILED, see warning)"
    fi
  fi
fi

# <days> <name glob>: this script's own files past their age. With an offsite configured, a file goes only
# once its own offsite copy is confirmed (.uploaded), so a local copy is never the last one (#363).
prune_local() {
  local f
  while IFS= read -r -d '' f; do
    if [[ "$OFFSITE_STATE" != disabled && ! -f "$f.uploaded" ]]; then
      echo "::warning::Keeping $(basename "$f") past the $1-day retention window -- its offsite upload was never confirmed." >&2
    else
      rm -f "$f" "$f.sha256" "$f.uploaded"
    fi
  done < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name "$2" -mtime +"$1" -print0)
}
if [[ "$BACKUP_KEEP_DAYS" -gt 0 ]] && $DUMP_HAS_SHOP; then
  echo "Pruning backups older than $BACKUP_KEEP_DAYS days in $BACKUP_DIR..."
  prune_local "$BACKUP_KEEP_DAYS" "${POSTGRES_DB}_backup_*.sql.gz"
  prune_local 2 "${POSTGRES_DB}_backup_*_hourly.sql.gz"
  prune_local $((BACKUP_KEEP_DAYS + PHOTO_EXTRA_DAYS)) "${POSTGRES_DB}_images_*.tar.gz"
  prune_local $((BACKUP_KEEP_DAYS + PHOTO_EXTRA_DAYS)) "${POSTGRES_DB}_sale_photos_*.tar.gz"
  # Leftovers without their backup (sidecar, marker) and `.partial` files of a SIGKILL'd run.
  while IFS= read -r -d '' f; do
    case "$f" in
      *.partial) rm -f "$f" ;;
      *) [[ -f "${f%.*}" ]] || rm -f "$f" ;;
    esac
  done < <(find "$BACKUP_DIR" -maxdepth 1 -type f \( -name "${POSTGRES_DB}_*.gz.partial" -o -name "${POSTGRES_DB}_*.gz.sha256" \
    -o -name "${POSTGRES_DB}_*.gz.uploaded" \) -mtime +"$BACKUP_KEEP_DAYS" -print0)
fi

# --- Pre-migrate dumps (deploy.yml, BACKUP_VOLUMES=0) ------------------------------------------
# deploy.yml's pre-migrate run prunes its own directory, but only when a later deploy has a
# migration — months can pass between those, and the dumps hold customer data (PDPA). So the
# nightly run (never a BACKUP_VOLUMES=0 run, which already prunes that directory as its own
# BACKUP_DIR) also removes pre-migrate dumps older than BACKUP_PRE_MIGRATE_KEEP_DAYS (default 30):
# only that one sibling directory, only its top level (-maxdepth 1), only this script's file names.
PRE_MIGRATE_DIR="$APP_DIR/backups-pre-migrate"
PRE_MIGRATE_KEEP_DAYS="${BACKUP_PRE_MIGRATE_KEEP_DAYS:-30}"
if [[ "${BACKUP_VOLUMES:-1}" != 0 && "$PRE_MIGRATE_KEEP_DAYS" -gt 0 && -d "$PRE_MIGRATE_DIR" ]] &&
  [[ "$(cd "$PRE_MIGRATE_DIR" && pwd -P)" != "$(cd "$BACKUP_DIR" && pwd -P)" ]]; then
  echo "Pruning pre-migrate dumps older than $PRE_MIGRATE_KEEP_DAYS days in $PRE_MIGRATE_DIR..."
  find "$PRE_MIGRATE_DIR" -maxdepth 1 -type f \( -name "${POSTGRES_DB}_backup_*.sql.gz" -o -name "${POSTGRES_DB}_backup_*.sql.gz.sha256" -o -name "${POSTGRES_DB}_backup_*.sql.gz.uploaded" -o -name "${POSTGRES_DB}_backup_*.sql.gz.partial" \) -mtime +"$PRE_MIGRATE_KEEP_DAYS" -exec rm -f {} +
fi

# <file> <text>: one .prom file, tmp + mv, 0644
write_gauge() {
  local dir="${BACKUP_TEXTFILE_DIR:-$APP_DIR/node-textfile}" tmp
  if [[ ! -d "$dir" ]]; then
    echo "::warning::$dir does not exist -- the backup freshness gauge was not written, so Grafana's \"backup stale\" alert will fire. Re-run provision.yml (it creates the directory)." >&2
    return
  fi
  # The backup is already complete here: a gauge that cannot be written (directory not writable by
  # this user, disk full) must warn, never turn a good backup into a non-zero exit under `set -e`.
  if ! tmp="$(mktemp "$dir/.$1.XXXXXX" 2>/dev/null)"; then
    echo "::warning::cannot write in $dir -- the backup freshness gauge was not written, so Grafana's \"backup stale\" alert will fire. Re-run provision.yml (it owns the directory)." >&2
    return
  fi
  if ! { printf '%s\n' "$2" >"$tmp" && chmod 0644 "$tmp" && mv "$tmp" "$dir/$1"; }; then
    rm -f "$tmp"
    echo "::warning::writing $dir/$1 failed -- the gauge was not updated, so a Grafana backup alert may fire." >&2
  fi
}
# What the dump holds (rules "backup without a shop" and "backup lost rows"), for every scheduled run, also
# one whose upload failed. Not for the pre-migrate dump: an older script on the host would never refresh it.
if [[ "${BACKUP_VOLUMES:-1}" != 0 || -n "$HOURLY" ]]; then
  write_gauge pos_backup_rows.prom "# HELP pos_backup_rows Rows in the last database dump, counted in the file.
# TYPE pos_backup_rows gauge
$(awk '{ printf "pos_backup_rows{table=\"%s\"} %s\n", $1, $2 }' <<<"$ROWS")"
fi

if [[ "$IMAGES_STATE" == failed || "$SALE_PHOTOS_STATE" == failed ]]; then
  echo "=== Product images or sale photos NOT backed up -- see the ARCHIVE FAILED error above ==="
  exit 1
fi

# --- Backup freshness gauge (Grafana rule "backup stale", 07 §10) ------------------------------
# On a green run only (every exit-1 path above and below never reaches this), write
# pos_backup_last_success_timestamp_seconds for node-exporter's textfile collector. Not for a
# DB-only run (BACKUP_VOLUMES=0, the pre-migrate dump): that one is not the nightly backup, and
# counting it would hide a nightly cron that stopped. tmp + mv, so node-exporter never reads half a
# file. A missing directory (provision.yml not re-run yet) only warns: the backup itself is fine.
write_freshness_gauge() {
  if [[ "${BACKUP_VOLUMES:-1}" == 0 ]]; then
    return
  fi
  write_gauge pos_backup.prom "# HELP pos_backup_last_success_timestamp_seconds Unix time of the last nightly backup-db.sh run that exited 0.
# TYPE pos_backup_last_success_timestamp_seconds gauge
pos_backup_last_success_timestamp_seconds $(date -u +%s)"
}
case "$OFFSITE_STATE" in
  ok)
    write_freshness_gauge
    echo "=== Backup Complete (local + offsite) ===$REMOTE_PRUNE_NOTE"
    ;;
  disabled)
    write_freshness_gauge
    echo "=== Backup Complete (local only -- offsite upload not configured, see the warning above) ==="
    ;;
  failed)
    echo "=== Backup Complete LOCALLY ONLY -- see the OFFSITE BACKUP error above (#363) ==="
    exit 1
    ;;
  *)
    # Unreachable today; here so a future state added above fails loudly instead of exiting 0.
    echo "::error::Unknown OFFSITE_STATE '$OFFSITE_STATE' -- the offsite outcome of this run is undetermined." >&2
    exit 1
    ;;
esac
