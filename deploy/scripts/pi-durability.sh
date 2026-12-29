#!/usr/bin/env bash
# pi-durability.sh — host settings that keep a confirmed bill through a power cut (Raspberry Pi 5).
#
#   sudo bash pi-durability.sh status              read only: what is on, what the disk says
#   sudo bash pi-durability.sh check               read only: does the USB bridge accept a flush?
#   sudo bash pi-durability.sh measure             ms per fdatasync, in a throwaway file on the data disk
#   sudo bash pi-durability.sh on  STEP            switch one step on (idempotent)
#   sudo bash pi-durability.sh off STEP            undo exactly that step
#
# STEP:
#   flush     The My Passport's USB bridge does not tell Linux that the disk has a write cache, so Linux
#             assumes "write through" and never sends a flush: fsync returns while the data is only in
#             the disk's RAM. This makes Linux send flushes, for THIS disk only (udev rule by serial).
#             Refused unless `check` passes: a bridge that answers a flush with an error would make
#             ext4 abort its journal, which is worse than no flush.
#   clock     chronyd -s: without an RTC battery a boot starts on the systemd build date (it was
#             28 July on 2026-11-06). -s starts from chrony's last saved file instead. Next boot.
#   watchdog  systemd feeds the Pi's hardware watchdog; a Pi that hangs for 60 s restarts by itself.
#   readonly  ext4 stops writing (errors=remount-ro) instead of carrying on over a damaged filesystem.
#
# host-setup.sh runs all four on a new Pi. Exit: 0 ok or nothing to do · 1 refused/failed · 2 usage.
# Tests: PI_DURABILITY_ROOT prefixes every /etc, /sys and /proc path.
set -euo pipefail

R="${PI_DURABILITY_ROOT:-}"
DATA="${PI_DURABILITY_DATA:-/srv/pos-data}"
RULE=/etc/udev/rules.d/99-pos-data-flush.rules
CHRONY=/etc/default/chrony
CLOCK_DROPIN=/etc/systemd/system/docker.service.d/20-pos-clock.conf
WATCHDOG=/etc/systemd/system.conf.d/10-pos-watchdog.conf

usage() { sed -n '4,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "REFUSED: $*" >&2; exit 1; }

# ---------- the data disk ----------
PART="" DISK="" CACHE=""
find_disk() {
  PART="$(findmnt -no SOURCE "$DATA")" || die "$DATA is not mounted"
  DISK="$(lsblk -s -prno NAME,TYPE "$PART" | awk '$2 == "disk" {print $1; exit}')"
  [ -n "$DISK" ] || die "cannot tell which disk holds $DATA ($PART)"
  local f
  for f in "$R/sys/block/${DISK##*/}/device/scsi_disk"/*/cache_type; do [ ! -e "$f" ] || CACHE="$f"; done
}
# /proc/diskstats: after major, minor and name come 17 numbers; the 16th is "flushes completed".
flushes() { awk -v d="${DISK##*/}" '$3 == d {print $19}' "$R/proc/diskstats"; }
has_opt() { [[ ",$(findmnt -no OPTIONS "$DATA")," == *",$1,"* ]]; }

flush_check() { # 0 = the bridge accepts SYNCHRONIZE CACHE. Changes nothing.
  command -v sg_sync >/dev/null || die "sg_sync is missing — sudo apt-get install -y sg3-utils"
  local i rc
  for i in 1 2 3; do
    rc=0
    sg_sync --timeout=20 "$DISK" || rc=$?
    if [ "$rc" != 0 ]; then
      echo "BAD: $DISK answered flush $i with an error (sg_sync exit $rc). Do NOT switch flush on; replace the disk by an SSD."
      return 1
    fi
  done
  echo "GOOD: $DISK accepted 3 flushes without an error."
}

# 100 times: overwrite the same 8 KB and wait for the disk, the way Postgres commits. One line out.
# A disk that really writes needs one turn each time (5400 rpm: 11 ms, 7200 rpm: 8 ms).
measure() {
  local dir f0
  dir="$(mktemp -d "$DATA/.flush-test.XXXXXX")"
  f0="$(flushes)"
  if ! MS="$(python3 - "$dir/f" <<'PY'
import os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
os.write(fd, b"\0" * 8192); os.fsync(fd)
t = []
for i in range(100):
    a = time.perf_counter()
    os.pwrite(fd, bytes([i]) * 8192, 0); os.fdatasync(fd)
    t.append((time.perf_counter() - a) * 1000)
t.sort()
print("%.1f %.1f %.1f" % (t[50], t[95], t[99]))
PY
)"; then
    rm -f "$dir/f"; rmdir "$dir" || true
    echo "FAILED: fdatasync on $DATA returned an error (see: dmesg | tail)" >&2
    return 1
  fi
  rm -f "$dir/f"; rmdir "$dir"
  SENT=$(($(flushes) - f0))
  # shellcheck disable=SC2086 # three numbers
  set -- $MS
  MEDIAN="$1"
  echo "commit wait: median $1 ms, 95% $2 ms, worst $3 ms; flushes sent to $DISK for 100 commits: $SENT"
  if awk "BEGIN {exit !($1 > 50)}"; then echo "WARNING: more than 50 ms per commit — tell the team before leaving this on"; fi
}

