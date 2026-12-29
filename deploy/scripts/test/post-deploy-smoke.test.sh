#!/usr/bin/env bash
# Tests for deploy/scripts/post-deploy-smoke.sh: what it refuses, and that a slow host does not cost
# a good release. Stub `docker` and `curl`; the real thing runs in deploy-rehearsal.sh.
# Usage: deploy/scripts/test/post-deploy-smoke.test.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/post-deploy-smoke.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STUBS="$WORK/stubs"
mkdir -p "$STUBS"
FILES="index.html flutter_bootstrap.js sw.js drift_worker.js sqlite3.wasm main.abc.dart.js"

# The container id is the service name. A crash loop = another start time on every look.
cat > "$STUBS/docker" <<'STUB'
#!/bin/bash
case "$1" in
  compose) echo "${@: -1}" ;;
  run) for f in $STUB_FILES; do echo "$(echo "body of $f" | sha256sum | cut -d' ' -f1)  $f"; done ;;
  inspect)
    svc="${@: -1}" status=running started=t0 image="ghcr.io/x/server:$IMAGE_TAG"
    if [ "$svc" = "${STUB_SICK:-}" ]; then
      echo x >> "$STUB_DIR/looks"
      case "$STUB_SICKNESS" in
        restarting) status=restarting ;;
        looping) started="t$(wc -l < "$STUB_DIR/looks" | tr -d ' ')" ;;
        restarted-once) [ "$(wc -l < "$STUB_DIR/looks")" -gt 1 ] && started=t1 ;;
        old-image) image=ghcr.io/x/server:previous ;;
      esac
    fi
    echo "$status $started $image" ;;
esac
STUB
# STUB_SLOW=n: the first n requests time out, as on a host that is still busy.
cat > "$STUBS/curl" <<'STUB'
#!/bin/bash
url="${@: -1}"
echo "$url" >> "$STUB_DIR/requests"
[ "$(wc -l < "$STUB_DIR/requests")" -le "${STUB_SLOW:-0}" ] && { printf 000; exit 28; }
case "$url" in
  */auth/token)
    grep -o '"username":"[^"]*"' <<<"$*" >> "$STUB_DIR/names"
    code="${STUB_LOGIN:-401}"
    # STUB_LIMITED=n: the first n logins are rate limited.
    [ "$(wc -l < "$STUB_DIR/names")" -le "${STUB_LIMITED:-0}" ] && code=429
    printf 'HTTP/2 %s \r\n' "$code"
    [ "$code" = 429 ] && printf 'retry-after: 1\r\n'
    printf '\r\n%s' "$code" ;;
  */api/v1/*) printf '%s' "${STUB_LIST:-401}" ;;
  */"${STUB_STALE:-none}") echo "<html>index</html>" ;;
  *) echo "body of ${url##*/}" ;;
esac
STUB
chmod +x "$STUBS/docker" "$STUBS/curl"

fails=0
smoke() { # <accept|refuse> <text the output must hold> <description>; stub settings come from the environment
  local want="$1" text="$2" what="$3" got=refuse
  rm -f "$WORK/looks" "$WORK/requests" "$WORK/names"
  PATH="$STUBS:$PATH" STUB_DIR="$WORK" STUB_FILES="$FILES" IMAGE_TAG=new APP_DIR="$WORK" \
    SMOKE_SETTLE_SECONDS=0 SMOKE_PAUSE_SECONDS=0 bash "$SCRIPT" > "$WORK/out" 2>&1 && got=accept
  if [[ "$got" == "$want" ]] && grep -qF -- "$text" "$WORK/out"; then
    echo "ok   - $what"
  else
    echo "FAIL - $what (got $got)"; sed 's/^/       /' "$WORK/out"; fails=$((fails + 1))
  fi
}

smoke accept "round 1" "a working release passes in the first round"
STUB_LOGIN=500 smoke refuse "HTTP 500" "a login that answers 500"
if [[ "$(sort -u "$WORK/names" | wc -l)" -eq 4 && "$(wc -l < "$WORK/names")" -eq 4 ]]; then
  echo "ok   - four attempts, four user names (a name can be used up from outside)"
else
  echo "FAIL - user names: $(tr '\n' ' ' < "$WORK/names")"; fails=$((fails + 1))
fi
STUB_LOGIN=429 smoke accept "UNPROVEN: login (still" "a login limited for good does not roll back, but warns"
STUB_LIMITED=2 smoke accept "SMOKE OK: new (round 3)" "a login limited for a while is retried"
STUB_LIMITED=2 STUB_LOGIN=500 smoke refuse "HTTP 500" "a limit does not hide a login that then answers 500"
STUB_LOGIN=429 STUB_SICK=worker STUB_SICKNESS=restarting smoke refuse "worker is restarting" "a limited login does not excuse a dead worker"
STUB_LIST=429 smoke accept "UNPROVEN: lists" "lists limited for good (a shop behind one address) do not roll back"
STUB_LIST=502 smoke refuse "HTTP 502" "a list that answers 502"
STUB_LIST=200 smoke refuse "HTTP 200" "a list that answers without a token"
STUB_STALE=sqlite3.wasm smoke refuse "/sqlite3.wasm is not" "index.html served in place of a missing file"
STUB_SICK=worker STUB_SICKNESS=restarting smoke refuse "worker is restarting" "a worker that waits to be restarted"
STUB_SICK=worker STUB_SICKNESS=looping smoke refuse "worker did not stay up" "a worker that crashes between two looks"
STUB_SICK=api-2 STUB_SICKNESS=old-image smoke refuse "api-2 runs" "an instance left on the previous release"
STUB_SICK=worker STUB_SICKNESS=restarted-once smoke accept "round 2" "a worker that restarted once and then stays up"
STUB_SLOW=2 smoke accept "round 2" "a slow host whose first requests time out"

if [[ "$fails" -ne 0 ]]; then
  echo "$fails check(s) failed"
  exit 1
fi
echo "all post-deploy-smoke checks passed"
