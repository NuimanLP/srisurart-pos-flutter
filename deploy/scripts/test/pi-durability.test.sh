#!/usr/bin/env bash
# Tests for deploy/scripts/pi-durability.sh against a fixture root (PI_DURABILITY_ROOT) and PATH stubs:
# no real disk, clock or systemd is touched. The real thing (Ubuntu 26.04 in a VM with a USB disk whose
# bridge accepts, or fails, a flush) was rehearsed by hand on 2026-12-29, see the script's PR.
# Usage: deploy/scripts/test/pi-durability.test.sh
# Stub bodies are single-quoted on purpose (they expand when they run):
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/pi-durability.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STUBS="$WORK/stubs" ROOT="$WORK/root" LOG="$WORK/calls.log" DATA="$WORK/data"
CACHE="$ROOT/sys/block/sda/device/scsi_disk/0:0:0:0/cache_type"
RULE="$ROOT/etc/udev/rules.d/99-pos-data-flush.rules"
mkdir -p "$STUBS"
export STUB_LOG="$LOG" STUB_ROOT="$ROOT" STUB_DATA="$DATA"

stub() { printf '#!/bin/bash\n%s\n' "$2" >"$STUBS/$1"; chmod +x "$STUBS/$1"; }
stub systemctl 'echo "systemctl $*" >>"$STUB_LOG"; [ "$1" != show ] || echo 0'
stub udevadm 'echo "udevadm $*" >>"$STUB_LOG"; [ "$1" != info ] || printf "DEVTYPE=disk\nID_SERIAL=%s\n" "${STUB_SERIAL-WDC_WD10_WD-123}"'
stub mount 'echo "mount $*" >>"$STUB_LOG"; case "$*" in *errors=remount-ro*) touch "$STUB_ROOT/ro" ;; esac'
stub lsblk 'case "$*" in *ROTA*) echo 1 ;; *) echo "/dev/sda1 part"; echo "/dev/sda disk" ;; esac'
stub findmnt 'case "$*" in
  *SOURCE*) echo /dev/sda1 ;;
  *OPTIONS*) o="${STUB_RW:-rw},noatime"; [ ! -e "$STUB_ROOT/ro" ] || o="$o,errors=remount-ro"; echo "$o" ;;
  --verify*) [ "${STUB_VERIFY_FAIL:-0}" != 1 ] ;; esac'
stub sg_sync 'echo "sg_sync $*" >>"$STUB_LOG"; exit "${STUB_SG_RC:-0}"'
# python3 = the fdatasync loop. It "sends" flushes only while the kernel is told of a write cache.
stub python3 'cat >/dev/null
[ "${STUB_SYNC_FAIL:-0}" != 1 ] || ! grep -q "write back" "$STUB_ROOT"/sys/block/sda/device/scsi_disk/*/cache_type || exit 1
if grep -q "write back" "$STUB_ROOT"/sys/block/sda/device/scsi_disk/*/cache_type && [ "${STUB_NO_FLUSH:-0}" != 1 ]; then
  echo "8 0 sda 1 1 1 1 1 1 1 1 0 1 1 0 0 0 0 107 9" >"$STUB_ROOT/proc/diskstats"; echo "${STUB_MS:-11.2 14.0 20.0}"
else echo "0.3 0.4 0.9"; fi'

fails=0
check() { local d="$1"; shift; if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi; }
not() { ! "$@"; }
out="" rc=0
run() { out="$(PATH="$STUBS:$PATH" PI_DURABILITY_ROOT="$ROOT" PI_DURABILITY_DATA="$DATA" bash "$SCRIPT" "$@" 2>&1)"; rc=$?; }
has() { grep -qF -- "$1" <<<"$out"; }
reset() {
  rm -rf "$ROOT" "$DATA"
  mkdir -p "$(dirname "$CACHE")" "$ROOT/proc" "$ROOT/etc/default" "$ROOT/sys/class/watchdog/watchdog0" "$DATA"
  echo "write through" >"$CACHE"
  echo "8 0 sda 1 1 1 1 1 1 1 1 0 1 1 0 0 0 0 0 0" >"$ROOT/proc/diskstats"
  printf '# c\nDAEMON_OPTS="-F 1"\nSYNC_IN_CONTAINER="no"\n' >"$ROOT/etc/default/chrony"
  printf '# fstab\nLABEL=writable / ext4 defaults 0 1\nUUID=u-1 %s ext4 defaults,noatime,nofail 0 2\n' "$DATA" >"$ROOT/etc/fstab"
  cp "$ROOT/etc/fstab" "$WORK/fstab.before"
  : >"$LOG"
}

