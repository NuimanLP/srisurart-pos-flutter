#!/usr/bin/env bash
# Known holes in the images we did not build: every pinned `image:` of server/docker-compose.yml and
# deploy/compose/monitoring.yml, for the shop's machine (arm64). Red when a CRITICAL or HIGH that has a fix is
# not in deploy/image-findings.txt. Two ways to go green: bump the digest, or list it there with the
# reason why it cannot hurt us (07_CICD_DEPLOY.md §2c, ADR-0013 addendum 2026-12-29).
#
#   deploy/scripts/scan-images.sh            job `image-scan` of server.yml (main) and weekly.yml
#   REVIEW_DATES=1 deploy/scripts/scan-images.sh   weekly.yml: a reason whose date has passed is red too.
#                                            Never on main: a date must not hold up the shop's release.
#   FINDINGS_DIR=<dir> …                     read <dir>/<n>.json instead of asking Trivy (the test)
#
# Blind spot: Trivy reads packages. The postgres and redis servers are compiled inside their images and
# have no package, so a hole in them is not found here; the last lines tell when a tag has a newer digest.
# Needs docker + jq.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REASONS="${REASONS:-$ROOT/deploy/image-findings.txt}"
# The binary is pinned like in the other Trivy steps (server.yml, flutter.yml): bump all of them together.
TRIVY='aquasec/trivy:0.76.1@sha256:790fd66d1697395d8693d1acaa1ea702406a20f109b6fc7bac8db623eca6c06c'
today="${TODAY:-$(date -u +%F)}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
red=0
error() { echo "::error::$1"; red=1; }

# <image name> <CVE id, or HIGH = every HIGH> <package, or *> <look again by> <reason>
awk '!/^[[:space:]]*(#|$)/' "$REASONS" | tr -d '\r' > "$work/reasons"
while read -r image what package until reason; do
  [[ "$what" =~ ^(HIGH|CVE-[0-9-]+|GHSA-[a-z0-9-]+)$ && -n "$package" && "$until" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}$ && -n "$reason" ]] ||
    error "image-findings.txt: cannot read '$image $what $package $until $reason'"
  if [[ "$until" < "$today" ]]; then
    if [[ "${REVIEW_DATES:-0}" == 1 ]]; then error "$image $what $package: look at this reason again (due $until)"
    else echo "::warning::$image $what $package: this reason was due for a second look on $until"; fi
  fi
done < "$work/reasons"
jq -Rn '[inputs | capture("^(?<image>\\S+)\\s+(?<what>\\S+)\\s+(?<package>\\S+)")]' "$work/reasons" > "$work/reasons.json"

mapfile -t images < <(tr -d '\r' < "$ROOT/server/docker-compose.yml" | cat - <(tr -d '\r' < "$ROOT/deploy/compose/monitoring.yml") |
  sed -nE 's/^ +image: ([^ ]+@sha256:[0-9a-f]{64})$/\1/p' | sort -u)
[[ "${#images[@]}" -ge 5 ]] || error "only ${#images[@]} pinned images found in the compose files"

: > "$work/used"
n=0
for ref in "${images[@]}"; do
  n=$((n + 1)) name="${ref%%:*}" json="$work/$n.json"
  if [[ -n "${FINDINGS_DIR:-}" ]]; then
    cp "$FINDINGS_DIR/$n.json" "$json"
  else
    # The registry is asked directly: nothing is pulled, and the amd64 runner reads the arm64 image.
    docker run --rm -v "${TRIVY_CACHE:-trivy-db}:/root/.cache/trivy" "$TRIVY" image --quiet --image-src remote \
      --platform linux/arm64 --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --timeout 12m --format json "$ref" > "$json" ||
      { error "$ref: Trivy gave no answer"; continue; }
  fi
  jq -c --arg image "$name" --slurpfile reasons "$work/reasons.json" '
    [.Results[]? | .Target as $target | .Vulnerabilities[]?
      | {id: .VulnerabilityID, severity: .Severity, package: .PkgName, fixed: .FixedVersion, target: $target, title: (.Title // "")}] | unique[]
    | . as $f
    | . + {reason: first(($reasons[0] | to_entries[]
        | select(.value.image == $image and (.value.package == "*" or .value.package == $f.package)
            and (.value.what == $f.id or (.value.what == "HIGH" and $f.severity == "HIGH")))
        | .key), null)}' "$json" > "$work/findings"
  jq -r '.reason // empty' "$work/findings" >> "$work/used"
  echo "${ref%@*}: $(jq -s 'length' "$work/findings") with a fix, $(jq -s 'map(select(.reason == null)) | length' "$work/findings") without a reason"
  while IFS= read -r line; do error "${ref%@*}: $line"; done < <(
    jq -r 'select(.reason == null) | "\(.severity) \(.id) in \(.package) (\(.target)), fixed in \(.fixed). \(.title)"' "$work/findings" | tr -d '\r')
  if [[ -z "${FINDINGS_DIR:-}" ]]; then
    now=$(docker buildx imagetools inspect "${ref%@*}" --format '{{json .Manifest}}' 2> /dev/null | jq -r .digest) || now=""
    [[ -z "$now" || "$ref" == *"@$now" ]] || echo "::notice::${ref%@*} has a newer build: $now"
  fi
done

while IFS= read -r i; do
  echo "::notice::image-findings.txt: nothing matches any more, take it out: $(sed -n "$((i + 1))p" "$work/reasons" | cut -c1-120)"
done < <(comm -23 <(seq 0 $(($(wc -l < "$work/reasons") - 1)) | sort) <(tr -d '\r' < "$work/used" | sort -u))
[[ "$red" -ne 0 ]] || echo "no known hole that can hurt us"
exit "$red"
