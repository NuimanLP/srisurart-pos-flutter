#!/usr/bin/env bash
# Which jobs does this CI run need? Job `changes` of server.yml and flutter.yml asks; every other job's
# `if:` looks itself up in the answer, and ci-status.sh demands success from exactly these jobs.
#
#   ci-plan.sh <server|flutter>
#
# Env:  EVENT, REF, BASE_REF, BEFORE, SHA   from the github context (needs the commits checked out)
#       REPO, GH_TOKEN                      for the push to develop: was this tree tested already?
# Out:  jobs=" lint unit "  (" none " when nothing has to run), shards=[...], tree=<sha>
#       on $GITHUB_OUTPUT (stdout if unset)
#
# The gate for the shop is `main` (owner, 2026-12-29):
#   * pull request into main, push to main, run by hand: every job. Only a docs-only change is let off.
#   * pull request into develop: what tells within minutes that the change is sound, chosen by the
#     files it touches (light_jobs below). A path without a rule runs every job.
#   * push to develop: nothing when the pull request passed with this very tree, else as above.
set -euo pipefail

workflow="$1"
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
out="${GITHUB_OUTPUT:-/dev/stdout}"
case "$workflow" in
  server) ALL="lint audit image-scan unit ci-guards integration nginx-check deploy-rehearsal schema-rollback build-image publish-image" ;;
  flutter) ALL="analyze test coverage deps-audit codegen-check web-bundle build-web web-shell e2e" ;;
  *) echo "usage: ci-plan.sh <server|flutter>"; exit 2 ;;
esac

declare -A plan=()
need() { local job; for job in "$@"; do plan[$job]=1; done; }

