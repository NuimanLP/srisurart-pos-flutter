#!/usr/bin/env bash
# Tests for ci-reuse.sh (stub `gh`, a real throwaway git history) and ci-status.sh.
# Usage: deploy/scripts/test/ci-reuse-status.test.sh
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
command -v jq > /dev/null || { echo "jq is needed"; exit 1; }
fails=0
verdict() { # <description> <want> <got> [detail]
  if [[ "$2" == "$3" ]]; then echo "ok   - $1"; else echo "FAIL - $1: got '$3', want '$2' ${4:-}"; fails=$((fails + 1)); fi
}

# ── ci-reuse.sh ───────────────────────────────────────────────────────────────────────────────────
mkdir "$WORK/bin" "$WORK/repo"
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
[ "${STUB_FAIL:-}" = api ] && exit 1
filter="${@: -1}"
case "$*" in
  */runs/7/jobs*) printf '%s' "$STUB_JOBS" | jq -r "$filter" ;;
  *"head_sha=$STUB_SHA"*) printf '%s' "$STUB_RUNS" | jq -r "$filter" ;;
  *) echo '{"workflow_runs":[]}' | jq -r "$filter" ;;
esac
STUB
chmod +x "$WORK/bin/gh"
cd "$WORK/repo" || exit 1
git init -q -b main . && git config user.name t && git config user.email t@example.invalid
echo 1 > a && git add a && git commit -qm base
git checkout -q -b develop && echo 2 > a && git commit -qam change
STUB_SHA=$(git rev-parse HEAD)
git checkout -q main && git merge -q --no-ff -m release develop
export STUB_SHA
jobs() { jq -n '{total_count: ($ARGS.positional | length), jobs: [$ARGS.positional[] | split("=") | {name: .[0], conclusion: .[1]}]}' --args "$@"; }
STUB_RUNS=$(jq -n '{workflow_runs: [{id: 7, conclusion: "success", created_at: (now | todate)}]}')
STUB_JOBS=$(jobs unit=success integration=success "server image (x)=skipped")
export STUB_RUNS STUB_JOBS
reuse() { # <want> <description>; settings come from the environment
  local got
  got=$(PATH="$WORK/bin:$PATH" GITHUB_OUTPUT="$WORK/out" EVENT="${EVENT:-push}" REF="${REF:-refs/heads/main}" \
    BASE_REF="${BASE_REF:-}" REPO=o/r WORKFLOW=server.yml MAY_SKIP='^server image' bash "$SCRIPTS/ci-reuse.sh")
  verdict "$2" "$1" "$(sed -n 's/^reuse=//p' "$WORK/out")" "$got"
  rm -f "$WORK/out"
}
reuse true "the release's tree passed on develop"
EVENT=pull_request REF=refs/pull/1/merge BASE_REF=main reuse true "the release pull request"
EVENT=pull_request REF=refs/pull/1/merge BASE_REF=develop reuse false "a pull request into develop"
REF=refs/heads/develop reuse false "a push to develop"
EVENT=workflow_dispatch reuse false "a run started by hand"
STUB_FAIL=api reuse false "GitHub does not answer"
STUB_RUNS='{"workflow_runs":[]}' reuse false "no successful run"
STUB_RUNS='{"workflow_runs":[{"id":7,"conclusion":"success","created_at":"2020-01-01T00:00:00Z"}]}' reuse false "an old run"
STUB_JOBS=$(jobs unit=skipped integration=skipped) reuse false "a green run of a docs-only push that skipped the tests"
STUB_JOBS=$(jobs unit=success integration=cancelled) reuse false "a run with a cancelled job"
STUB_JOBS=$(jobs unit=success | jq '.total_count = 2') reuse false "a job list that is not complete"
echo 3 > b && git add b && git commit -q --amend --no-edit
reuse false "a merge that changed something itself"
git checkout -q -B main "$STUB_SHA"
reuse false "a commit that is not a merge"

# ── ci-status.sh ──────────────────────────────────────────────────────────────────────────────────
status() { # <green|red> <description> <expected lines> <job=result>...
  local want="$1" what="$2" expected="$3" got=red text
  shift 3
  text=$(NEEDS=$(jq -n '[$ARGS.positional[] | split("=") | {key: .[0], value: {result: .[1]}}] | from_entries' --args "$@") \
    EXPECTED="$expected" bash "$SCRIPTS/ci-status.sh" 2>&1) && got=green
  verdict "$what" "$want" "$got" "$text"
}
E=$'unit true\nimage false\n'
status green "needed job ran, the other was skipped" "$E" unit=success image=skipped
status green "both ran" "$E" unit=success image=success
status red "a needed job was skipped" "$E" unit=skipped image=skipped
status red "a needed job was cancelled" "$E" unit=cancelled image=skipped
status red "a needed job failed" "$E" unit=failure image=skipped
status red "a job that did not have to run was cancelled" "$E" unit=success image=cancelled
status red "a job without a line" "$E" unit=success image=skipped new=skipped
status red "a line without a job" "$E" unit=success
status red "a change that was never classified" $'unit \nimage false\n' unit=skipped image=skipped
status red "no jobs at all" ""

if [[ "$fails" -ne 0 ]]; then echo "$fails check(s) failed"; exit 1; fi
echo "all ci-reuse and ci-status checks passed"
