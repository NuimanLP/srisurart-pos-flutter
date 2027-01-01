# CI/CD, deploy and git hygiene

> Moved verbatim from `CLAUDE.md` on 2026-10-23 (docs review R9). These rules still bind; `CLAUDE.md`'s index says when to read this file.
> Scope: `.github/workflows/`, `deploy/`, `mob04`, branch protection, merging/deleting branches, APK, TLS CA, multi-arch, Tailscale.

**CI/CD (`.github/workflows/`, `deploy/`):**
- Both `flutter.yml` and `server.yml` trigger on every PR (any base) and on push to `main` **and
  `develop`** (develop added 2026-10-07); a `changes`
  job plans each workflow's own jobs internally (`ci-plan.sh`, below) so a `server/`-only PR still runs (and
  can satisfy) the Flutter required check, and vice versa. Each workflow ends in one
  always-reported status job (`flutter-ci-status`/`server-ci-status`) — the only
  required checks on `main`. On `main`/`develop` `concurrency.group` is keyed by ref + commit SHA
  and never cancelled. 🔴 **A push publishes to GHCR only from `main`** (`build-image`/`build-web`
  gated on `refs/heads/main`; the one exception is a manual `workflow_dispatch` of `build-web`, which
  pushes only a web `<sha>` tag and can never deploy — no server image; `deploy.yml` reacts to `main`
  only) — never let a develop push publish an image. 🔴 **The job that publishes an image waits for every other job** of its workflow
  (checked in `ci-plan-status.test.sh`; a new job goes into its `needs` too), and an automatic deploy is offered only when **both**
  workflows are green for that commit (`deploy.yml` `resolve`, 2026-12-29).
- Branch protection on `main` has been set since 2026-09-15: PR required (0 approvals),
  the two status jobs required, no force-push/delete, admins not enforced. **`develop` has the
  identical protection since 2026-10-06.** Ruleset 24564072 "main: merge commit only" (target
  `refs/heads/main`, active, **no bypass actors**) refuses squash/rebase into `main` — so admins
  cannot push directly to `main` either. Verify: `gh api repos/NuimanLP/srisurart-pos-flutter/rules/branches/main`.
- Base image digests are pinned and bumped by hand, never suppressed with `.trivyignore`.
- **Images we only run (nginx, postgres, redis, etcd, monitoring) are scanned too (2026-12-29, ADR-0013 addendum):** job
  `image-scan`, on the way to `main` and weekly. Red: bump the digest in **every** file that names the image
  (`compose-image-pins.spec.ts` and `grep -rn '<image>:'` find them), or write one line with a reason and a review date in
  `deploy/image-findings.txt`. Our own images have no such file. nginx: read each advisory against `nginx.conf` first.
