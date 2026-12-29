#!/usr/bin/env bash
# Tests for deploy/scripts/pg-checksums.sh against a stub `docker`: nothing is stopped without a fresh
# backup, and Postgres and the app are started again whatever happens in between.
# Usage: deploy/scripts/test/pg-checksums.test.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/pg-checksums.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/stubs" "$WORK/app/backups"
touch "$WORK/app/docker-compose.yml"
export STUB_DIR="$WORK"
cat >"$WORK/stubs/docker" <<'STUB'
#!/bin/bash
echo "$*" >>"$STUB_DIR/calls.log"
case "$*" in
  *"SHOW data_checksums"*) cat "$STUB_DIR/state" ;;
  *pg_database_size*) echo 12 ;;
  *"ps --status running"*) printf 'postgres\napi-1\nworker\nnginx\n' ;;
  *pg_controldata*) echo "Database cluster state:               ${STUB_STATE:-shut down}" ;;
  *pg_checksums*) [ "${STUB_FAIL:-0}" = 0 ] || exit 1; case "$*" in *--enable*) echo on ;; *) echo off ;; esac >"$STUB_DIR/state" ;;
esac
STUB
chmod +x "$WORK/stubs/docker"

fails=0
check() { local d="$1"; shift; if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi; }
run() { : >"$WORK/calls.log"; PATH="$WORK/stubs:$PATH" APP_DIR="$WORK/app" bash "$SCRIPT" "$@" >"$WORK/out.log" 2>&1; rc=$?; }
calls() { grep -c -- "$1" "$WORK/calls.log"; }
line() { grep -n -- "$1" "$WORK/calls.log" | head -1 | cut -d: -f1; }
backup() { echo x | gzip >"$WORK/app/backups/pos_backup_1.sql.gz"; (cd "$WORK/app/backups" && sha256sum pos_backup_1.sql.gz >pos_backup_1.sql.gz.sha256); }

echo off >"$WORK/state"
run on
check "no backup: refused, nothing stopped" test "$rc" -eq 1 -a "$(calls ' stop ')" -eq 0
backup; touch -d '2 hours ago' "$WORK/app/backups/pos_backup_1.sql.gz"
run on
check "old backup: refused, nothing stopped" test "$rc" -eq 1 -a "$(calls ' stop ')" -eq 0
backup; echo junk >"$WORK/app/backups/pos_backup_1.sql.gz"
run on
check "damaged backup: refused, nothing stopped" test "$rc" -eq 1 -a "$(calls ' stop ')" -eq 0
backup; run check
check "check: stops nothing" test "$rc" -eq 0 -a "$(calls ' stop ')" -eq 0

STUB_FAIL=1 run on
check "pg_checksums fails: exit 1" test "$rc" -eq 1
check "pg_checksums fails: Postgres and the app are started" test "$(calls 'up -d --no-deps --wait .*postgres')" -eq 1 -a "$(calls 'up -d --no-deps api-1 worker')" -eq 1
STUB_STATE='in production' run on
check "unclean stop: data not touched, everything started" test "$rc" -eq 1 -a "$(calls pg_checksums)" -eq 0 -a "$(calls 'up -d --no-deps api-1 worker')" -eq 1

run on
check "on: exit 0" test "$rc" -eq 0
check "on: app stopped, then Postgres, then switched, then Postgres, then app" test \
  "$(line 'stop api-1 worker')" -lt "$(line 'stop -t 60 postgres')" -a "$(line 'stop -t 60 postgres')" -lt "$(line 'pg_checksums --enable\|pg_checksums postgres --enable')" -a \
  "$(line 'pg_checksums postgres --enable')" -lt "$(line 'up -d --no-deps --wait')" -a "$(line 'up -d --no-deps --wait')" -lt "$(line 'up -d --no-deps api-1')"
run on
check "on twice: nothing stopped" test "$rc" -eq 0 -a "$(calls ' stop ')" -eq 0
run off
check "off: exit 0" test "$rc" -eq 0 -a "$(cat "$WORK/state")" = off

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all pg-checksums checks passed"
