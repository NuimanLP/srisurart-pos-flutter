#!/usr/bin/env bash
# Tests for deploy/scripts/disk-health.sh with a stubbed smartctl. Usage: deploy/scripts/test/disk-health.test.sh
# Stub bodies expand when they run:
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/disk-health.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/stubs" "$WORK/out"
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$WORK/stubs/$1"; chmod +x "$WORK/stubs/$1"; }
stub findmnt '[ -n "${STUB_GONE:-}" ] || echo /dev/sda1'
stub lsblk '[ -z "$3" ] && exit 1; echo "/dev/sda1 part"; echo "/dev/sda disk"'
stub smartctl 'cat "$STUB_SMART"; exit "${STUB_RC:-0}"'

fails=0
check() { local d="$1"; shift; if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi; }
run() { PATH="$WORK/stubs:$PATH" STUB_SMART="$WORK/smart" bash "$SCRIPT" "$WORK/out"; rc=$?; }
has() { grep -qx "$1" "$WORK/out/pos_disk.prom"; }

# The shop's own disk behind its USB bridge (values of 2026-12-29).
cat >"$WORK/smart" <<'TXT'
SMART Status not supported: Incomplete response, ATA output registers missing
SMART overall-health self-assessment test result: PASSED
  5 Reallocated_Sector_Ct   0x0033   200   200   140    Pre-fail  Always       -       0
  9 Power_On_Hours          0x0032   084   084   000    Old_age   Always       -       11941
194 Temperature_Celsius     0x0022   103   094   000    Old_age   Always       -       44
197 Current_Pending_Sector  0x0032   200   200   000    Old_age   Always       -       0
198 Offline_Uncorrectable   0x0030   100   253   000    Old_age   Offline      -       0
TXT
run
check "healthy disk: exit 0" test "$rc" -eq 0
check "healthy disk: passed, 0 bad sectors, 44 degrees, 11941 h" eval \
  'has "pos_disk_health_passed 1" && has "pos_disk_bad_sectors 0" && has "pos_disk_temperature_celsius 44" && has "pos_disk_power_on_hours 11941"'
check "readable by node-exporter, no temp file left" test "$(stat -c %a "$WORK/out/pos_disk.prom")" = 644 -a "$(ls -A "$WORK/out")" = pos_disk.prom

sed -i -e 's/PASSED/FAILED!/' -e '/Reallocated/s/0$/12/' -e '/Pending/s/0$/3/' "$WORK/smart"
STUB_RC=24 run
check "failing disk: smartctl's exit code does not stop the report" test "$rc" -eq 0
check "failing disk: not passed, 15 bad sectors" eval 'has "pos_disk_health_passed 0" && has "pos_disk_bad_sectors 15"'

STUB_GONE=1 run
check "disk gone: not passed, no old values kept" eval 'has "pos_disk_health_passed 0" && ! grep -q bad_sectors "$WORK/out/pos_disk.prom"'

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all disk-health checks passed"
