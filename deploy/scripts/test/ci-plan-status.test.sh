#!/usr/bin/env bash
# Tests for ci-plan.sh and ci-status.sh, on this repository's own files plus a throwaway history.
# Usage: deploy/scripts/test/ci-plan-status.test.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../.." || exit 1
command -v jq > /dev/null || { echo "jq is needed"; exit 1; }
SCRIPTS="$PWD/deploy/scripts"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fails=0
verdict() { # <description> <want> <got> [detail]
  if [[ "$2" == "$3" ]]; then echo "ok   - $1"; else echo "FAIL - $1: got '$3', want '$2' ${4:-}"; fails=$((fails + 1)); fi
}
planned() { sed -n 's/^jobs= \(.*\) $/\1/p' "$WORK/out"; rm -f "$WORK/out"; }

# ── the light plan, by path ───────────────────────────────────────────────────────────────────────
light() { EVENT=paths GITHUB_OUTPUT="$WORK/out" "$SCRIPTS/ci-plan.sh" "$1" > /dev/null; planned; } # paths on stdin
is() { # <server jobs> <flutter jobs> <path>...
  local s="$1" f="$2"; shift 2
  verdict "$*" "$s | $f" "$(printf '%s\n' "$@" | light server) | $(printf '%s\n' "$@" | light flutter)"
}
EVERY_S="lint audit unit ci-guards integration nginx-check deploy-rehearsal schema-rollback build-image"
EVERY_F="analyze test coverage deps-audit codegen-check web-bundle build-web web-shell e2e"
ON_MAIN="${EVERY_S/audit/audit image-scan}" # plus the images we only run

SERVER="lint unit integration" CLIENT="analyze test"
is "$EVERY_S" "$EVERY_F" new-folder/anything.txt
is "$EVERY_S" "$EVERY_F" docs/status.md deploy/brand-new/config.yml
is "$EVERY_S" "$EVERY_F" .github/workflows/brand-new.yml
is "$EVERY_S" "$EVERY_F" ""
is none none docs/status.md CLAUDE.md
is none "$CLIENT" frontend/lib/main.dart
is none "$CLIENT codegen-check" frontend/lib/data/db/tables.dart
is none "$CLIENT web-bundle build-web web-shell" frontend/web/sw.js
is none web-shell frontend/web_test/update_notice.spec.mjs
is none "web-bundle e2e" frontend/e2e/app.mjs
is ci-guards "$EVERY_F" .github/workflows/flutter.yml
is "$EVERY_S" none .github/workflows/server.yml
is "$SERVER" none server/src/sales/sales.service.ts
is "lint unit ci-guards integration schema-rollback" none server/src/db/migrations/1788652800099-new.ts
is "lint audit unit integration deploy-rehearsal build-image" none server/Dockerfile
is "ci-guards nginx-check deploy-rehearsal" none deploy/scripts/restore-db.sh
is ci-guards none deploy/image-findings.txt
is "ci-guards deploy-rehearsal" none deploy/ansible/deploy.yml
is "$SERVER" "$CLIENT" docs/Backend_design/fixtures/drawer-cash/agreement.json
is "$SERVER" "$CLIENT" docs/Backend_design/fixtures/server-responses/products.json
is "$SERVER" "$CLIENT" frontend/lib/main.dart server/src/sales/sales.service.ts

