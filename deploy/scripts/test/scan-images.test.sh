#!/usr/bin/env bash
# scan-images.sh with made-up findings: what turns it red and what does not. No network, no docker.
# Usage: deploy/scripts/test/scan-images.test.sh   (needs jq)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fails=0
# One answer per image, in the order of the script. `x` is the first image that is Nginx.
mapfile -t images < <(cat "$ROOT/server/docker-compose.yml" "$ROOT/deploy/compose/monitoring.yml" | tr -d '\r' |
  sed -nE 's/^ +image: ([^ ]+@sha256:[0-9a-f]{64})$/\1/p' | sort -u)
clean() { for i in "${!images[@]}"; do echo '{"Results":[{"Target":"t"}]}' > "$WORK/$((i + 1)).json"; done; }
found() { # <severity> <id> <package>
  local i
  for i in "${!images[@]}"; do [[ "${images[$i]}" == nginx:* ]] && break; done
  jq -n --arg s "$1" --arg id "$2" --arg p "$3" \
    '{Results: [{Target: "t", Vulnerabilities: [{VulnerabilityID: $id, Severity: $s, PkgName: $p, FixedVersion: "2"}]}]}' > "$WORK/$((i + 1)).json"
}
scan() { # <green|red> <description> <reason line, or "" for none> [env=value...]
  local want="$1" what="$2" got=red out
  printf '# comment\n\n%s\n' "$3" > "$WORK/reasons.txt"
  shift 3
  out=$(env FINDINGS_DIR="$WORK" REASONS="$WORK/reasons.txt" TODAY=2027-01-15 "$@" "$ROOT/deploy/scripts/scan-images.sh" 2>&1) && got=green
  if [[ "$got" == "$want" ]]; then echo "ok   - $what"; else echo "FAIL - $what: $got"; echo "$out"; fails=$((fails + 1)); fi
}

clean
scan green "no findings" ""
scan green "a reason nothing matches any more" "nginx CVE-2026-1 zlib 2027-06-30 because"
scan red "a reason without a date" "nginx CVE-2026-1 zlib because"
scan red "a reason without the reason" "nginx CVE-2026-1 zlib 2027-06-30"
scan red "CRITICAL cannot be waved through for a whole image" "nginx CRITICAL * 2027-06-30 because"
found HIGH CVE-2026-1 zlib
scan red "a HIGH nobody wrote down" ""
scan green "that HIGH, with its reason" "nginx CVE-2026-1 zlib 2027-06-30 because"
scan green "every HIGH of the image, with a reason" "nginx HIGH * 2027-06-30 because"
scan red "a reason for another image" "redis HIGH * 2027-06-30 because"
scan red "a reason for another package" "nginx HIGH openssl 2027-06-30 because"
scan green "on main a reason past its date only warns" "nginx HIGH * 2026-12-31 because"
scan red "in the weekly run it is red" "nginx HIGH * 2026-12-31 because" REVIEW_DATES=1
found CRITICAL CVE-2026-2 nginx
scan red "a reason for every HIGH does not cover a CRITICAL" "nginx HIGH * 2027-06-30 because"
scan green "a CRITICAL named by its number" "nginx CVE-2026-2 nginx 2027-06-30 because"
rm "$WORK/1.json"
scan red "an image without an answer" "nginx CVE-2026-2 nginx 2027-06-30 because"

# The real list can be read, whatever the day.
clean
if out=$(FINDINGS_DIR="$WORK" "$ROOT/deploy/scripts/scan-images.sh" 2>&1); then echo "ok   - deploy/image-findings.txt can be read"
else echo "FAIL - deploy/image-findings.txt"; echo "$out"; fails=$((fails + 1)); fi

if [[ "$fails" -ne 0 ]]; then echo "$fails check(s) failed"; exit 1; fi
echo "all scan-images checks passed"
