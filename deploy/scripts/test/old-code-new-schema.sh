#!/usr/bin/env bash
# Can the shop still go back to the release it runs now, once this checkout has migrated the database?
# There are no down-migrations: a rollback runs the OLD code on the NEW schema. So: the end-to-end tests
# of the live release (main), its own code and its own test files, on a database migrated by this checkout.
#
#   old-code-new-schema.sh <live commit>
#
# Needs: the compose Postgres and Redis up and empty, dependencies installed and built in server/.
#
# Red = the migration is not additive (typical: a new NOT NULL column without a default, a renamed or
# dropped column, a narrower CHECK). Do it in two releases: first add, in a later one remove.
# If the shop must not go back past this release on purpose, move ROLLBACK_FLOOR (pos-deploy.sh) to a
# commit after the live one and reinstall pos-deploy on the hosts; this check then stands aside.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../.."

live=$(git rev-parse --verify "$1^{commit}")
git diff --name-status "$live" HEAD -- server/src/db/migrations
floor=$(sed -n 's/^readonly ROLLBACK_FLOOR="\([0-9a-f]\{40\}\)"$/\1/p' deploy/scripts/pos-deploy.sh)
[[ -n "$floor" ]] || { echo "::error::no ROLLBACK_FLOOR in pos-deploy.sh"; exit 1; }
if ! git merge-base --is-ancestor "$floor" "$live"; then
  echo "::warning::pos-deploy refuses to go back to the live release $live (ROLLBACK_FLOOR $floor): not checked"
  exit 0
fi

(cd server && DATABASE_URL=postgres://postgres:dev-only-postgres@127.0.0.1:5432/pos pnpm db:migrate)

old=$(mktemp -d)
trap 'rm -rf "$old"' EXIT
git archive "$live" | tar -x -C "$old"
cd "$old/server"
pnpm install --frozen-lockfile
# What the shop does all day, and what a till sends. Not the suites about the schema itself, backups and
# jobs: those compare with the schema of their own release.
pnpm test:e2e client-request-fixtures sales. returns shifts credit-payments sync-push. people \
  purchase-orders quotes-parked catalogue review-items sale-photos