# image-scan is not among them: a hole somebody published last night is no fault of the pull request. It
# waits for main and for weekly.yml.
# The jobs a change to develop needs, by path (one per line on stdin). First match wins. Jobs of both
# workflows are named side by side; the other workflow's names are dropped in the end.
light_jobs() {
  local f seen=0
  local server="lint unit integration" client="analyze test"
  local every_server="lint audit unit ci-guards integration nginx-check deploy-rehearsal schema-rollback build-image"
  local every_client="analyze test coverage deps-audit codegen-check web-bundle build-web web-shell e2e"
  # shellcheck disable=SC2086 # lists of job names, meant to split
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    seen=1
    case "$f" in
      # ── documents: nothing, except the ones a test reads ────────────────────────────────────────
      docs/Backend_design/fixtures/*) need $server $client ;;
      docs/ai-form-fill/*) need $client ;;
      docs/* | *.md) ;;

      # ── the client ──────────────────────────────────────────────────────────────────────────────
      # The server's tests import these backups.
      frontend/test/fixtures/synthetic_snapshot_* | frontend/test/fixtures/app_export_*) need $server $client ;;
      frontend/assets/certs/pos-ca.crt) need $client nginx-check ;; # compared with deploy/gatus-ca
      frontend/pubspec.*) need $client codegen-check deps-audit ;;
      frontend/lib/data/db/*) need $client codegen-check ;;
      frontend/web/*) need $client build-web web-shell ;;
      deploy/version-web-build.sh) need $client build-web ;;
      frontend/e2e/*) need e2e ;;
      frontend/web_test/*) need web-shell ;;
      frontend/tool/* | frontend/coverage_baseline.txt | .github/workflows/flutter.yml) need $every_client ci-guards ;;
      frontend/*) need $client ;;
      deploy/web.Dockerfile) need $client build-web audit ;;

      # ── the server ──────────────────────────────────────────────────────────────────────────────
      server/src/db/migrations/*) need $server ci-guards schema-rollback ;;
      server/package.json | server/pnpm-lock.yaml) need $server audit ;;
      server/Dockerfile | server/.dockerignore) need $server audit deploy-rehearsal build-image ;;
      server/docker-compose.yml | server/docker/*)
        need $server audit nginx-check deploy-rehearsal ;;
      server/*) need $server ;;

      # ── deploy and monitoring ───────────────────────────────────────────────────────────────────
      deploy/scripts/pos-deploy.sh | deploy/scripts/post-deploy-smoke.sh | deploy/scripts/backup-db.sh | \
        deploy/scripts/restore-db.sh | deploy/scripts/test/deploy-rehearsal.*) need ci-guards nginx-check deploy-rehearsal ;;
      deploy/scripts/test/old-code-new-schema.sh) need ci-guards schema-rollback ;;
      deploy/scripts/build-test-image.sh) need ci-guards deploy-rehearsal e2e ;;
      deploy/scripts/scan-images.sh | deploy/scripts/test/scan-images.test.sh | deploy/image-findings.txt) need ci-guards ;;
      deploy/scripts/*) need ci-guards nginx-check ;;
      deploy/ansible/* | deploy/compose/vm.override.yml) need ci-guards deploy-rehearsal ;;
      # `unit` reads the alert rules (server/src/metrics/alert-rules.spec.ts).
      deploy/compose/* | deploy/prometheus/* | deploy/prometheus-local/* | deploy/grafana/* | \
        deploy/gatus/* | deploy/gatus-ca/*) need lint unit nginx-check ;;

      # ── the workflows themselves ────────────────────────────────────────────────────────────────
      .github/workflows/server.yml) need $every_server ;;
      .github/workflows/deploy.yml | .github/workflows/android-apk.yml | .github/workflows/weekly.yml | .github/actionlint.yaml | \
        .github/dependabot.yml) need ci-guards ;;

      *)
        echo "no rule for '$f': every job"
        need $every_server $every_client ;;
    esac
  done
  if [[ "$seen" == 0 ]]; then
    echo "no changed paths: every job"
    # shellcheck disable=SC2086
    need $every_server $every_client
  fi
}

code_changed() { # <before> <after>: false only for a docs-only range (one rule for CI and deploy.yml)
  [[ "$(GITHUB_OUTPUT=/dev/stdout BEFORE="$1" SHA="$2" "$here/push-changes-kind.sh" | sed -n 's/^code=//p')" != false ]]
}

# ci-status passed on a pull request of this repository with this very tree. The record is an artifact
# named after the tree, uploaded by the status job. Any doubt or error = not tested.
tested_in_pull_request() {
  local run
  run=$(gh api "repos/$REPO/actions/artifacts?name=tested-$workflow-$1&per_page=1" --jq '.artifacts[0]
    | select(.expired == false and .workflow_run.repository_id == .workflow_run.head_repository_id) | .workflow_run.id') || return 1
  [[ "$run" =~ ^[0-9]+$ ]] || return 1
  [[ "$(gh api "repos/$REPO/actions/runs/$run" --jq '"\(.event) \(.conclusion) \(.path)"')" == \
    "pull_request success .github/workflows/$workflow.yml" ]] || return 1
  echo "::notice::This tree passed in its pull request: https://github.com/$REPO/actions/runs/$run"
}

tree=""
if [[ "${EVENT:-}" == paths ]]; then # for the tests: the light plan for the paths on stdin
  light_jobs
else
  tree=$(git rev-parse 'HEAD^{tree}')
  case "$EVENT:$REF:${BASE_REF:-}" in
    workflow_dispatch:*)
      # shellcheck disable=SC2086
      need $ALL
      [[ "$REF" == refs/heads/main ]] || unset 'plan[build-image]' 'plan[publish-image]' ;;
    push:refs/heads/main:*)
      # shellcheck disable=SC2086
      if code_changed "$BEFORE" "$SHA"; then need $ALL; fi ;;
    pull_request:*:main)
      # shellcheck disable=SC2086
      if code_changed 'HEAD^1' HEAD; then need $ALL; fi
      need integration # the cross-tenant tests: on every pull request into main, whatever it touches
      unset 'plan[publish-image]' ;;
    *)
      from='HEAD^1'
      if [[ "$EVENT" == push ]]; then
        from="$BEFORE"
        # Unknown start (new branch, force-push): the empty list below plans every job.
        git cat-file -e "$from^{commit}" 2>/dev/null || from=HEAD
      fi
      if [[ "$EVENT" == push ]] && tested_in_pull_request "$tree"; then
        echo "nothing to repeat"
      else
        light_jobs < <(git diff --no-renames --name-only "$from" HEAD)
      fi
      # An image from develop would be pushed: never.
      [[ "$EVENT" != push ]] || unset 'plan[build-image]' 'plan[build-web]' ;;
  esac
fi

[[ -z "${plan[build-web]:-}${plan[e2e]:-}" ]] || need web-bundle # both use its files

jobs=""
for job in $ALL; do [[ -z "${plan[$job]:-}" ]] || jobs+=" $job"; done
shards='[0, 1, 2, 3]'
[[ "$jobs " != *" coverage "* ]] || shards='[0, 1, 2, 3, "browser"]'
{
  echo "jobs=${jobs:- none} "
  echo "shards=$shards"
  echo "tree=$tree"
} | tee -a "$out"
