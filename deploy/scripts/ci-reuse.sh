#!/usr/bin/env bash
# Has this exact tree already passed the whole workflow on `develop`? Used by the `changes` job of
# server.yml and flutter.yml, so that a release (develop → release PR → main) runs its tests once
# instead of three times.
#
# Env:  EVENT, REF, BASE_REF   github.event_name, github.ref, github.base_ref
#       REPO, WORKFLOW         owner/name and the workflow's file name
#       MAY_SKIP               regex: jobs that a push to develop never runs (the image jobs)
#       GH_TOKEN               needs `actions: read`
# Out:  reuse=true|false on $GITHUB_OUTPUT (stdout if unset)
#
# reuse=true only when ALL of this holds; anything else, any error included, runs the tests:
#   * HEAD is the merge of a release: a pull request into main, or a push to main;
#   * its tree is the tree of the merged commit (HEAD^2), byte for byte;
#   * that commit's push run on develop succeeded, less than 7 days ago;
#   * every job of that run succeeded. A skipped one (a docs-only push skips the tests and is green)
#     counts as not run, except those of MAY_SKIP.
# Checks that depend on the day or on the pull request (CVE scans, secrets, SAST, ci-guards) are not
# reused: the workflows run them again.
set -uo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
emit() { echo "reuse=$1" >> "$out"; echo "reuse=$1 ($2)"; exit 0; }

case "$EVENT:$REF:${BASE_REF:-}" in
  push:refs/heads/main:* | pull_request:*:main) ;;
  *) emit false "not a release" ;;
esac
tested=$(git rev-parse --verify --quiet 'HEAD^2^{commit}') || emit false "HEAD is not a merge commit"
tree=$(git rev-parse --verify --quiet 'HEAD^{tree}') || emit false "no tree"
[[ "$tree" == "$(git rev-parse --verify --quiet "$tested^{tree}")" ]] || emit false "the tree differs from $tested"

run=$(gh api -X GET "repos/$REPO/actions/workflows/$WORKFLOW/runs" \
  -f head_sha="$tested" -f event=push -f branch=develop -f status=success -f per_page=1 \
  --jq '.workflow_runs[0] | select(.conclusion == "success" and (.created_at | fromdate) > now - 7*86400) | .id') \
  || emit false "could not ask for the runs of $tested"
[[ "$run" =~ ^[0-9]+$ ]] || emit false "no recent successful run of $tested on develop"

jobs=$(gh api "repos/$REPO/actions/runs/$run/jobs?per_page=100" --jq '.total_count, (.jobs[] | "\(.conclusion)\t\(.name)")') \
  || emit false "could not read the jobs of run $run"
total=$(head -n 1 <<<"$jobs")
jobs=$(tail -n +2 <<<"$jobs")
[[ "$total" =~ ^[0-9]+$ && "$total" -gt 0 && "$(grep -c . <<<"$jobs")" == "$total" ]] || emit false "incomplete job list of run $run"
while IFS=$'\t' read -r conclusion name; do
  [[ "$conclusion" == success ]] && continue
  [[ "$conclusion" == skipped && "$name" =~ $MAY_SKIP ]] && continue
  emit false "job '$name' of run $run: $conclusion"
done <<<"$jobs"

echo "::notice::Tests not repeated: this tree passed them as $tested, https://github.com/$REPO/actions/runs/$run"
emit true "run $run"
