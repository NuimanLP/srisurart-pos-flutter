#!/usr/bin/env bash
# Which parts of CI does a pull request need? Used by the `changes` job of server.yml and flutter.yml.
# (A push does not use this: push-changes-kind.sh, all or nothing.)
#
# Usage: pr-changes-kind.sh < list-of-changed-paths
# Out:   frontend=, server=, ci=, deploy= (true|false) on $GITHUB_OUTPUT (stdout if unset)
#   frontend — the Flutter jobs            server — lint, unit, nginx-check, image build ...
#   ci       — job ci-guards               deploy — job deploy-rehearsal
#
# A path no rule knows sets ALL of them. So a new folder costs a few minutes until somebody adds a
# rule here, and is never silently untested. Same for an empty list. pr-changes-kind.test.sh checks
# that a file the tests of one side read from the other side's folders is listed for that side.
set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
declare -A kind=([frontend]=false [server]=false [ci]=false [deploy]=false)
need() { for k in "$@"; do kind[$k]=true; done; }

seen=0
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  seen=1
  case "$f" in
    # ── documents: nothing, except the ones a test reads ──────────────────────────────────────────
    docs/Backend_design/fixtures/*) need frontend server ;;
    docs/ai-form-fill/*) need frontend ;;
    docs/* | *.md) ;;

    # ── the client ────────────────────────────────────────────────────────────────────────────────
    # The server's tests import these backups; monitoring-alerting.test.sh compares the certificate.
    frontend/test/fixtures/synthetic_snapshot_* | frontend/test/fixtures/app_export_* | \
      frontend/assets/certs/pos-ca.crt) need frontend server ;;
    frontend/* | deploy/version-web-build.sh) need frontend ;;
    # Built by build-web, scanned by the server's audit job.
    deploy/web.Dockerfile) need frontend server ;;

    # ── the server ────────────────────────────────────────────────────────────────────────────────
    server/src/db/migrations/*) need server ci deploy ;;
    # What decides whether a release starts at all: compose, image, schema, boot, required env keys.
    server/docker-compose.yml | server/docker/* | server/Dockerfile | server/package.json | \
      server/pnpm-lock.yaml | server/src/db/* | server/src/config/* | server/src/main.ts | \
      server/src/worker.ts | server/src/bull-board.ts) need server deploy ;;
    server/*) need server ;;

    # ── deploy and monitoring ─────────────────────────────────────────────────────────────────────
    deploy/scripts/pos-deploy.sh | deploy/scripts/post-deploy-smoke.sh | deploy/scripts/backup-db.sh | \
      deploy/scripts/restore-db.sh | deploy/scripts/test/deploy-rehearsal.*) need server ci deploy ;;
    deploy/scripts/*) need server ci ;;
    deploy/ansible/* | deploy/compose/vm.override.yml) need ci deploy ;;
    deploy/compose/* | deploy/prometheus/* | deploy/prometheus-local/* | deploy/grafana/* | \
      deploy/gatus/* | deploy/gatus-ca/*) need server ;;

    # ── the workflows themselves ──────────────────────────────────────────────────────────────────
    .github/workflows/server.yml) need server ci deploy ;;
    .github/workflows/flutter.yml) need frontend ci ;;
    .github/workflows/deploy.yml | .github/workflows/android-apk.yml | .github/actionlint.yaml) need ci ;;

    *)
      echo "no rule for '$f': running everything"
      need frontend server ci deploy ;;
  esac
done
if [[ "$seen" == 0 ]]; then
  echo "no changed paths: running everything"
  need frontend server ci deploy
fi

for k in frontend server ci deploy; do echo "$k=${kind[$k]}"; done | tee -a "$out"