# ---------- files ----------
put() { # path content
  if [ -f "$R$1" ] && [ "$(cat "$R$1")" = "$2" ]; then echo "unchanged: $1"; return; fi
  mkdir -p "$R$(dirname "$1")"
  printf '%s\n' "$2" > "$R$1"
  echo "written: $1"
}
drop() { if [ -e "$R$1" ]; then rm "$R$1"; echo "removed: $1"; else echo "already gone: $1"; fi; }

# ---------- steps ----------
on_flush() {
  find_disk
  if [ -z "$CACHE" ]; then echo "$DISK is not a SCSI/USB disk (NVMe and SD report their cache themselves) — nothing to do"; return; fi
  if [ "$(cat "$CACHE")" != "write through" ]; then
    if [ -e "$R$RULE" ]; then echo "already on: $DISK is '$(cat "$CACHE")'"; else echo "Linux already flushes $DISK ('$(cat "$CACHE")') — nothing to do"; fi
    return
  fi
  local serial
  serial="$(udevadm info -q property -n "$DISK" | sed -n 's/^ID_SERIAL=//p')"
  [[ "$serial" =~ ^[A-Za-z0-9_.:-]+$ ]] || die "$DISK has no usable ID_SERIAL ('$serial') — a rule would match other disks"
  flush_check || die "nothing was changed"
  echo "before: $(measure)" # a subshell on purpose: only its line is wanted
  echo "temporary write back" > "$CACHE"
  # Now ext4 and Postgres depend on the flush. Any doubt = straight back, and no rule.
  if ! measure || [ "$SENT" -lt 100 ] || ! has_opt rw; then
    echo "temporary write through" > "$CACHE"
    die "$DISK did not take the flushes — switched back, no rule written. Check: findmnt $DATA; dmesg | tail"
  fi
  if [ "$(lsblk -dno ROTA "$DISK" | tr -d ' ')" = 1 ] && awk "BEGIN {exit !($MEDIAN < 4)}"; then
    echo "WARNING: faster than one turn of a spinning disk — the bridge says yes to a flush but does not do it. Harmless, but it does not protect: replace the disk by an SSD."
  fi
  put "$RULE" "# pi-durability.sh: this one disk has a write cache its USB bridge does not report. Undo: pi-durability.sh off flush
ACTION!=\"remove\", SUBSYSTEM==\"block\", ENV{DEVTYPE}==\"disk\", ENV{ID_SERIAL}==\"$serial\", ATTR{device/scsi_disk/*/cache_type}=\"temporary write back\""
  udevadm control --reload
}
off_flush() {
  drop "$RULE"
  udevadm control --reload
  find_disk
  [ -z "$CACHE" ] || echo "temporary write through" > "$CACHE"
}

