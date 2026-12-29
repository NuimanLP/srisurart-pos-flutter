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
  */api/v1/*)
    path="${url##*/}"
    [ "$path" = token ] && grep -o '"username":"[^"]*"' <<<"$*" >> "$STUB_DIR/names"
    echo x >> "$STUB_DIR/n.$path"
    # A list of answers, one per attempt; the last one stays.
    case "$path" in token) codes=${STUB_LOGIN:-401} ;; products) codes=${STUB_PRODUCTS:-401} ;; *) codes=${STUB_SALES:-401} ;; esac
    set -- $codes
    n=$(wc -l < "$STUB_DIR/n.$path"); [ "$n" -gt $# ] && n=$#
    code="${!n}"
    [ "$code" = 000 ] && { printf 000; exit 28; }
    printf 'HTTP/2 %s \r\n' "$code"
    [ "$code" = 429 ] && printf 'retry-after: 0\r\n'
    printf '\r\n%s' "$code" ;;
  */"${STUB_STALE:-none}") echo "<html>index</html>" ;;
  *) echo "body of ${url##*/}" ;;
esac
STUB
chmod +x "$STUBS/docker" "$STUBS/curl"

fails=0
# Without waiting time the script does its minimum of three rounds, on any machine.
smoke() { # <accept|refuse> <text the output must hold> <description>; stub settings come from the environment
  local want="$1" text="$2" what="$3" got=refuse
  rm -f "$WORK/looks" "$WORK/requests" "$WORK/names" "$WORK"/n.*
  PATH="$STUBS:$PATH" STUB_DIR="$WORK" STUB_FILES="$FILES" IMAGE_TAG=new APP_DIR="$WORK" \
    SMOKE_SETTLE_SECONDS=0 SMOKE_PAUSE_SECONDS=0 SMOKE_GIVE_UP_SECONDS=0 bash "$SCRIPT" > "$WORK/out" 2>&1 && got=accept
  if [[ "$got" == "$want" ]] && grep -qF -- "$text" "$WORK/out"; then
    echo "ok   - $what"
  else
    echo "FAIL - $what (got $got)"; sed 's/^/       /' "$WORK/out"; fails=$((fails + 1))
  fi
}

smoke accept "round 1" "a working release passes in the first round"
STUB_LOGIN=500 smoke refuse "HTTP 500" "a login that answers 500"
STUB_LOGIN="500 429" smoke refuse "FAILED for new: login" "500, then rate limited for good: the 500 is not forgotten"
if [[ "$(wc -l < "$WORK/names")" -eq 3 && "$(sort -u "$WORK/names" | wc -l)" -eq "$(wc -l < "$WORK/names")" ]]; then
  echo "ok   - another user name for every attempt (a name can be used up from outside)"
else
  echo "FAIL - user names: $(tr '\n' ' ' < "$WORK/names")"; fails=$((fails + 1))
fi
STUB_LOGIN=429 smoke accept "UNPROVEN: login (still" "a login limited for good does not roll back, but warns"
STUB_LOGIN="429 429 401" smoke accept "SMOKE OK: new (round 3)" "a login limited for a while is retried"
STUB_LOGIN="500 429 401" smoke accept "SMOKE OK: new (round 3)" "a login that failed and then works passes"
STUB_LOGIN="429 500" smoke refuse "HTTP 500" "a limit does not hide a login that then answers 500"
STUB_LOGIN=429 STUB_SICK=worker STUB_SICKNESS=restarting smoke refuse "worker is restarting" "a limited login does not excuse a dead worker"
STUB_PRODUCTS=429 STUB_SALES=429 smoke accept "UNPROVEN: products sales" "lists limited for good (a shop behind one address) do not roll back"
STUB_PRODUCTS=429 smoke accept "UNPROVEN: products" "one list right, the other limited for good: unproven, not broken"
STUB_PRODUCTS=429 STUB_SALES=200 smoke refuse "sales without a token answered HTTP 200" "one list open to everyone while the other is limited"
STUB_PRODUCTS=429 STUB_SALES=000 smoke refuse "FAILED for new: products sales" "one list limited, the other without any answer"
STUB_SALES="200 429" smoke refuse "FAILED for new: sales" "a list that was open once and is then limited"
STUB_PRODUCTS=502 smoke refuse "HTTP 502" "a list that answers 502"
STUB_PRODUCTS="502 502 401" smoke accept "round 3" "502 while the host is still starting"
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
