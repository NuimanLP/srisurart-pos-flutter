#!/usr/bin/env bash
# Tests for pr-changes-kind.sh and push-changes-kind.sh, against this repository's own files.
# Usage: deploy/scripts/test/pr-changes-kind.test.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../.." || exit 1
OUT=$(mktemp)
trap 'rm -f "$OUT"' EXIT
fails=0

kinds() { # paths on stdin → "frontend server ci deploy", the ones that are true
  : > "$OUT"
  GITHUB_OUTPUT="$OUT" deploy/scripts/pr-changes-kind.sh > /dev/null
  sed -n 's/=true$//p' "$OUT" | paste -sd' ' -
}
is() { # <want> <path>...
  local want="$1" got
  shift
  got=$(printf '%s\n' "$@" | kinds)
  if [[ "$got" == "$want" ]]; then echo "ok   - $* → ${want:-nothing}"; else
    echo "FAIL - $*: got '${got}', want '$want'"; fails=$((fails + 1)); fi
}
ALL="frontend server ci deploy"

is "$ALL" new-folder/anything.txt
is "$ALL" deploy/brand-new/config.yml
is "$ALL" docs/status.md new-folder/anything.txt
is "$ALL" .github/workflows/brand-new.yml
is "$ALL" ""
is "" docs/status.md CLAUDE.md
is "frontend" frontend/lib/main.dart
is "frontend" deploy/version-web-build.sh
is "server" server/src/sales/sales.service.ts
is "server ci deploy" server/src/db/migrations/1788652800099-new.ts
is "server ci deploy" deploy/scripts/restore-db.sh
is "ci deploy" deploy/compose/vm.override.yml
is "frontend server" docs/Backend_design/fixtures/drawer-cash/agreement.json
is "frontend server" frontend/lib/main.dart server/src/sales/sales.service.ts

# A file that a test or a CI job of one side reads must run that side. Read from the sources, so a new
# reference without a rule fails here and not months later.
reads() { # <side> <base folder of the relative paths> <pattern> <files...>
  local side="$1" base="$2" pattern="$3" ref path
  shift 3
  while IFS= read -r ref; do
    path=$(realpath -m --relative-to=. "$base/${ref%%\$*}")
    [[ -e "$path" ]] || continue
    if [[ -d "$path" ]]; then path=$(git ls-files "$path" | head -n 1); fi
    checked=$((checked + 1))
    [[ " $(kinds <<<"$path") " == *" $side "* ]] || {
      echo "FAIL - the $side side reads $path, but changing it does not run that side"; fails=$((fails + 1)); }
  done < <(git ls-files "$@" | xargs grep -hoE "$pattern" | sed -E 's/^[^.dfs]*//' | sort -u)
}
checked=0
reads frontend frontend "['\"]\.\./(docs|deploy|server)/[^'\"]+" 'frontend/test/*.dart'
reads frontend frontend "\.\./deploy/[A-Za-z0-9_./-]+" .github/workflows/flutter.yml
reads server server/test "['\"\`]\.\./\.\./(docs|deploy|frontend)/[^'\"\`]+" 'server/test/*.ts'
reads server server/src/x "['\"\`]\.\./\.\./\.\./(docs|deploy|frontend)/[^'\"\`]+" 'server/src/*.ts'
reads server . "deploy/scripts/[A-Za-z0-9_./-]+\.sh" .github/workflows/server.yml
if [[ "$checked" -lt 15 ]]; then echo "FAIL - only $checked references found, the patterns no longer match"; fails=$((fails + 1)); fi
echo "ok   - $checked files read across folders checked"

# On a push: only documents = nothing runs, and a document that a test reads is code.
push() { # <true|false> <path>: a commit that adds only that path
  local want="$1" tree commit got
  tree=$(GIT_INDEX_FILE="$OUT.idx" bash -c "git read-tree HEAD && git update-index --add --cacheinfo 100644,$(git hash-object -w --stdin <<<x),$2 && git write-tree")
  rm -f "$OUT.idx"
  commit=$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
    git commit-tree "$tree" -p HEAD -m test)
  : > "$OUT"
  GITHUB_OUTPUT="$OUT" BEFORE=$(git rev-parse HEAD) SHA="$commit" deploy/scripts/push-changes-kind.sh > /dev/null
  got=$(sed -n 's/^code=//p' "$OUT")
  if [[ "$got" == "$want" ]]; then echo "ok   - push of $2 → code=$want"; else
    echo "FAIL - push of $2: code=$got, want $want"; fails=$((fails + 1)); fi
}
push false docs/new.md
push true new-folder/anything.txt
push true docs/Backend_design/fixtures/new.json
push true docs/ai-form-fill/new.md

if [[ "$fails" -ne 0 ]]; then echo "$fails check(s) failed"; exit 1; fi
echo "all changes-kind checks passed"