- **Backup before migration (2026-10-13, 30-day retention owner-ratified 2026-10-18; released in `main` `21ad935` via PR #727 — no migration pending at that deploy, so it has never dumped on `mob04`):** `deploy.yml` runs `migrate.js status` with the NEW image and, when migrations are pending
  (or the check fails), a DB-only `backup-db.sh` (`BACKUP_VOLUMES=0`, shipped to the VM with `ansible.builtin.script` because `/opt/pos/scripts`
  is stale until `provision.yml`) into `/opt/pos/backups-pre-migrate/` (sibling of `backups/`, 30 days, no offsite). A failed dump stops the deploy before
  any container/schema change. 🔴 It is the only undo for a migration (no down-migrations); restoring is an owner decision and loses every write after the dump (07 §7).
- **`main` is the gate for the shop, `develop` is quick (owner, 2026-12-29).** One script decides, `deploy/scripts/ci-plan.sh`:
  - pull request into `main`, push to `main`: every job. Only docs-only changes are let off. Do not loosen this.
  - pull request into `develop`: about 5 minutes. Client: analyze + `flutter test`; server: lint, unit, integration; always: gitleaks and
    Semgrep. Release images, deploy rehearsal, coverage ratchet, browser tests, web build and CVE scans wait for `main`, unless the
    pull request changes what they cover (workflows, deploy scripts, compose, Dockerfiles, lockfiles, migrations, DB schema).
  - push to `develop`: nothing again when the pull request passed with this very tree (record: artifact `tested-<workflow>-<tree>`, 7
    days). Two pull requests merged one after the other give a new tree, and that one is tested.
  - So a release pull request can find what `develop` did not (coverage below the baseline, an image CVE): open it early. By hand, on any
    branch: `gh workflow run server.yml --ref <branch>` (or `flutter.yml`) runs every job except the server image legs (the web leg pushes its `<sha>` tag).
  - A path without a rule runs every job. Add the rule with the folder; `ci-plan-status.test.sh` (in every Server CI run) fails when a
    test starts to read a file of another folder that has no rule for it.
- **`flutter test` runs on 4 runners (`frontend/tool/test_shard.sh`, 2026-12-29).** A new test file needs nothing. Job `coverage` compares the
  files the reporter says ran with the files that exist (missing or twice = red), merges the coverage by line and holds the
  ratchet. Files marked `@TestOn('browser')` run in Chrome on a fifth runner; before, CI skipped them without a word.
  A test that hangs is named and stopped after two silent minutes (`tool/watch_tests.sh`); `--timeout` cannot stop an endless loop.
  `tool/test_shard_seconds.txt` only balances the runners; update it when one is much slower than the others.
- **The two required checks demand `success` from every job that had to run (`deploy/scripts/ci-status.sh`, 2026-12-29);** `skipped` passes
  only for a job that `ci-plan.sh` did not plan. A new job needs its name there and in the status job's `needs`, or the check is red.
- **Hanging downloads (2026-12-29):** 2 of 50 runs hung 10-18 minutes in `git fetch` of `actions/checkout`. `GIT_HTTP_LOW_SPEED_*` in each
  workflow makes git give up after a minute under 1 kB/s; checkout then retries by itself. Tool downloads retry too (each is
  sha256-checked after). No test is ever retried. Every job has `timeout-minutes`; give a new one its own.
- **Post-deploy smoke (2026-12-29):** `deploy.yml` runs `deploy/scripts/post-deploy-smoke.sh` on the host after
  `/health/ready` and **before** `.current_sha` is written, so a release that is healthy but broken rolls back by itself
  (before: a crash-looping worker and a login answering 500 were both recorded as good). Read-only: served web files =
  the web image's, login of an invented user → 401, two lists without a token → 401, `api-1..3`/`worker`/`bull-board` on this
  image and up for 30 s. The checks that failed are repeated for 3 minutes, so a slow Pi passes. Takes effect with the next
  release (no reinstall of `/usr/local/bin/pos-deploy`). 🔴 Keep the invented user name random per attempt: the server
  limits logins per name across all addresses, so a fixed name could be used up from outside and good releases would
  roll back. Only HTTP 429 to the end = a warning (`UNPROVEN`, log in once by hand), no
  rollback; a wrong answer (500, a list open without a token) is remembered until the same check passes. Escape hatch when the
  smoke itself is wrong: a deploy by hand with `-e skip_smoke=true`.
- **Deploy rehearsal (job `deploy-rehearsal` in `server.yml`, 2026-12-29):** `deploy/scripts/test/deploy-rehearsal.sh` deploys the
  live release (`:main`, its own playbook) on the runner, upgrades it to the checkout, deploys a healthy-but-broken release
  that must roll back, then backs up, destroys the host's stack and volumes, redeploys and restores, comparing every table's
  checksum, the money/stock sums and the stored files, and selling a part after each step. Runs on a PR that touches
  the deploy, compose, schema or boot-config paths (filter `deploy`) and on every code push; `publish-image` needs it. 🔴 It
  destroys `/opt/pos` and all `srisurart-pos` volumes of its machine — never run it on a host or a PC with a stack.
  A new required `.env` key fails it on purpose: the live hosts lack that key too, so add it there first, then to the script.
- **Restore (`restore-db.sh`, fixed 2026-12-29):** give it the dump, with the photo archives (`pos_images_<ts>.tar.gz`,
  `pos_sale_photos_<ts>.tar.gz` + `.sha256`) in the same directory: it restores the database, starts the app and unpacks them (adds files,
  never deletes). 🔴 **Photos are archived once a month** (all of them in the month's first run, only new ones after that): a dump needs
  **every** archive from the first of its month (UTC) up to its own time. Never delete "old" photo archives by hand. A pre-migrate dump has no archives; it says so.
  Before the fix it ended with `compose start`, which fails on every deployed host (`missing dependency migrate`: the playbook runs
  migrate with `run --rm`) and left the shop down after a good restore. 🔴 Hosts keep the old copy in `/opt/pos/scripts` until
  `provision.yml` runs; with the old copy, start the app by hand: `cd /opt/pos && IMAGE_TAG=$(cat .current_sha) docker compose
  -f docker-compose.yml -f vm.override.yml up -d --no-deps api-1 api-2 api-3 worker bull-board`.
  🔴 In no backup: `/opt/pos/.env` and volume `certs-ca` (lost = a new CA and every APK rebuilt) — keep one copy of each off the host.
- 🔴 **The Pi's data disk hid its write cache (found 2026-12-29).** The USB bridge reports no caching page, so Linux assumed
  "write through" and sent **no flush at all**: `fsync` came back while the data was only in the disk's RAM, and a power cut could
  lose bills the till had shown as saved. `pi-durability.sh on flush` fixes it for that one disk (by serial) — a **new or swapped
  USB disk needs `host-setup.sh` / `on flush` again**. Never put the disk to `write back` without `check` first: a bridge that
  fails a flush makes ext4 abort its journal. See it work: `pi-durability.sh status`, flush count above 0. `status`, `on STEP`,
  `off STEP`: tutorial §4.0. Data checksums: `pg-checksums.sh` (new databases have them).
- **Secret scan = gitleaks** (job `secrets` in `server.yml`, 2026-10-01): never path-gated,
  scans the commits each PR/push adds (`-v --redact`), and `server-ci-status` requires its
  `success`. Allowlists live in `.gitleaks.toml` (placeholder patterns) and
  `.gitleaksignore` (reviewed fingerprints). **Never allowlist a real secret — rotate it**
  (history is not rewritten). On a PR, CI reads both files from the **base** commit, so an
  allowlist change takes effect **only after it merges** — land it in its own PR first.
  Inline `gitleaks:allow` is ignored. Details: `07_CICD_DEPLOY.md §2a`.
  GitHub secret scanning + **push protection are ON since 2026-10-01** (verify with
  `gh api repos/NuimanLP/srisurart-pos-flutter --jq .security_and_analysis`; ADR-0013 once claimed
  "on" while off); Dependabot alerts + security updates enabled 2026-10-01.
- **SAST = Semgrep** (job `sast` in `server.yml`, 2026-10-13, ADR-0013 addendum *Accepted* 2026-10-18; in `main` since `21ad935`): never
  path-gated, `server-ci-status` requires `success`, `build-image` needs it. Pinned image digest
  (`--metrics=off`) + pinned `semgrep/semgrep-rules` commit; **any ERROR-severity result fails**,
  WARNING/INFO only go to SARIF. False positive → inline `nosemgrep: rule-id -- reason` (a marker
  without both fails the job); `.semgrepignore` holds vendored/generated paths only and, like the
  gitleaks allowlists, is read from the PR **base**; a `.semgrepignore` anywhere but the root fails the
  job (Semgrep honours nested ones, so a PR could hide its own code); the marker check is
  case-insensitive and also catches the short form Semgrep accepts. Never put `${{ github.ref }}` (or other
  `github.*` user-controlled context) inside `run:` — use `$GITHUB_REF` / an `env:` entry. **Every action, also
  `actions/*`, is pinned by commit SHA** with a `# vX.Y.Z` comment (trivy binary via `version:`);
  bump = `gh api repos/<o>/<r>/commits/<tag> --jq .sha`, version ≥ 2 weeks old.
- **zizmor over `.github` (2026-12-29, `ci-guards`, offline)** keeps it that way, and refuses a checkout that leaves its token behind, an
  expression inside `run:` and dangerous triggers. Wrong finding: `# zizmor: ignore[rule]` in place, with the reason; no config file that
  switches a rule off. **Who tells us that a pinned action is bad?** Not Dependabot (no alerts for a SHA pin): `weekly.yml` asks
  the advisories online every Sunday and compares each pin with its tag. Red there = bump by hand, all places at once.
- In Actions expressions `0` is falsy: `cond && 0 || 1` is always `1` — use strings (`'0'`). This silently disabled the docs-only push skip until it was fixed (2026-10-01).
- **Quality gates (2026-10-03, PRs #579/#581/#582 — table in `07_CICD_DEPLOY.md §2c`):**
  a UI write that can fail silently gets a surfacing catch — never an `_allowlist` entry
  without a reason; coverage baselines only go **up**, never lowered to go green; a changed
  client request means regenerating and committing `fixtures/client-requests/`; a changed row of a
  pulled list means editing `fixtures/server-responses/` (server e2e and Flutter test both read it); a shipped
  migration is never edited — add a new one. 🔴 Two PRs green alone can be red
  together: #579 + #580 merged 29 s apart turned Flutter CI on `main` red (`2411ebf`,
  `a8a8080`) until #582 — after a gate lands, rebase open PRs before merging.
- **Migrations must be additive: job `schema-rollback` (2026-12-29).** There are no down-migrations, so a rollback runs the old code on the
  new schema. When migrations differ from the live release, `old-code-new-schema.sh` migrates with this commit and runs the end-to-end tests
  **of `main`, with `main`'s code**. Red = do it in two releases (add now, remove later). On purpose: move `ROLLBACK_FLOOR` past the live
  release, reinstall `pos-deploy` on the hosts; the check then stands aside. On `develop` such a pull request needs an admin merge.
- **Browser tests: job `e2e` (2026-12-29, `frontend/e2e/`, Playwright).** The web build of this commit against the real API, Postgres and
  nginx: sale, refund, unknown barcode, stopped server, second tab, new release, late or broken answers, a product added by photo (fake camera; `fake-ai.mjs` stands in for the AI, no key, no photo leaves the runner). Runs for `main`, and when `frontend/e2e/`
  changes. **Everything that finds something on a screen is in `app.mjs`**, by the Thai words a clerk reads: a changed label is changed
  there. Results are read from Postgres, not from the screen. No retry; a red run leaves trace, screenshot and stack log as an artifact.
  WebKit (the iPad's engine) reports without blocking until it has 20 clean runs in a row; then delete its `continue-on-error`.
  On a PC: the commands of the job, with your own `E2E_WEB_DIR`; port 18443, project `e2e`.
- **`web-shell` (`frontend/web_test/`):** `web/index.html` and `web/sw.js` alone in Chromium and WebKit, about a minute; also on `develop` when
  one of them changes. Put a test there when it needs no Flutter, in `frontend/e2e/` when it needs the app or the server.
- **Web size budget (2026-12-29, `frontend/tool/web_budget.mjs`):** first visit, `main.dart.js`, icon font, and every file the service worker
  precaches must exist. Raise a number in the pull request that needs it, with the reason. No budget on milliseconds: runners differ.
- **IaC lint + web image scans (2026-10-13, released in `main` `21ad935` via PR #727):** `ci-guards` runs
  **ansible-lint** (`deploy/ansible/.ansible-lint`: profile `production`, offline; hash-pinned
  `deploy/ansible/lint-requirements.txt` on CPython 3.12 pinned by `actions/setup-python` + sha256-checked `ansible.posix`;
  pip wheels and the Galaxy tarball are cached, and a cache hit is still hash-checked) over every playbook in `deploy/ansible/` —
  fix the playbook, or `# noqa: <rule> <reason>` on that line; never a `skip_list`. `audit` Trivy-config-scans
  `deploy/web.Dockerfile`; `build-web` Trivy-scans the web image on PRs too (build-only, no push) — only the single-arch **amd64** build is
  scanned; the pushed amd64+arm64 list is a buildx rebuild of the same COPY-only Dockerfile, its arm64 half unscanned. DS-0002 is met by
  `USER 65534` in the image while `web-sync` runs `user: "0:0"` on purpose (root-owned `web` volume) — never call the
  deploy rootless. 🔴 The lint edits to `deploy.yml` (explicit `changed_when`, folded long lines) are proven **only by a
  real deploy + `.current_sha`** — done: released in `21ad935`, deploy run `39042973596` `failed=0`, `.current_sha` checked. `ansible.cfg` no longer sets
  `host_key_checking = False`: pin the host key first (ssh-keyscan vs the console fingerprint, 07 §7 "SSH host key");
  CD is unaffected (`ansible_connection=local`).
- `.github/dependabot.yml` is security-updates-only — routine bumps are human-timed.
- Never `docker compose down -v` on a shared Docker daemon (wiped another session's dev
  volumes once); throwaway stacks use a unique `-p`.
- **`demo` environment requires a manual approval before `deploy.yml`'s `deploy` job
  touches the VM** (#366, 2026-09-21 — ADR-0013 addendum, option 3). Auto-trigger on
  every green `main` is unchanged; the job enters GitHub's "Waiting for review" state
  and is never handed to a runner until the required reviewer (`NuimanLP`) approves —
  that is the entire mechanism for keeping a merge off the VM mid-demo. This is a live
  repo-settings change (`gh api …/environments/demo`), not just documentation — verify
  with `gh api repos/NuimanLP/srisurart-pos-flutter/environments/demo --jq '.protection_rules'`
  before assuming it's still on. Reconciles #335 D9 (manual Ansible) as the documented
  fallback for when the #67 runner is offline, not a competing trigger policy.
- **A red `server-ci-status` on `main` = no images on GHCR = every Deploy run skips while
  reporting success** (2026-09-30: `pnpm audit --audit-level=high` blocked every deploy
  until PR #512). An ~8 s green run after a merge can mean this, not only "docs-only". Release-gating jobs
  also download from outside at run time, so an outage there is a red run too: PyPI + Galaxy (`ci-guards`, cached and
  hash-checked), Docker Hub (`nginx-check`'s grafana/prometheus/gatus/node-exporter pulls, the semgrep image), GitHub
  (`sast`'s `semgrep-rules` fetch, the gitleaks/actionlint/shellcheck releases) the npm registry (`pnpm audit`, `ERR_SOCKET_TIMEOUT` 2026-10-22, not an advisory) and the Trivy DB (`mirror.gcr.io`, then
  `ghcr.io` — Trivy's own default order (checked at v0.70.0; re-check after the v0.76.1 bump), left as is). Re-run; never weaken the gate.
- **Tests must not hardcode the current month** (2026-10-01, PR #525): `sync-push.e2e-spec.ts` used
  `RC01-2569-09-…` with a server-stamped `now()` date, so on the 1st of the next month the server
  (correctly, 08 §10) added a `date_flag` and `main` went red — which also means no images and
  every Deploy run skipping. Derive RC/CN periods from now in `Asia/Bangkok` (`currentPeriod()`).
- **Docs-only push to main skips tests/images → no deploy; the VM stays on the last code SHA** (2026-10-01,
  `deploy/scripts/push-changes-kind.sh`, 07 §2 rule 2). Docs = `*.md` or `docs/**` except
  `docs/Backend_design/fixtures/**` and `docs/ai-form-fill/**` (tests read them); anything else is code. `deploy.yml` `resolve` applies the same rule to
  the range run-SHA..main-head, so a docs commit after a code commit does not strand that code deploy.
- **Runner offline while its service is `active`** (2026-10-08): `BrokerServer` TLS read errors in the runner log
  ("Operation canceled") leave a Deploy run queued forever. Fix: `sudo systemctl restart
  actions.runner.NuimanLP-srisurart-pos-flutter.mob04-demo.service` as `cloud`. Check
  `gh api repos/NuimanLP/srisurart-pos-flutter/actions/runners` (`status: online`) before approving a deploy.
- **Cancel stale waiting Deploy runs before approving a newer one** — a job waiting for approval holds
  the `deploy-demo` slot and the newer run sits `pending`; the approval API needs a `comment`.
  A code merge to `main` fires Deploy twice (once per CI workflow); the first usually skips green
  because the other image is not on GHCR yet — approve the second (2026-10-06). When both runs reach the
  gate, the unapproved twin keeps waiting and blocks the *next* release — cancel it right after the deploy
  (2026-10-10: run `37786086586` of `1d70d1c` held the slot for 2 days).
- **A green `Deploy (demo)` run is not evidence that anything was deployed.** Its
  `deploy` job is gated on `needs.resolve.outputs.images_ready == 'true'`, so when the
  images for that SHA are not on GHCR yet the job is skipped and the workflow still
  reports *success* with only `resolve release` having run. The VM's `/opt/pos/.current_sha`
  is the only proof.
- **Never `gh pr merge --delete-branch` on a stacked PR.** Deleting a branch that is
  another PR's base makes GitHub close that PR, and a closed PR's base cannot be
  changed — recovery is push the old tip back, `gh pr reopen`, `gh pr edit --base develop`.
  Clean up branches once, after the whole stack has landed.
- **Retarget a stacked PR to `develop` once its base PR has merged, before merging it.**
  #447 was merged into PR2's already-merged branch, so its code reached `main` only
  because #448 happened to contain it.
- **`ansible-playbook deploy.yml --check` proves almost nothing.** `ansible.builtin.command`
  has no check mode, so it is skipped and the network pre-flight assertion then fails on
  an empty `stdout` — a false positive that reads like a disaster. It also never reaches
  any task past the first `command`. Never cite a `--check` run as evidence.
- `deploy.yml` and `provision.yml` need **different SSH users and are not interchangeable**:
  `deploy.yml` runs as `deploy` (owns `/opt/pos`, in group `docker`, **no sudo**),
  `provision.yml` as `cloud` (has sudo, **not** in group `docker`, cannot write
  `/opt/pos`). `--check` hides this because `copy` compares checksums without writing.
- Never pass `--diff` to `provision.yml` — it prints the whole `/opt/pos/.env`.
- When editing a `.env` by hand, anchor every check with `^` (`grep -c KEY` counts lines
  *containing* the name, so a key glued onto the previous line by a missing trailing
  newline looks present while Compose still reports it missing) and append a blank line
  first. `pgdata`/`etcd-data`/`nginx-auth` bake their secrets in at first bootstrap only:
  changing those passwords in `.env` does not re-key an existing volume, and re-keying is
  a separate owner decision, never an improvised step.
- **Rotating the login keys (2026-12-29, ADR-0009 addendum).** When a `JWT_PRIVATE_KEY` was seen by anyone or anything it should
  not have been: a terminal, a log, a chat. After closing, because everybody has to log in once more; a till that is offline keeps
  selling and logs in when it is back. Copy `deploy/scripts/rotate-jwt.py` to the host, then there, as the owner of `/opt/pos/.env`:
  1. `python3 rotate-jwt.py /opt/pos/.env /opt/pos/.env.before`: new pair, both halves at once,
     no key on the screen. Any `STOP` = nothing was changed.
  2. Deploy the **running** SHA again (`deploy.yml`, Run workflow). A changed `.env` rolls it out, one api after the other.
  3. `python3 rotate-jwt.py --running /opt/pos/.env srisurart-pos-api-{1,2,3}-1`, then log in.
  4. Delete `/opt/pos/.env.before`: it holds the key that leaked. Put the new `.env` in the off-host copy `DEMO_ENV_FILE` is made
     from, or the next `provision.yml` brings the leaked key back.
  Until step 2 is done the old key still opens the shop. To look at a `.env`, never `cut` or `grep` around a key: the PEM spans lines.
- **Dev `server/.env` needs `ALLOW_DEV_SECRETS=true`** (#410/PR #412, 2026-09-25) — without
  it the api/worker/bull-board refuse to boot on a `dev-only-*` placeholder secret or the
  public dummy JWT pair. **Never set it on a real host** — `vm.override.yml` forces it
  empty on `mob04`.
- **Android APK (PR #551, merged 2026-10-03):** manual `android-apk.yml`, `main` only, **API build only** — no
  offline APK from `main` because `useApiRepositories` defaults true. Signed via secret `ANDROID_KEYSTORE_B64`; the
  keystore backup is the owner's — lose it and no APK can upgrade in place.
- **Private CA for `mob04` TLS (PR #552, merged 2026-10-03):** one-shot `certgen` keeps a CA in volume `certs-ca`
  and re-issues the leaf each deploy. 🔴 Never `down -v` or delete `certs-ca`: a new CA stops every distributed APK
  until the CA asset is recommitted and APKs rebuilt. `ca.key` lives only in `certs-ca`. `frontend/assets/certs/pos-ca.crt`
  holds the CA since 2026-10-03 (first certgen deploy `7ea0178`; SHA-256 `87:7B:B8:F7:…:54:CF:83:65`) — it must match
  `certs-ca/ca.crt` on the VM (`07_CICD_DEPLOY.md` §5 "TLS"). Never add `badCertificateCallback`.
  A host IP change = set `CERT_SAN_IPS` in that host's `.env` (no code edit since PR #712), plus `CORS_ORIGINS`, then
  `provision.yml` + a redeploy; the APK's `API_BASE_URL` is set per `target` in `android-apk.yml`.
- **APK `target` (PR #787, 2026-10-25; default `pi5` since 2026-12-30):** `android-apk.yml` input `target` = `mob04` (retired: `https://172.30.58.20`,
  `pos-ca.crt` as committed, tag `apk-<sha>`) | `pi5` (default, `https://100.70.181.98` = the Pi's Tailscale IP, so the device
  needs Tailscale; `frontend/assets/certs/pos-ca-pi5.crt` copied over `pos-ca.crt` in the runner only; tag
  `apk-pi5-<sha>`). Same package id + key: installing one over the other switches that device's server.
  🔴 `pos-ca-pi5.crt` is the Pi's PUBLIC CA cert only; it must match `certs-ca/ca.crt` on the Pi.
- 🔴 **Hand-run compose on a host that touches `monitoring.yml` services needs `MONITORING_CONFIG_DIR=./deploy`**
  (deploy.yml sets it in its play `environment`), run from `/opt/pos`. Without it the bind mounts fall back to
  `../deploy/...` (empty) and Gatus crash-loops on `configuration file not found` (Pi, 2026-10-25).
- **Multi-arch images + Raspberry Pi 5 host (2026-10-13, PRs #711/#712/#713, release #714 `5c7f210`;
  `docs/tutorial/pi5-full-stack-tutorial.md`):** server/web `:<sha>` and `:main` are **amd64+arm64 manifest lists**. Server: made by
  `publish-image` only after both per-arch legs (`:<sha>-amd64`/`:<sha>-arm64`, each built + smoke + sharp check — arm64 under
  `qemu-aarch64 -cpu cortex-a76` — + Trivy) pass; `server-ci-status` is red if `publish-image` was skipped on a `main` code push.
  Web: pushed for both platforms by one buildx build (no per-arch legs, no Trivy).
  Releases before `5c7f210` are amd64 only. `verify-ghcr-tags.sh <sha> [linux/amd64|linux/arm64]` (no platform = old check).
  `CERT_SAN_IPS` (comma-separated IPv4; unset = `localhost`/`127.0.0.1` only since 2027-01-01, before that also `mob04`'s address). `deploy/scripts/host-setup.sh`
  runs before `provision.yml`: **never formats** (prints `sfdisk`/`mkfs.ext4` for the owner), refuses page size ≠ 4096
  (Raspberry Pi OS on a Pi 5 = 16K; use Ubuntu Server 26.04/24.04), mounts the data disk at `/srv/pos-data` and moves Docker
  `data-root` to `/srv/pos-data/docker` with a `RequiresMountsFor=/srv/pos-data` drop-in (plus `log-driver local`; Docker is restarted only when `daemon.json`/drop-in actually change, so a re-run is safe) — 🔴 never remove it (Docker would
  start on an empty SD dir); backups stay on the boot disk (the only off-host copy is the owner-PC pull, #363, wired for `mob04` only).
  A runner on a Pi must set `RUNNER_NAME` + `RUNNER_LABELS` (script refuses on aarch64 otherwise) and **never share
  `srisurart-demo-deploy`**.
- **`mob04` is retired (2026-12-30, owner decision):** `deploy.yml` (workflow name now `Deploy (pi5)`) has no `mob04` job
  and no `target` input; the PC tasks "Srisurart mob04 watchdog" and "… backup pull" are disabled and "Srisurart pi5
  watchdog" runs instead. What this file says about `mob04`, `Deploy (demo)`, `deploy-demo` and environment `demo` is
  history. Its runner registration (`mob04-demo`), environment `demo` and tailnet device are the owner's to remove.
- **Pi CD (2026-11-27, owner decision):** with `PI5_CD=true` every green `main` queues `deploy.yml` job `deploy-pi5` —
  runner `pi5-deploy`, labels `[self-hosted, ARM64, srisurart-pi5-deploy]`, environment **`pi5`** (required reviewer
  `NuimanLP`), concurrency group `deploy-pi5`. A GitHub-hosted `pi5-images` job first runs
  `verify-ghcr-tags.sh <sha> linux/arm64` and is red for a release with no arm64 image, before any Approve. Then the
  same `sudo -n -u deploy /usr/local/bin/pos-deploy auto|manual <sha>` as `mob04` had (rollback, `ROLLBACK_FLOOR`,
  never-older on auto, duplicate-SHA skip). Both paths need repo variable **`PI5_CD=true`** (both Pi jobs' `if:`) — set it only
  once the runner is online; unset = no Pi job waits on a missing runner, and a manual run is red at once and says why
  (2027-01-01). 2026-12-30: neither the runner nor the variable exists, releases go by hand. Environment `pi5` exists (2026-11-27: reviewer `NuimanLP`,
  `main`-only branch policy) — 🔴 never delete/recreate it bare: GitHub auto-creates a missing environment with **no**
  protection rule, and the Pi would deploy unapproved.
  Approving through the API: pick the pending deployment by **`.environment.name`** (`pi5`), never by position.
  Stale waiting runs block `deploy-pi5` (cancel them).
  🔴 **Before approving `pi5`, run `ssh pi5-deploy '/opt/pos/scripts/backup-db.sh /opt/pos/backups'`** — CD (the playbook)
  dumps the DB only when a migration is pending; `pos-deploy.sh` takes no backup and stays that way.
  🔴 **On the Pi run `rclone` only as `deploy`** (`sudo -u deploy rclone --config /opt/pos/rclone/rclone.conf …`), never as root, not even to list:
  it renews its token and writes the file back as its own, and from then on no backup reaches Drive (2026-12-30).
  Runner setup + rehearsal: `docs/tutorial/pi5-full-stack-tutorial.md` §7.
- **Tailscale on `mob04` (2026-10-13, `docs/research/tailscale-remote-access-plan-2026-10-13.md`):** subnet router for
  `172.30.58.20/32` only (`tag:pos-server`, Personal plan = non-commercial). 🔴 `--snat-subnet-routes=false` is required —
  never re-enable SNAT (every phone would share one IP: per-IP login rate limit + nginx's RFC1918 allowlist). SSH over the
  tailnet is the owner's only; dashboards (Grafana/Prometheus/Bull-Board/platform-ui) only through an SSH tunnel.


## Branch pruning

The repo's long-lived branches are `main`, `develop` and `POC_sample_offline_first` (see Branch
strategy). Merged branches are pruned in sweeps (44 on 2026-09-22, 35 on 2026-09-30, 87 on
2026-10-06), each checked first: ancestor of `main`/`develop`, or PR MERGED with tip == PR head, or
post-merge commits patch-id-equivalent on the base. 🔴 **Before deleting a branch, check it is actually merged** — two
branches (`research/production-host`, `research/pwa-offline-shell`) held the only copy of
`docs/research/*.md` (424 lines, closed tickets #241/#242 whose closing comments linked
straight at the files), had **no PR at all**, and would have been destroyed silently.
`git merge-base --is-ancestor <branch> origin/main` per branch is the check;
`git log --all --diff-filter=A -- '<path>'` is how to prove a file exists nowhere else.
Both docs were merged to `main` first (PR #386) with a banner saying what has since
overridden them — **`production-host.md` recommends a cloud host the owner decided
against on 2026-09-15**; it is kept only because #242's own closing comment says to keep
it as input for the future outside-campus phase.
