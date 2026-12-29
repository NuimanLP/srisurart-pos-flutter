#!/usr/bin/env bash
# disk-health.sh — SMART values of the disk under /srv/pos-data as node-exporter textfile gauges, for
# the Grafana rules "data disk …" (pos-alerts.yml). Hourly from root's cron (provision.yml; smartctl
# needs root, and the containers have no access to the disk). Reads only; an idle disk is not woken.
#
# Usage: sudo disk-health.sh [textfile dir]   (default /opt/pos/node-textfile)
# DATA_DIR overrides /srv/pos-data (tests).
set -euo pipefail

OUT="${1:-/opt/pos/node-textfile}"
part="$(findmnt -nro SOURCE "${DATA_DIR:-/srv/pos-data}" || true)"
disk="$(lsblk -nrpso NAME,TYPE "$part" 2>/dev/null | awk '$2 == "disk" { print $1; exit }' || true)"
# A disk that fell off the bus or does not answer reads as "not passed": that is the news.
text="$([[ -z "$disk" ]] || smartctl -n standby,0 -H -A "$disk" || true)"

tmp="$(mktemp "$OUT/.pos_disk.prom.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
awk '
  /self-assessment test result: PASSED|SMART Health Status: OK/ { passed = 1 }
  /in STANDBY mode/ { passed = 1 }
  $1 == 5 || $1 == 197 || $1 == 198 { bad += $10; attrs = 1 }   # reallocated, pending, uncorrectable
  $1 == 194 { temp = $10 }
  $1 == 9 { hours = $10 }
  END {
    printf "# TYPE pos_disk_health_passed gauge\npos_disk_health_passed %d\n", passed
    if (attrs) printf "# TYPE pos_disk_bad_sectors gauge\npos_disk_bad_sectors %d\n", bad
    if (temp != "") printf "# TYPE pos_disk_temperature_celsius gauge\npos_disk_temperature_celsius %d\n", temp
    if (hours != "") printf "# TYPE pos_disk_power_on_hours gauge\npos_disk_power_on_hours %d\n", hours
  }' <<<"$text" >"$tmp"
chmod 0644 "$tmp"
mv "$tmp" "$OUT/pos_disk.prom"
