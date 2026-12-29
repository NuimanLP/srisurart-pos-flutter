#!/usr/bin/env bash
# post-deploy-smoke.sh — does the release that was just started work, beyond /health/ready?
#
#   IMAGE_TAG=<sha> [APP_DIR=/opt/pos] post-deploy-smoke.sh
#
# deploy.yml runs it on the host after the readiness probe and BEFORE it records .current_sha, so a
# non-zero exit fails the deploy and pos-deploy.sh rolls back. /health/ready alone let a release with
# a crash-looping worker, and one whose login answered 500, be recorded as good (2026-12-29).
#
# This runs against a shop that is selling, so it only reads:
#   * web        — the files Nginx serves are byte for byte the ones in this release's web image.
#                  (A status code proves nothing: `location /` answers 200 + index.html for any path.)
#   * login      — a user that cannot exist is refused with 401.
#   * lists      — two guarded lists answer 401 without a token.
#   * containers — every app process runs this release's image and keeps running for $SETTLE seconds.
#                  The worker has no healthcheck, so nothing else looks at it.
#
# The login writes no audit row (the server has no tenant to write it under) and locks nobody out.
# Three limits stand in front of it (server/src/auth/auth.service.ts, nginx.conf), all answering 429:
#   * 5 a minute per user name, whatever the address. So the name is random and new for every attempt:
#     a fixed one could be used up beforehand by anyone who can reach the login page.
#   * 10 a minute per address. Requests from this host normally have an address of their own, but
#     others may share it. The smoke uses at most $ROUNDS of them.
#   * Nginx's 30 requests a second per address.
# So 429 is not a broken release. It is retried after Retry-After; if it never stops, the smoke warns
# what is unproven and does not fail for it, or whoever fills a limit could keep releases out.
# A 401 or 429 is not a 5xx, so no alert rule reads it.
#
# A slow host (Raspberry Pi) must not cost a good release: only the checks that failed are repeated,
# up to $ROUNDS times, each request waits 15 s, and a container that restarted once but then stays up
# passes. A healthy release takes about $SETTLE s; giving up takes about 3 minutes, 9 at the very
# worst (every request timing out, a minute's wait after every 429), inside pos-deploy.sh's 20.
set -uo pipefail

: "${IMAGE_TAG:?IMAGE_TAG is required}"
APP_DIR="${APP_DIR:-/opt/pos}"
BASE="${SMOKE_BASE_URL:-https://127.0.0.1}"
ROUNDS="${SMOKE_ROUNDS:-4}"
SETTLE="${SMOKE_SETTLE_SECONDS:-30}"
PAUSE="${SMOKE_PAUSE_SECONDS:-20}"
WEB_IMAGE="ghcr.io/nuimanlp/srisurart-pos-web:$IMAGE_TAG"
APP_SERVICES=(api-1 api-2 api-3 worker bull-board)

export IMAGE_TAG
cd "$APP_DIR" || exit 1
compose() { docker compose -f docker-compose.yml -f vm.override.yml "$@"; }

bad() { echo "SMOKE: $*"; return 1; }
# -k: the certificate is the host's own (private CA, issued for its LAN address, not 127.0.0.1).
get() { curl -ksS --max-time 15 "$@"; }

check_web() {
  local want file sum got
  # shellcheck disable=SC2016 # expanded by the shell inside the image
  want=$(docker run --rm "$WEB_IMAGE" sh -c 'cd /web && sha256sum index.html flutter_bootstrap.js sw.js drift_worker.js sqlite3.wasm main.*.dart.js') \
    || { bad "could not read the web files of $WEB_IMAGE"; return 1; }
  while read -r sum file; do
    got=$(get "$BASE/$file" | sha256sum) || { bad "GET /$file failed"; return 1; }
    [[ "${got%% *}" == "$sum" ]] || { bad "/$file is not the file of this release"; return 1; }
  done <<<"$want"
}

# <check> -> seconds to wait, for a check whose last run was stopped by nothing but HTTP 429.
declare -A limited

api() { # <path> [curl args...]: sets $code, and $retry_after on a 429
  local path="$1" answer
  shift
  answer=$(get -D - -o /dev/null -w '%{http_code}' "$@" "$BASE/api/v1/$path") || true
  code="${answer##*$'\n'}"
  retry_after=$(sed -nE 's/^retry-after: *([0-9]{1,4}).*/\1/Ip' <<<"$answer" | head -n 1)
  retry_after="${retry_after:-$PAUSE}"
}

check_login() {
  local name code retry_after
  unset 'limited[login]'
  name="smoke-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  api auth/token -H 'content-type: application/json' -d "{\"username\":\"$name\",\"password\":\"$name\"}"
  if [[ "$code" == 429 ]]; then limited[login]="$retry_after"; fi
  [[ "$code" == 401 ]] || bad "login of an unknown user answered HTTP $code, expected 401"
}

check_lists() {
  local path code retry_after
  unset 'limited[lists]'
  for path in products sales; do
    api "$path"
    if [[ "$code" == 429 ]]; then limited[lists]="$retry_after"; fi
    [[ "$code" == 401 ]] || { bad "GET /api/v1/$path without a token answered HTTP $code, expected 401"; return 1; }
  done
}

# "<service> <status> <started at> <image>" per app service. Not RestartCount: a container this
# deploy did not have to recreate may carry restarts from last month.
app_state() {
  local svc id
  for svc in "${APP_SERVICES[@]}"; do
    id=$(compose ps -aq "$svc" 2>/dev/null | head -n 1)
    echo "$svc $(docker inspect -f '{{.State.Status}} {{.State.StartedAt}} {{.Config.Image}}' "${id:-none}" 2>/dev/null || echo 'absent - -')"
  done
}

check_containers() {
  local before after svc status started image rc=0
  before=$(app_state)
  sleep "$SETTLE"
  after=$(app_state)
  while read -r svc status started image; do
    if [[ "$status" != running ]]; then
      bad "$svc is $status"; rc=1
    elif [[ "$image" != *":$IMAGE_TAG" ]]; then
      bad "$svc runs $image"; rc=1
    elif ! grep -qxF "$svc running $started $image" <<<"$before"; then
      bad "$svc did not stay up for ${SETTLE}s"; rc=1
    fi
  done <<<"$after"
  return "$rc"
}

pending=(web login lists containers)
for ((round = 1; round <= ROUNDS; round++)); do
  failed=()
  for check in "${pending[@]}"; do
    case "$check" in
      web) check_web ;;
      login) check_login ;;
      lists) check_lists ;;
      containers) check_containers ;;
    esac || failed+=("$check")
  done
  if [[ ${#failed[@]} -eq 0 ]]; then
    echo "SMOKE OK: $IMAGE_TAG (round $round)"
    exit 0
  fi
  pending=("${failed[@]}")
  echo "SMOKE: round $round/$ROUNDS failed: ${pending[*]}"
  if ((round < ROUNDS)); then
    wait="$PAUSE"
    # The server's windows are one minute, so never wait longer than that.
    for seconds in "${limited[@]}"; do ((seconds > wait)) && wait="$seconds"; done
    sleep "$((wait < 60 ? wait : 60))"
  fi
done
broken=0
for check in "${pending[@]}"; do [[ -n "${limited[$check]:-}" ]] || broken=1; done
if ((!broken)); then
  echo "::warning::SMOKE OK for $IMAGE_TAG, but UNPROVEN: ${pending[*]} (still HTTP 429 after $ROUNDS attempts). Log in once by hand."
  exit 0
fi
echo "::error::SMOKE FAILED for $IMAGE_TAG: ${pending[*]}"
exit 1