# flush: on, twice, off.
reset; run on flush
check "flush: exits 0" test "$rc" -eq 0
check "flush: asks the bridge first" grep -q '^sg_sync .*/dev/sda' "$LOG"
check "flush: Linux is told of the cache" grep -qx 'temporary write back' "$CACHE"
check "flush: the rule names this disk" grep -qF 'ENV{ID_SERIAL}=="WDC_WD10_WD-123"' "$RULE"
check "flush: prints the undo command" has 'off flush'
check "flush: leaves no test file on the disk" test -z "$(ls -A "$DATA")"
run on flush
check "flush twice: exits 0, already on" test "$rc" -eq 0 -a -n "$(grep 'already on' <<<"$out")"
run off flush
check "flush off: rule gone, back to write through" test ! -e "$RULE" -a "$(cat "$CACHE")" = "temporary write through"

# flush: every doubt leaves the host as it was.
reset; STUB_SG_RC=5 run on flush
check "bridge refuses a flush: refused" test "$rc" -eq 1 -a -n "$(grep 'BAD:' <<<"$out")"
check "bridge refuses a flush: nothing changed" test ! -e "$RULE" -a "$(cat "$CACHE")" = "write through"
reset; STUB_SYNC_FAIL=1 run on flush
check "fdatasync fails afterwards: switched back, no rule" test "$rc" -eq 1 -a ! -e "$RULE" -a "$(cat "$CACHE")" = "temporary write through"
reset; STUB_NO_FLUSH=1 run on flush
check "no flush is counted: switched back, no rule" test "$rc" -eq 1 -a ! -e "$RULE" -a "$(cat "$CACHE")" = "temporary write through"
reset; STUB_RW=ro run on flush
check "disk went read-only: switched back, no rule" test "$rc" -eq 1 -a ! -e "$RULE"
reset; STUB_SERIAL='' run on flush
check "no serial: refused before the disk is touched" test "$rc" -eq 1 -a ! -s "$RULE" -a -z "$(grep sg_sync "$LOG")"
reset; STUB_MS="80.0 90.0 99.0" run on flush
check "slow commits: said out loud" has 'more than 50 ms'
reset; STUB_MS="0.4 0.5 0.9" run on flush
check "a flush faster than the disk can turn: said out loud" has 'does not do it'
reset; echo "write back" >"$CACHE"; run on flush
check "a disk that reports its cache: nothing to do" test "$rc" -eq 0 -a ! -e "$RULE" -a -z "$(grep sg_sync "$LOG")"

# clock
reset; run on clock
check "clock: -s added, the rest kept" grep -qx 'DAEMON_OPTS="-F 1 -s"' "$ROOT/etc/default/chrony"
check "clock: Docker waits for chrony" grep -qx 'After=chrony.service' "$ROOT/etc/systemd/system/docker.service.d/20-pos-clock.conf"
run on clock
check "clock twice: one -s" test "$(grep -o -- ' -s' "$ROOT/etc/default/chrony" | wc -l)" -eq 1
run off clock
check "clock off: as before" grep -qx 'DAEMON_OPTS="-F 1"' "$ROOT/etc/default/chrony"
check "clock: neither chrony nor Docker is restarted" not grep -qE 'restart|docker' "$LOG"

# watchdog
reset; run on watchdog
check "watchdog: 60 s" grep -qx 'RuntimeWatchdogSec=60' "$ROOT/etc/systemd/system.conf.d/10-pos-watchdog.conf"
run off watchdog
check "watchdog off: file gone" test ! -e "$ROOT/etc/systemd/system.conf.d/10-pos-watchdog.conf"
rm -rf "$ROOT/sys/class/watchdog"; run on watchdog
check "no watchdog device: refused" test "$rc" -eq 1

# readonly
reset; run on readonly
check "readonly: only our fstab line" test "$(diff "$WORK/fstab.before" "$ROOT/etc/fstab" | grep '^>')" = "> UUID=u-1 $DATA ext4 defaults,noatime,nofail,errors=remount-ro 0 2"
check "readonly: remounted once" test "$(grep -c '^mount' "$LOG")" -eq 1
run on readonly
check "readonly twice: unchanged" has 'unchanged: /etc/fstab'
run off readonly
check "readonly off: fstab as before" cmp -s "$WORK/fstab.before" "$ROOT/etc/fstab"
reset; STUB_VERIFY_FAIL=1 run on readonly
check "readonly: a rejected fstab is not installed" test "$rc" -eq 1 -a -z "$(diff "$WORK/fstab.before" "$ROOT/etc/fstab")" -a ! -e "$ROOT/etc/fstab.pos-new"

run on nonsense
check "unknown step: exit 2" test "$rc" -eq 2

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all pi-durability checks passed"