# A file that a test or a CI step reads from another folder must run that test. The references are read
# from the sources, so a new one without a rule fails here and not months later.
reads() { # <workflow> <one of these jobs must run> <base folder of the relative paths> <pattern> <files...>
  local workflow="$1" jobs="$2" base="$3" pattern="$4" ref path plan job hit
  shift 4
  while IFS= read -r ref; do
    path=$(realpath -m --relative-to=. "$base/${ref%%\$*}")
    [[ -e "$path" ]] || continue
    if [[ -d "$path" ]]; then path=$(git ls-files "$path" | head -n 1); fi
    checked=$((checked + 1)) hit=0 plan=" $(light "$workflow" <<<"$path") "
    for job in $jobs; do [[ "$plan" != *" $job "* ]] || hit=1; done
    [[ "$hit" == 1 ]] || { echo "FAIL - $path is read by '$jobs', but changing it runs:$plan"; fails=$((fails + 1)); }
  done < <(git ls-files "$@" | xargs grep -hoE "$pattern" | sed -E 's/^[^.dfs]*//' | sort -u)
}
checked=0
reads flutter test frontend "['\"]\.\./(docs|deploy|server)/[^'\"]+" 'frontend/test/*.dart'
reads flutter web-bundle frontend "\.\./deploy/[A-Za-z0-9_./-]+" .github/workflows/flutter.yml
reads server "unit integration" server/test "['\"\`]\.\./\.\./(docs|deploy|frontend)/[^'\"\`]+" 'server/test/*.ts'
reads server "unit integration" server/src/x "['\"\`]\.\./\.\./\.\./(docs|deploy|frontend)/[^'\"\`]+" 'server/src/*.ts'
reads server "ci-guards nginx-check schema-rollback" . "deploy/scripts/[A-Za-z0-9_./-]+\.sh" .github/workflows/server.yml
[[ "$checked" -ge 15 ]] || { echo "FAIL - only $checked references found, the patterns no longer match"; fails=$((fails + 1)); }
echo "ok   - $checked files read across folders checked"

# Every job of the plan exists in the workflow and asks for its own name; the status job needs it.
for workflow in server flutter; do
  jobs="$ON_MAIN publish-image"; [[ "$workflow" == server ]] || jobs="$EVERY_F"
  for job in $jobs; do
    text=$(sed -n "/^  $job:\$/,/^    steps:/p" ".github/workflows/$workflow.yml")
    [[ "$text" == *"contains(needs.changes.outputs.jobs, ' $job ')"* ]] || { echo "FAIL - $workflow.yml: job $job does not ask the plan"; fails=$((fails + 1)); }
    sed -n "/^  $workflow-ci-status:/,/^    steps:/p" ".github/workflows/$workflow.yml" | grep '^    needs:' | grep -qE "[[ ]${job}[],]" ||
      { echo "FAIL - $workflow-ci-status does not need $job"; fails=$((fails + 1)); }
  done
done

# No release image before every other job has its say: a job the publisher does not wait for can turn red
# after the push. build-web looks only at its direct needs; publish-image needs all that build-image needs.
needs_of() { sed -n "/^  $2:\$/,/^    steps:/s/^    needs: \[\(.*\)\]\$/\1/p" ".github/workflows/$1.yml" | tr -d ' ' | tr ',' '\n'; }
waits() { # <workflow> <publisher> <its needs>
  verdict "$2 waits for every job" "" "$(comm -23 <(needs_of "$1" "$1-ci-status" | grep -vx "$2" | sort) <(sort -u <<<"$3") | xargs)"
}
waits flutter build-web "$(needs_of flutter build-web)"
waits server publish-image "$(needs_of server publish-image; needs_of server build-image)"

# ── the level, by event ───────────────────────────────────────────────────────────────────────────
mkdir "$WORK/bin" "$WORK/repo"
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/bash
# STUB_TREE: the tree an artifact exists for; STUB_RUN: "<event> <conclusion> <path>" of its run
[ "${STUB_FAIL:-}" = api ] && exit 1
case "$2" in
  */artifacts\?name=tested-server-$STUB_TREE\&*) [ -n "$STUB_TREE" ] || exit 0
    jq -r "${@: -1}" <<<"{\"artifacts\":[{\"expired\":false,\"workflow_run\":{\"id\":7,\"repository_id\":1,\"head_repository_id\":${STUB_FROM:-1}}}]}" ;;
  */artifacts*) jq -r "${@: -1}" <<<'{"artifacts":[]}' ;;
  */runs/7) echo "$STUB_RUN" ;;
