#!/usr/bin/env bash
# watch_tests.sh <events.json> <flutter test ... --file-reporter json:events.json>
#
# Runs the tests and stops them when nothing has happened for two minutes, naming the test that hangs.
# `flutter test --timeout` cannot do that: its clock runs inside the test's own process, and an endless
# loop never lets it tick (and testWidgets brings its own limit of ten minutes).
set -uo pipefail
events="$1"
shift
QUIET="${TEST_QUIET_SECONDS:-120}"

: > "$events"
setsid "$@" &
tests=$!
size=0 since=$SECONDS
while kill -0 "$tests" 2>/dev/null; do
  sleep 2
  now=$(stat -c %s "$events")
  if [[ "$now" != "$size" ]]; then size="$now" since=$SECONDS; fi
  if ((SECONDS - since >= QUIET)); then
    jq -rR 'fromjson? // empty' "$events" | jq -rs --arg quiet "$QUIET" '
      (map(select(.type == "suite") | {key: "\(.suite.id)", value: .suite.path}) | from_entries) as $path
      | (map(select(.type == "testDone") | .testID)) as $done
      | map(select(.type == "testStart" and (.test.id | IN($done[]) | not)) | .test)[]
      | "::error::hangs, no sign of life for \($quiet) s: \($path["\(.suiteID)"] // "") \(.name)"'
    kill -KILL -- "-$tests"
    wait "$tests" 2>/dev/null
    exit 1
  fi
done
wait "$tests"
