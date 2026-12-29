#!/usr/bin/env bash
# The one required check of each workflow (server-ci-status, flutter-ci-status): did every job that
# had to run succeed? GitHub counts a skipped required check as passed, so this must say no by itself.
#
# Env:  NEEDS    ${{ toJSON(needs) }}
#       ALWAYS   the jobs that run whatever changed
#       JOBS     the jobs ci-plan.sh planned (" none " = no other)
# Red when: a job that had to run did not succeed (failed, cancelled, skipped); any other job failed or
# was cancelled; a planned job is not in `needs`; there is no plan (job `changes` broke).
set -euo pipefail

red=0
error() { echo "::error::$1"; red=1; }
declare -A result
while IFS=$'\t' read -r job got; do result[$job]="$got"; done < <(jq -r 'to_entries[] | "\(.key)\t\(.value.result)"' <<<"$NEEDS")
[[ "${JOBS:-}" == *[a-z]* ]] || error "no plan: ci-plan.sh gave no answer"

must=" $ALWAYS ${JOBS/ none / } "
for job in $must; do
  got="${result[$job]:-not in needs}"
  if [[ "$got" == success ]]; then echo "ok: $job"; else error "$job had to run and succeed, but: $got"; fi
done
for job in "${!result[@]}"; do
  [[ "$must" != *" $job "* ]] || continue
  case "${result[$job]}" in
    skipped | success) echo "not needed: $job (${result[$job]})" ;;
    *) error "$job: ${result[$job]}" ;;
  esac
done
exit "$red"