esac
STUB
chmod +x "$WORK/bin/gh"
cd "$WORK/repo" || exit 1
git init -q -b main . && git config user.name t && git config user.email t@example.invalid
mkdir -p server/src docs && echo 1 > server/src/a.ts && git add . && git commit -qm base
BASE=$(git rev-parse HEAD)
git checkout -q -b work && echo 2 > server/src/a.ts && git commit -qam change
git checkout -q main && git merge -q --no-ff -m merge work
CODE=$(git rev-parse HEAD)
git checkout -q -b docs "$BASE" && echo 1 > docs/a.md && git add . && git commit -qm docs
git checkout -q main && git reset -q --hard "$BASE" && git merge -q --no-ff -m merge docs
DOCS=$(git rev-parse HEAD)
STUB_RUN="pull_request success .github/workflows/server.yml" STUB_TREE=""
export STUB_RUN STUB_TREE
event() { # <want> <description> <commit> <event> <ref> [base branch]
  local log
  git checkout -q --detach "$3"
  log=$(PATH="$WORK/bin:$PATH" GITHUB_OUTPUT="$WORK/out" EVENT="$4" REF="$5" BASE_REF="${6:-}" BEFORE="${BEFORE:-$BASE}" \
    SHA="$3" REPO=o/r "$SCRIPTS/ci-plan.sh" server 2>&1)
  verdict "$2" "$1" "$(planned)" "$log"
}
event "$ON_MAIN" "pull request into main: every job" "$CODE" pull_request refs/pull/1/merge main
event "$ON_MAIN publish-image" "push to main: every job" "$CODE" push refs/heads/main
event integration "docs-only pull request into main" "$DOCS" pull_request refs/pull/1/merge main
event none "docs-only push to main" "$DOCS" push refs/heads/main
BEFORE=0000000000000000000000000000000000000000 event "$ON_MAIN publish-image" "push to main without a known start" "$CODE" push refs/heads/main
event "$ON_MAIN publish-image" "by hand on main" "$CODE" workflow_dispatch refs/heads/main
event "${ON_MAIN% build-image}" "by hand on a branch: no image" "$CODE" workflow_dispatch refs/heads/work
event "$SERVER" "pull request into develop: the light plan" "$CODE" pull_request refs/pull/1/merge develop
event "$SERVER" "push to develop, tree never seen in a pull request" "$CODE" push refs/heads/develop
BEFORE=0000000000000000000000000000000000000000 event "${EVERY_S% build-image}" "push to develop without a known start" "$CODE" push refs/heads/develop
STUB_TREE=$(git rev-parse "$CODE^{tree}")
event none "push to develop, the pull request passed with this tree" "$CODE" push refs/heads/develop
event "$ON_MAIN publish-image" "that record never spares main" "$CODE" push refs/heads/main
STUB_FROM=2 event "$SERVER" "a record made by a fork does not count" "$CODE" push refs/heads/develop
STUB_RUN="pull_request failure .github/workflows/server.yml" event "$SERVER" "a record of a failed run does not count" "$CODE" push refs/heads/develop
STUB_RUN="pull_request success .github/workflows/other.yml" event "$SERVER" "a record made by another workflow does not count" "$CODE" push refs/heads/develop
STUB_FAIL=api event "$SERVER" "GitHub does not answer" "$CODE" push refs/heads/develop

# ── ci-status.sh ──────────────────────────────────────────────────────────────────────────────────
status() { # <green|red> <description> <plan> <job=result>...
  local want="$1" what="$2" jobs="$3" got=red text
  shift 3
  text=$(NEEDS=$(jq -n '[$ARGS.positional[] | split("=") | {key: .[0], value: {result: .[1]}}] | from_entries' --args "$@") \
    ALWAYS="changes" JOBS="$jobs" "$SCRIPTS/ci-status.sh" 2>&1) && got=green
  verdict "$what" "$want" "$got" "$text"
}
status green "planned job ran, the other was skipped" " unit " changes=success unit=success image=skipped
status green "nothing planned" " none " changes=success unit=skipped image=skipped
status red "a planned job was skipped" " unit " changes=success unit=skipped image=skipped
status red "a planned job was cancelled" " unit " changes=success unit=cancelled image=skipped
status red "a planned job failed" " unit " changes=success unit=failure image=skipped
status red "a planned job is missing from needs" " unit new " changes=success unit=success image=skipped
status red "a job outside the plan was cancelled" " unit " changes=success unit=success image=cancelled
status red "no plan" "" changes=success unit=skipped image=skipped
status red "the plan job itself failed" "" changes=failure unit=skipped image=skipped

if [[ "$fails" -ne 0 ]]; then echo "$fails check(s) failed"; exit 1; fi
echo "all ci-plan and ci-status checks passed"
