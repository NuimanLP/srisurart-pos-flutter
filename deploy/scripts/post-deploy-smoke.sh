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
#     others may share it. The smoke uses at most 3 of them.
#   * Nginx's 30 requests a second per address.
# So 429 is not a broken release. It is retried after Retry-After; if it never stops, the smoke warns
# what is unproven and does not fail for it, or whoever fills a limit could keep releases out. But 429
# never hides a fault: a check that once got a wrong answer fails the release unless it passes later.
# A 401 or 429 is not a 5xx, so no alert rule reads it.
#
# A slow host must not cost a good release: only the checks that failed are repeated, for $GIVE_UP
# seconds, each request waits 15 s, and a container that restarted once but then stays up passes.
# (The shop's Raspberry Pi, 2026-12-29: 502 for at least 45 s after a cold start, with two API
# containers unhealthy in between. A deploy is gentler and comes here only after readiness.)
# A healthy release takes about $SETTLE s; a broken one is refused after 3 to 5 minutes, inside the 20
# that pos-deploy.sh allows the playbook.
set -uo pipefail

: "${IMAGE_TAG:?IMAGE_TAG is required}"
APP_DIR="${APP_DIR:-/opt/pos}"
BASE="${SMOKE_BASE_URL:-https://127.0.0.1}"
GIVE_UP="${SMOKE_GIVE_UP_SECONDS:-180}"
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

# <check> -> seconds to wait, when its last run was stopped by HTTP 429.
declare -A limited
# <check> -> 1 once it got an answer that is neither right nor 429. Only a pass clears it.
declare -A broken

expect_401() { # <check> <what it is> <path> [curl args...]
  local check="$1" what="$2" path="$3" answer code retry_after
  shift 3
  answer=$(get -D - -o /dev/null -w '%{http_code}' "$@" "$BASE/api/v1/$path") || true
  code="${answer##*$'\n'}"
  case "$code" in
    401) return 0 ;;
    429)
      retry_after=$(sed -nE 's/^retry-after: *([0-9]{1,4}).*/\1/Ip' <<<"$answer" | head -n 1)
      limited[$check]="${retry_after:-$PAUSE}" ;;
    "" | 000) ;; # no answer: not a fault yet, but not a pass either
    *) broken[$check]=1 ;;
  esac
  bad "$what answered HTTP ${code:-000}, expected 401"
}

check_login() {
  local name
  name="smoke-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  expect_401 login "login of an unknown user" auth/token \
    -H 'content-type: application/json' -d "{\"username\":\"$name\",\"password\":\"$name\"}"
}

# Always both: one list that answers 200 without a login is a broken release, even while the other
# one is rate limited. A list that only ever answered 429 is unproven, not broken.
check_lists() {
  local rc=0 path
  for path in products sales; do
    expect_401 lists "GET /api/v1/$path without a token" "$path" || rc=1
  done
  return "$rc"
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
for ((round = 1; ; round++)); do
  failed=()
  limited=()
  for check in "${pending[@]}"; do
    case "$check" in
      web) check_web ;;
      login) check_login ;;
      lists) check_lists ;;
      containers) check_containers ;;
    esac || { failed+=("$check"); continue; }
    unset "broken[$check]"
  done
  if [[ ${#failed[@]} -eq 0 ]]; then
    echo "SMOKE OK: $IMAGE_TAG (round $round)"
    exit 0
  fi
  pending=("${failed[@]}")
  echo "SMOKE: round $round failed after ${SECONDS}s: ${pending[*]}"
  ((SECONDS < GIVE_UP)) || break
  wait="$PAUSE"
  # The server's windows are one minute, so never wait longer than that.
  for seconds in "${limited[@]}"; do ((seconds > wait)) && wait="$seconds"; done
  sleep "$((wait < 60 ? wait : 60))"
done
unproven=1
for check in "${pending[@]}"; do
  [[ -n "${limited[$check]:-}" && -z "${broken[$check]:-}" ]] || unproven=0
done
if ((unproven)); then
  echo "::warning::SMOKE OK for $IMAGE_TAG, but UNPROVEN: ${pending[*]} (still HTTP 429 after ${SECONDS}s). Log in once by hand."
  exit 0
fi
echo "::error::SMOKE FAILED for $IMAGE_TAG: ${pending[*]}"
exit 1
