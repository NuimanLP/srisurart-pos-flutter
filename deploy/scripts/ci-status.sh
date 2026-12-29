#!/usr/bin/env bash
# The one required check of each workflow (server-ci-status, flutter-ci-status): did every job that
# had to run succeed? GitHub counts a skipped required check as passed, so this must say no by itself.
#
# Env:  NEEDS      ${{ toJSON(needs) }}
#       EXPECTED   one line per job of `needs`: "<job> <true|false>", true = it had to run.
#                  The workflow computes it from the same facts as the jobs' own `if:`.
# Red when: a job that had to run did not succeed (failed, cancelled, skipped); a job that did not
# have to run failed or was cancelled; a job has no line, a line has no job, or a line says anything
# but true or false (e.g. the change was never classified).
set -euo pipefail

red=0
error() { echo "::error::$1"; red=1; }
declare -A result
while IFS=$'\t' read -r job got; do result[$job]="$got"; done < <(jq -r 'to_entries[] | "\(.key)\t\(.value.result)"' <<<"$NEEDS")
[[ ${#result[@]} -gt 0 ]] || error "no jobs in NEEDS"

while read -r job must rest; do
  [[ -n "$job" ]] || continue
  got="${result[$job]:-}"
  unset "result[$job]"
  if [[ -z "$got" ]]; then error "$job is expected but is not in needs"; continue; fi
  case "$must$rest:$got" in
    true:success | false:success | false:skipped) echo "ok: $job ($got)" ;;
    true:*) error "$job had to run and succeed, but: $got" ;;
    false:*) error "$job: $got" ;;
    *) error "$job: cannot tell whether it had to run ('$must$rest')" ;;
  esac
done <<<"$EXPECTED"
for job in "${!result[@]}"; do error "$job has no line in EXPECTED"; done
exit "$red"