on_clock() {
  [ -f "$R$CHRONY" ] || die "$CHRONY is missing — is chrony installed?"
  if grep -qE '^DAEMON_OPTS="([^"]* )?-s( [^"]*)?"' "$R$CHRONY"; then
    echo "unchanged: $CHRONY"
  else
    grep -qE '^DAEMON_OPTS="[^"]*"$' "$R$CHRONY" || die "$CHRONY has no DAEMON_OPTS=\"...\" line — add -s by hand"
    sed -i -E 's/^DAEMON_OPTS="([^"]*)"$/DAEMON_OPTS="\1 -s"/' "$R$CHRONY"
    echo "written: $CHRONY ($(grep '^DAEMON_OPTS' "$R$CHRONY")) — used from the next boot"
  fi
  # chrony sets the clock before it reports ready; the POS must not start before that.
  put "$CLOCK_DROPIN" "$(printf '[Unit]\nAfter=chrony.service')"
  systemctl daemon-reload
}
off_clock() {
  sed -i -E '/^DAEMON_OPTS=/{s/ -s( |")/\1/;s/"-s /"/}' "$R$CHRONY"
  drop "$CLOCK_DROPIN"
  systemctl daemon-reload
}

on_watchdog() {
  [ -e "$R/sys/class/watchdog/watchdog0" ] || die "no hardware watchdog (dtparam=watchdog=on in /boot/firmware/config.txt?)"
  put "$WATCHDOG" "$(printf '[Manager]\nRuntimeWatchdogSec=60')"
  systemctl daemon-reexec # re-reads system.conf; running services are not touched
}
off_watchdog() { drop "$WATCHDOG"; systemctl daemon-reexec; }

swap_fstab() { # sed-expression — rewrite the $DATA line, verify the new file, then swap it in
  local fstab="$R/etc/fstab"
  sed -E "\\#^[^\\#]*[[:space:]]${DATA}[[:space:]]#$1" "$fstab" > "$fstab.pos-new"
  if cmp -s "$fstab" "$fstab.pos-new"; then rm "$fstab.pos-new"; echo "unchanged: /etc/fstab"; return; fi
  chmod --reference="$fstab" "$fstab.pos-new"
  findmnt --verify --tab-file "$fstab.pos-new" >/dev/null || { rm "$fstab.pos-new"; die "findmnt --verify rejects the new /etc/fstab — left unchanged"; }
  mv "$fstab.pos-new" "$fstab"
  echo "written: /etc/fstab"
  systemctl daemon-reload
}
on_readonly() {
  find_disk
  grep -qE "^[^#]*[[:space:]]${DATA}[[:space:]]+ext4[[:space:]]" "$R/etc/fstab" || die "/etc/fstab has no ext4 line for $DATA"
  swap_fstab '{/errors=/!s/(ext4[[:space:]]+[^[:space:]]+)/\1,errors=remount-ro/}'
  has_opt errors=remount-ro || mount -o remount,errors=remount-ro "$DATA"
  has_opt rw || die "$DATA is read-only now — sudo mount -o remount,rw $DATA; dmesg | tail"
}
off_readonly() { swap_fstab '{s/,errors=remount-ro//}'; mount -o remount,errors=continue "$DATA"; }

status() {
  find_disk
  echo "data disk: $PART on $DISK, $(findmnt -no OPTIONS "$DATA")"
  if [ -n "$CACHE" ]; then
    echo "flush:     Linux treats it as '$(cat "$CACHE")', $(flushes) flushes since boot, rule $([ -e "$R$RULE" ] && echo on || echo off)"
    if command -v smartctl >/dev/null; then echo "           the disk itself: $(smartctl -g wcache "$DISK" | grep -i 'write cache' || echo unknown)"; fi
  else
    echo "flush:     $DISK reports its cache itself; $(flushes) flushes since boot"
  fi
  echo "clock:     $(grep '^DAEMON_OPTS' "$R$CHRONY" 2>/dev/null || echo 'no chrony')"
  echo "watchdog:  RuntimeWatchdogUSec=$(systemctl show -p RuntimeWatchdogUSec --value)"
  echo "readonly:  $(has_opt errors=remount-ro && echo on || echo off)"
}

[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root (sudo)"
case "${1:-}:${2:-}" in
  status:) status ;;
  check:) find_disk; flush_check ;;
  measure:) find_disk; measure ;;
  on:flush | on:clock | on:watchdog | on:readonly | off:flush | off:clock | off:watchdog | off:readonly)
    "$1_$2"
    [ "$1" = off ] || echo "ok: $2 is on. Undo: sudo bash $0 off $2"
    ;;
  *) usage ;;
esac
