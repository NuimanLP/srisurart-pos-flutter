# Handoff: performance overhaul, then QA/CI overhaul (started 2026-12-28)

Written while the work goes on. The newest state is in "Now"; the log below is in time order.

## Now

- **Live on the Pi:** `4d2ccf0e` (release #962, 2027-01-01 22:56) = `main`. Nothing but notes in `develop` on top.

## Next, in this order

1. ~~Fixes, full test, release, Pi~~ done 2026-12-29 01:33.
2. **Every till that was open must press "อัปเดตเลย" once.**
3. New look on every screen: shell and sell screen first, then products, then the rest (log 11).
4. QA and CI/CD overhaul: the 5 Sonnet reports are in, 2 Opus engineers build, then each attacks the other's work. Covers unit, integration and e2e. New tools are allowed; no paid service, no sign-up, no test sale on the live shop.
5. Merge both through `develop` to `main`, then pull `main` into the PC's main checkout. Check PC = GitHub, and the Pi on the latest release.
6. Remove the local test copy (`perfaudit-*` containers and volumes), the merged branches and the agents' worktrees.

## Owner's requests (short)

- Overhaul for performance and efficiency, backend and UX/UI, one agent per side; check again before fixing, then fix at once.
- Full test again; if it works, push and deploy.
- A senior to make sure it is the best of both worlds.
- Then the QA swarm, unit/integration/e2e included; commit everything to `main`, then pull.
- Keep this log while working.
- 2026-12-29: "ยกเครื่อง UXUI ไปรึยัง ทำไมยังโง่เหมือนเดิม"; then, on two pictures: "ทำแบบนี้เลย".

## Log

### 1. Audit
Test data: 10,000 products, 3,000 customers, 60,000 bills, on the PC. The live shop has 2 products, so its own numbers say nothing about scale.
- **Server:** no rewrite needed. A 3-line sale took 12 ms, every query under 20 ms. The cost is data over the network.
- **Client:** wide tables built every row; every sale started a full sync; the sell screen waited for the network; a new device pulled the catalogue three times and loaded the page twice.

### 2. #881 server (merged)
Gzip on eight list reads only, sync pages not cached in Redis, healthy probes not logged.
Reconnect 2.72 → 0.57 MB; first bill pull 81 → 13 MB. `/auth` and everything else stay uncompressed (rule in `docs/rules/nginx-auth.md`).

### 3. #882 client sync (merged)
One pull per repository, 200 rows a page, cursor saved with each page, no push when nothing waits, sell screen from the device first.
A cash sale 3.7 MB → a few KB; first card with a hung server 16.2 → 1.2 s.
Review found one bug before the merge: a customer or mechanic who had just arrived from another till could drop off the bill. Fixed with tests in the same PR.

### 4. #883 client screens (merged)
`LazyDataTable`, bill count by SQL, sell-screen search on the stock screens, one load on a first visit, correct `sw.js` font paths, icon fonts 680 → 16 KB (`--no-tree-shake-icons` dropped).
Products at 2,000 rows 9.9 → 0.2 s; at 10,000 never → 0.09 s; customers 4.8 → 0.09 s.
Customers, mechanics and the stock report now fetch other devices' bills themselves, because #882 removed the pull they relied on.

### 5. Senior review of all three together: fix first
Both bugs are new in #882 and are not on the Pi.
1. **Stale price sold silently.** A part scanned before the first pull ends keeps the device's old price; the server does not compare prices by design.
2. **A waiting scan lands on the next customer's bill.** A part not yet on the device is held; payment was not blocked.

Fix: payment waits for the first load; lines added in that window take the new price and the cashier is told.
In the same PR: fewer bill refreshes, no "ไม่พบสินค้า" while loading, clearer notice on mechanics and customers, a sideways scrollbar on wide tables.
Known limit, left: each row of the lazy table is its own table for a screen reader.

**Fix: #884**, reviewed, CI green, merged into `develop` 2026-12-28 23:17 as `299096ce`. The new Thai strings are marked `agent ร่าง` for the owner. Known and left: when the server has less stock than is on the bill, the cashier learns it only when the server refuses the sale.

### 6. Browser check of `develop` against a real API (test copy)
Passed: a new device ends with the server's exact counts and sums (91 s, 14 MB for everything); cash, customer and credit sales; two browsers at once; a discounted bill refunded in three parts to the satang; long lists.
Failed: **with the API down, the web app stays "online" and does not queue the sale.** `sw.js` skips only `/api/`, so it replays its first good `/health/ready`. Old bug (#273); **the live `sw.js` has it too** (checked 2026-12-28). No bill was lost or doubled: the cashier got the "ยังไม่รู้ว่าบิล…" dialog, with nginx's HTML page printed in it.
Also: two new devices signing in from one IP hit the 30 requests/s limit and one stopped at 2,769 of 9,900 products without a word.

To do later, all older than this work:
- A mechanic's payment history never reaches a new device (1,460 on the server, 0 there): the server has no list endpoint for it. Check the printed credit statement.
- A re-enrolled till does not see the shift that is open on the server.
- A bill given back in parts can leave a few points, because each part rounds down.
- 9 to 11 answers of 401 on every reload, before the token is refreshed.

### 7. #885 offline detection (reviewed)
- `sw.js` answers only for files of the web build (allow-list); the probe is a `HEAD`, which no worker answers. Offline shows 2 to 6.5 s after the API stops; a sale then queues and arrives once.
- A proxy's HTML page is never shown to the cashier.
- A pull waits out a 429, at most 10 s for the whole pull, because the pay button waits for it. What is missing comes with a later health probe.
- Browser round on the merged build (with #884): price changed during the first load, unknown part then pay, pay with the API down: all right. The tab-open-during-a-deploy check ran on `4e652252`, before the last change to the 429 wait.
- 🔴 **A till that is open during the deploy keeps the old fault until someone presses "อัปเดตเลย".**
- The printed credit statement is right on a new device (200 of 200 recomputed): it does not use the payments. Only the "รับชำระ" count and history on the mechanic's page are empty there.
- Left: when a pull ends short while the sell screen is open, that screen keeps the shorter product list until it is opened again.

### 8. Release #886 on the Pi
Checked on the machine: `/health/ready` 200 for GET and HEAD, new `sw.js`, gzip on the lists, all containers up, no error in the logs, no test sale.
Two delays, both GitHub's: a finished secret scan stayed "in progress" (50 minutes lost; judged by its conclusion instead), and on `main` a runner hung at checkout for 10 minutes and was cancelled (that job run again, passed).

### 9. QA overhaul, reports
**Speed, looks, accessibility** (in): product bugs found: B1 shelf labels print without Thai text (`label_printer.dart:122` sets no PDF font); B2 one `GET /categories` per category when the sell screen opens; B3 a 6-digit price is cut on the sell card at large text. A wrong total on the printed receipt passed all 129 related tests. Picks: print checks for every paper, a budget of built rows and of requests per screen, a web build budget, large text with the real fonts, a few pictures made on the runner.

**Pipeline, deploy, restore** (in), tried on a throwaway stack with the real compose files and playbook:
- 🔴 `deploy/scripts/restore-db.sh:223`: the data comes back right, but the shop stays down afterwards (`docker compose start` → `missing dependency migrate`). By hand until it is fixed: `docker compose up -d --no-deps <services>`. Its own test asserts the broken command.
- 🔴 A release whose worker keeps crashing, or whose login answers 500, counts as a good deploy and is not rolled back. A read-only smoke test in the playbook (21 s) caught both.
- Rollback after a crashing API, a missing `index.html` or a bad migration works and keeps the data. A restore gives identical rows and files; pictures and sale photos have to be unpacked by hand.
- 2 of the last 50 runs hung at checkout. Picks: git's low-speed limits, a deploy/rollback/restore rehearsal in CI, `flutter test` on 3 runners, no second test run on `main` for a tree already tested.

**Server** (in): the suite killed 48 of 61 mutations; the gaps are row locks (double void, a tab paid twice, credit limit passed by parallel bills), boundaries and replays. The product code is right in those places; only no test would notice a change. Product bugs, reproduced:
- 🔴 One queued offline op that Postgres refuses (a NUL character in a name) is retried for ever, and nothing behind it is applied.
- 🔴 With `redis-queue` stopped, a sale is saved but not answered until Redis is back.
- 44 route and field cases answer 500 on odd input (NUL, extreme dates, a huge `quoteValidDays`).
Picks: RLS test that reads the table list from the database, a tenant test over all 112 routes, race tests (17 s), invariants with fast-check (3.5 s), old release on the new schema when a migration changes, Stryker weekly.

**Client** (in): 61 mutations, 47 caught, 13 real gaps, mostly in what the sell screen puts into the sale and keeps across park, resume and leaving. A seeded test that shuffles the order of replies catches bugs 1 and 2 of the brief when they are put back. Product bugs:
- 🔴 Going to another screen from the menu and coming back keeps the lines but drops the customer, mechanic, discount and payment method, without a word. The draft (`CheckoutDraft`) is kept only for the trip to the cash drawer (`checkout_screen.dart:488`).
- After a failed first load, a line added while the retry runs keeps the old price (narrow).
- Points left over after a refund in parts, up to 6 (seen by three agents).
- `flutter test` can hang past its own timeout: the CI job needs `timeout-minutes`.

**Cashier in a browser** (in, 2026-12-29): Playwright drives the real web build through Flutter's semantics, no change to the app. 11 scenarios, 5 runs each, all passed in Chromium and in WebKit; against a build from before #884 and #885 they catch the old price, the waiting scan, the stopped server and the cut-off catalogue. Findings:
- In Playwright's WebKit a new version was not noticed on a plain reload, and a false "new version" banner came up on 3 of 5 first visits. Not checked on an iPad.
- After a read timeout a held scan is called "ไม่พบรหัส" although the server never answered.
- Some fields have no name for a screen reader.

### 10. QA overhaul, building
Open: #887 (B, deploy safety, draft), #888 (A, client bugs).

Two Opus engineers, each on files of their own, then each attacks the other's work with the known bugs put back in:
- **A, app and server:** the product bugs above with failing tests first, then the client, server and paper tests.
- **B, pipeline:** restore fix, smoke test after a deploy, deploy/rollback/restore rehearsal, hang protection, sharding, no double test runs, budgets, and the browser e2e job once that report is in.

**2026-12-29 03:24 to 17:53: the PC was off** (its own shutdown timer). The browser agent and both engineers stopped, nothing was lost; started again at 18:00, and so was the AI link for the Pi. Pi checked: `2b547e90` = `main`, no error since the deploy; Ubuntu's updates are in, one waits for a restart.

**2026-12-29 18:01: the Pi was restarted** (owner's go-ahead, backup first) for `libc6` and `dbus`. SSH was back after 80 s and the shop answered after about 3 minutes in all: all containers start at once, the APIs could not look up `redis-cache` at first (`EAI_AGAIN`) and nginx answered 502 until they were up. It came back without help. Do not take 502 in the first 5 minutes after a restart for a fault.

### 11. The new look
The round of 2026-12-28 changed speed only and left the look as it was; the owner had asked for UX/UI too. Two pictures of a new sell and products screen were made and agreed on. Pictures and binding spec: `docs/report/new-look-2026-12-29/` on `feat/new-look`; mock-up source in `D:\Beestation\Sri_POS\ux-review-2026-12-29`.
- Main points: names in full, the number left as the biggest thing on a row, no top bar, one orange button per screen, no empty picture frames. 12 whole products on the sell screen instead of 8, 10 rows on the products screen instead of 4.
- Money, stock and sync rules do not change.
- Order: #888 first (same files), then the shell and the sell screen (one Opus), then products and the other screens in parallel.
- The mock-up's "ขายบ่อย" chip stays "สินค้าโปรด": the app does not count what sells often.

#888: CI was red for two test-only reasons (font file names differ in letter case on Linux; a price measured without its new `FittedBox`). Fixed, merged into `develop` as `28b7690e` (2026-12-29 18:3x). Not on the Pi yet.
The new look goes to the Pi first; the rest of the QA work follows in a release of its own.
#889 (B, faster CI): its new check found two browser-only test files that CI had never run; B adds a Chrome step.

**State 2026-12-29 18:45**
- Shell and shared widgets done: `883a69a6` on `feat/new-look`. Now in parallel, one Opus each: sell screen (`feat/new-look`), products and purchasing (`feat/new-look-products`), bills, returns, customers, mechanics (`feat/new-look-lists`), drawer, reports, settings, login (`feat/new-look-money`). Worktrees `ux-*`.
- Owner's decisions tonight: the new look goes by a PR **straight into `main`**, this once (then `main` back into `develop`); the checks for `develop` are to be light (about 5 minutes), the full set stays in front of `main`. B does that in #889.
- #887 merged into `develop` as `1ae3d10f`: restore starts the shop again, smoke test after a deploy, rehearsal. **Not** in tonight's release. The old `restore-db.sh` stays on the Pi until `provision.yml` runs; with it, start the app by hand after a restore (`docs/rules/ci-cd-deploy.md`).
- Before the release: merge the three branches into `feat/new-look`, look at the pictures of every screen, run the whole client suite here, then PR to `main`, CI, backup, Pi.

**State 2026-12-29 18:55**
- Sell screen and payment step (`d3b27c04`) read in full by the orchestrator: prices, discount, parked bills, unclear bills and the payment rules are as before; only the look changed. Still open there: special cases, tests.
- mechanics done and committed on `feat/new-look-lists`; products and money screens are written but not committed yet.
- #890 (server and queue bugs) read and found right; merges into `develop` when green, after the new look. #891, #892, #894, #895 are throwaway PRs B uses to prove the new checks: close them and delete their `qa-b/*` branches at the end.
- #889 (lighter checks for `develop`, everything in front of `main`) reviewed and squash-merged into `develop`. A client PR into `develop` now takes about 4 minutes (was 13), a server PR 5 to 6; a full client run 8 (was 14), a full server run 12. `deploy/scripts/ci-plan.sh` decides, `ci-status.sh` refuses a run where a planned job did not succeed. Not in tonight's release.
- #891 and #892 are closed and their branches deleted.

**State 2026-12-29 19:20**
- All four parts of the new look are committed; the last tests are running in each worktree. Pictures of every screen looked at (iPad on its side and on end, phone, large text): they match the spec.
- Found in a picture, being fixed on `feat/new-look-lists`: on คืนสินค้า a quantity can be chosen before the number already returned has loaded, so คืนหมด offers 2 where 1 can come back. The old screen had the same window; the server refuses the extra piece.

### 12. Owner's next request (2026-12-29, 19:20)

In the owner's order: (1) seniors for cybersecurity, data integrity and durability harden the system without making it slower; (2) after that a "Steve Jobs" review of the UX, written down, fixes allowed at once; (3) adding a product must be easy: take a photo, Gemini fills it in, steps like an Apple product; (4) parts of CI may be skipped for speed, but what goes into `main` and to the Pi is checked in full; (5) at the end everything that is waiting goes into `main` and to the Pi. Working rules: `/karpathy-guidelines`, `/scrutinize`.

How it runs:
- The new look still goes out tonight as a release of its own; the rest follows in a second, fully checked release.
- Three Opus seniors, audit first, then stop; the orchestrator checks the findings and says what gets built. Brief and reports: `senior/` in the scratchpad. Branches `harden/security`, `harden/integrity`, `harden/durability`, worktrees `sr-*`.
- The engineer of the products screen designs the photo flow first, then builds it on `feat/add-by-photo`.
- #890 merged into `develop` as `756baea1` (its fuzz: 6,688 requests, no 500 left). #899 (update notice) reviewed, merges when green.

**State 19:26, 2026-12-29**
- **New look:** all four parts merged into `feat/new-look` (`d2aa84ec`), release [PR 902](https://github.com/NuimanLP/srisurart-pos-flutter/pull/902) into `main` open, full CI running there (this PC was at 99 % CPU, so the full run is GitHub's). Diffs read for drawer, reports, returns, bills, mechanics, bulk delete: same rules, same sums; the profit in the reports is the closing report's `NetSales`. Dark mode looked at on all screens. Still to come in: the return-quantity fix on `feat/new-look-lists`.
- **Merged into `develop`:** #890 (`756baea1`), #893 new CI checks (`b781cb2c`: zizmor, the live release on the new schema, web size budget, weekly job), #899 update notice.
- **Incident:** the durability reviewer listed "key names only" from `/opt/pos/.env` on the Pi with `cut`; the JWT private key spans lines, so it was printed into the session transcript on this PC and sent to the model. Not in git, not in a file of ours. Whoever has it can sign logins, but must first reach the Pi (Tailscale only). Reviewers may no longer open files with secrets. The owner was asked for the key change (new pair made on the Pi, never printed; all tills log in once more); **no answer yet**.
- **Add a product by photo:** design approved (camera, price, count, card, save, camera again; cost is a line on the card; a shutter tap, no automatic shot), being built on `feat/add-by-photo`.
- Known, for after the new look: a new till whose product list answers 502 says "ไม่พบสินค้า" and "ออนไลน์".

**Owner, 19:27:** adding a product must take **several photos** of one product, so that the AI has more context and nobody types by hand. Decided: 1 to 4 photos, one AI request for all of them, the barcode read from every photo, ถ่ายเพิ่ม on the card when something is missing, and the AI may now also give the car, only as printed and always marked "look again". A part number still never comes from the AI (it misread codes in tests). Server part: `feat/ai-several-photos` (worktree `ai-photos`), client part: `feat/add-by-photo`.

**State 19:37, 2026-12-29** (owner asleep: "ทำให้เสร็จหละ ผมไปนอนก่อน")
- **JWT key changed on the Pi, 19:32**, on the owner's word ("เปลี่ยนคืนนี้เลย"). Backup first (local + offsite), new pair made on the Pi by `rotate-jwt.py`, nothing printed, both halves swapped at once, same release `2b547e90` rolled again by `deploy.yml` (it sees the changed `.env`). `/health/ready` answered 200 in 94 of 94 checks, one a second. All three APIs hold a matching pair with one public key, another fingerprint than before. My copy of the old file is deleted. Every device signs in once more. 🔴 `ops/secrets/pi5-pos-env-20261026T155201Z.env` and `/opt/pos/.env.bak-gdrive-20261025T040920Z` still hold the leaked pair: never provision from them (noted in `ops/README.txt`). The PC has no current copy of the Pi's `.env`: ask the owner.
- A slip of mine in that step: one extra playbook call with an image tag that does not exist; it stopped at its checks, the Pi stayed on `2b547e90`.
- **Audits done** (reports in the scratchpad, `senior/*/REPORT.md`), fixes being built on `harden/*`:
  - Durability: the data disk is an old USB hard disk, and Linux never sends it a flush (18,851 writes, 0 flushes): a power cut can lose bills the till was told are saved. Also: nobody is told when the Pi itself dies, wrong clock after a boot without internet, backups only 03:00 and 12:00, an empty database counts as a good backup, offsite copies stop for good when Drive is full, no SMART alert, no checksums.
  - Security: nginx 1.30.6 has published holes; no audit row for price, cost, refund, credit, settings; Prometheus write receiver open; the shop's Wi-Fi reaches 22, 80, 443, 8123.
  - Integrity: a backup file cannot be restored after a part was deleted and entered again; a restore loses shift, payment method and cost columns; saving the product form puts an old cost back; a bill sold offline for a deleted part is refused for ever; nothing compares the books. All races and replays held. Live books: 0 mismatches (the shop has 0 sales yet).
- **Waiting for the owner:** web ports on Tailscale only; a name or PIN per person; encrypted backups and where the key is kept; refuse or accept a "take off the tab" larger than the tab; NET_RAW off for Home Assistant; hardware (SSD, UPS, clock battery); the scheduled task that watches the Pi from the PC.

**State 20:24, 2026-12-29**
- **The new look is live on the Pi: `329eb2ed`** (#902, merge commit into `main`). Before it: every check of the release PR and of `main` green; 11 Chromium and 3 WebKit tests of a till's day against the real stack on the same code, a refund of a discounted bill among them (88.89 in Postgres, the piece back in stock). Backup local + offsite first. `/health/ready` 200, all APIs healthy. Not seen on a real iPad. Not looked at in a browser after the install either: the owner has the POS open in another tab and the single-tab guard kept mine out.
- **Found on the way:** the new look could freeze the app when a menu item was tapped before the page of the last one had loaded (go_router 17.3 loops for ever in `GoRouterState.of` on a page that is being left). Never released; fixed (`1165996f`), and every screen is left early in a test now. 🔴 Never call `GoRouterState.of(context)` inside a page.
- **The Pi's disk now writes what it confirms (20:23).** `pi-durability.sh`: bridge accepted 3 flushes, commit wait 0.1 ms -> 11.1 ms (one turn of a 5400 rpm disk), 102 flushes for 100 commits, before 0. Also on: `errors=remount-ro`, `chronyd -s` (from the next boot), hardware watchdog 60 s. Undo: `sudo bash /opt/pos/scripts/pi-durability.sh off flush|readonly|clock|watchdog`. Not done yet: data checksums (needs a short stop).
- `develop`: #903 server guards, #904 several photos for the AI, #906 backup gives back every column + offline bill for a deleted part + credit bill names its mechanic, #907 `main` merged back. Waiting: #908 nginx 1.30.9 + image scan, #911 the power-cut scripts, the stock fixes (#909 is replaced by a new PR: gitleaks took a picture's hash in a fixture for a key), #900 browser tests.

**State 20:50, 2026-12-29: `develop` has the seniors' fixes, not on the Pi yet**
- In `develop` since `329eb2ed`: #913 stock left out by a pull or overwritten by an old answer; #908 nginx 1.30.9, scan of the images we only run; #912 hourly database dumps 08:00-18:00, photos once a month, shop's clock, 7 alerts; #911 power-cut scripts (already on, on the Pi); #914 add a product by photo; #915 one audit row per change of price, cost, refund, credit limit, debt payment, drawer cash, tax setting and delete, migration `1788652805500`, `rotate-jwt.py`.
- 🔴 The next release needs more than a deploy: `provision.yml` for the new backup script, schedule and disk check (never with the old `.env` copy: it holds the replaced key), then a fresh backup and `pg-checksums.sh check` / `on` (10 to 13 s stop in the rehearsal). #911 recreates Postgres once.
- Open: #916 the same stale-answer fault in stock adjustment, PO receive, credit payment and edits (red: after a retry the screen kept the old figure; being fixed); nightly comparison of money and stock (integrity PR 2); #900 browser tests; "Steve Jobs" review on `ux/steve-review`.
- CI: the deploy rehearsal sometimes finds port 443 taken by a process of GitHub's own runner (`outbound-proxy`), not by us; fix goes into #900. Until then rerun it.
- Deleted customer photos now stay up to 62 days in the Drive backups (30 before), plus 30 in its trash.

### 21:24 The rest of the second release goes into `develop` (nothing of it on the Pi yet)

`develop` = `bcf833f8`. The Pi is still on `329eb2ed`.

| PR | What | State |
|---|---|---|
| #916 | A count, delivery, payment or edit that is sent again shows the newest figure at once | merged |
| #900 | Eleven till tests in a real browser against the real server and database; Chromium blocks, WebKit reports only | merged |
| #917 | Nightly books check at 04:30 (29 rules), four CHECKs (migration `1788652806500`), a tab that stopped at 0 is told to the owner, first stock of a new part is in the ledger | merged |
| #922 | Design review, first set: "did not load" is not "not found", car search, Thai name first | merged |
| #923 | A sale or refund whose answer was lost is not counted twice for good on the till | approved, waiting for CI |
| #925 | Receipt, credit note, closing report, low stock list and quote read back from the real PDF | approved, waiting for CI |
| #919 | Browser test: add a product by photo | draft; #918, #920, #921, #924 are its probes, red on purpose, to be closed |

Still running: the design review's second set (`ux/steve-second`), and an outside review of the whole release with known faults put back.

Before the release, on the Pi: run the read-only query of #917 once more; all four numbers must be 0.
Found in review of #917 and fixed there: one old bill without a subtotal would have failed a whole owner import.

### 22:10 The outside review says ship, and what it found is fixed first (nothing of it on the Pi yet)

The outside review of the whole release (`329eb2ed` to `develop`) put 24 known faults back; all 24 were caught. The old code runs on the new database, so a rollback works. Verdict: ship once the four numbers of #917 are 0 on the Pi. They are (read-only check, 21:35).

| PR | What | State |
|---|---|---|
| #923, #925 | A lost sale answer is not counted twice; papers read back from the PDF | merged |
| #927 | Design review, second set: `บิลต่อไป` after a sale, a banner for what a mechanic's tab could not take, icons for signs our fonts lack | merged |
| #930 | The receipt on the screen shows Thai without a font from the internet | merged |
| #931 | `ลองอีกครั้ง` more than 10 minutes later wrote a count, a payment or a part refund twice; an old payment answer overwrote a newer debt | merged |
| #919 | Browser test: add a product by photo; a red browser or image-scan job now stops the images and the automatic deploy | approved, last repeats running |
| #933 | The same for a cash drawer entry, for as long as its form is not edited | approved, waiting for CI |

**On the Pi until this release is there:** a stock adjustment or a drawer entry that failed must not be sent again after 10 minutes without looking at the stock or the drawer first.

**Left, known:** a drawer entry whose amount or note is changed after an error is a second entry; if the first had reached the server, both count. Pulls are slow while a refused bill waits for the owner. The stock page can show only a spinner for up to 15 seconds. The app shows an empty page when `main.dart.js` fails to load while opening (a reload helps; fix written, comes after this release).

### 23:07 The second release is on the Pi

PC `main` = GitHub `main` = Pi = `23f14ca3fa5dd3263e63821ed7a82004e8d5c9ed` (#926, merge commit, 22:46; `bedd328` still an ancestor). All 58 checks of the pull request green, then both workflows on `main` green. The new gate worked on the real thing: with one workflow green it offered no deploy, with both it did.

- **Before:** #917's read-only query gave four zeros; backup on the Pi and on Drive at 22:58.
- **Deploy 22:59 to 23:01:** `failed=0`, `/health/ready` 200, bundle `main.23f14ca3fa5d.dart.js`, both migrations there and all four CHECKs valid, products and stock the same as before (2 products, 9 pieces, 0 sales).
- **`provision.yml`:** new backup, restore and checksum scripts; backup every hour from 08:00 to 19:00 (full at 10:00 and 19:00); disk check every hour. `.env` and the firewall are unchanged. Backup and disk check both run once by hand: fine (disk healthy, 0 bad sectors, 45 °C).
- **Data checksums on**, app stopped for 25 s.
- Monitors green after it, no alert, certificate and CA unchanged.

**Not tried:** a real iPad, real printing, a sale on the live Pi. The hourly schedule has not come round yet: the first run by the clock is at 08:00.

### 23:20 A small third release: the empty page, and tests

- #940 the program file that fails to load while the app opens is asked for again (after 1, 2 and 4 seconds), then the page says so in Thai with a `ลองใหม่` button (draft wording). Before, the page stayed empty.
- Tests only: #934 one fixture test instead of two, #936 what is sold is the bill that was made, #937 every screen at the largest text, #938 how many rows and requests, #939 shorter waits.

No migration, no server change.

### 2026-12-30 00:27 The third release is on the Pi

PC `main` = GitHub `main` = Pi = `6b5d9f2df2955b292dba175ef6b073a28034a2a6` (#947, merge commit, 58 checks green, `bedd328` still an ancestor).

- Backup at 00:23 on the Pi and on Drive, then the deploy: `failed=0`, `/health/ready` 200, 2 products, 9 pieces, 0 sales, no alert, no error in the logs. Data checksums still on.
- Also in it: #944 a weekly mutation run over the money code, #941 a cache for the slowest layer of throwaway test images (browser job: the image takes 59 s instead of about 2m40).
- The browser test of #940 was flaky: the service worker could answer the second try, and the test did not count that. The trace shows the page's own retry 1.1 s after the failure. The test now blocks the service worker: green 20 of 20 on the new page, red 5 of 5 on the old one.

**Left, known**

- One of CanvasKit's own files that fails to load can still leave the page empty: the retry covers `flutter_bootstrap.js` and `main.*.dart.js` only.
- The first mutation run leaves the most open in sales (118 survived, 60 not covered) and voids (38 and 40).
- WebKit in the browser tests does not block yet; after 20 clean runs in a row it can.

**Cleaned up:** 43 branches on GitHub and this work's own branches, worktrees and containers on the PC; every SHA is in `ops/branches-deleted-2026-12-26.txt` on the PC. Older worktrees and branches that this work did not make are left alone.

### 2026-12-30 07:00 `mob04` is out

The owner asked why Discord shows several bots, then to take `mob04` out.

- Two senders: Grafana on the Pi (one block per API instance; the 23:17 "Resolved" was our two restarts at 23:01 and 23:05) and the watchdog on the PC, which still watched `mob04`.
- PC: "Srisurart pi5 watchdog" installed, two runs OK. "Srisurart mob04 watchdog" and "Srisurart mob04 backup pull" disabled, not deleted; 60 backup sets kept.
- GitHub: the `mob04` job and the `target` input are gone from `deploy.yml`; the APK default is the Pi.
- The Pi has nothing that names `mob04` (timers, Gatus and Prometheus settings checked).
- Left for the owner: remove `mob04-pos` in Tailscale, the offline runner `mob04-demo` and the environment `demo` on GitHub.
- iPad "server connection error": Tailscale on the iPad was off (last seen 25 days before); no request from it had reached the Pi.

### 2026-12-30 21:55 Colour for the categories, the places and the menus

The owner asked for some colour on the product categories, then on the menus and pages too, so that each is easy to spot.

- A category is a small coloured square beside its word (`CategoryLabel`), the same on the products page, sell page, add by photo, stock count, sales report and printed label. The colour comes from the name, so adding a category changes no other.
- A kind of work is a coloured icon: the six places of the menu, their pages, the stock work menu, the bill menus, the settings topics and the payment methods. Orange, yellow and red keep their meaning.
- Checked: whole `flutter test` 3,176 passed; `dart analyze` clean; the real web build in Chrome at 1180x820, light and dark, no page error. Not checked on the iPad.
- Labels printed from now on have other category colours than the ones already on the shelf.
- Open: whether the owner wants it stronger (a larger square, a category mark on the sell cards).

### 2026-12-30 22:27 The fourth release is on the Pi

- Release #951, merge commit `2739caf1`; `bedd328` still an ancestor; the tree of `main` is the tested one. Client only.
- A second reviewer who had not written it: ship, four nits, none urgent (a manual "Deploy (pi5)" run would wait for a runner that does not exist; the category manager overflows a little with 12 or more categories on a phone; a category deleted on another till can keep a colour in the reports; "อื่นๆ" in the reports gets a square).
- The deploy rehearsal of #951 failed once, before any container was replaced, and rolled back. The second run of the same commit passed. The reason of the first was not in the log; #952 makes the step print the failed task.
- The first install attempt stopped at the backup, nothing deployed: Drive refused. **My mistake:** at 21:10 I listed Drive with `sudo rclone`; rclone renewed its token and wrote `rclone.conf` back as root, so `deploy` could not read it. Owner set back to `deploy`; no scheduled backup fell in between; both dumps of the evening are on Drive.
- Then: backup local and Drive, `deploy.yml` `failed=0`, `.current_sha` = `main`, ready 200, three API instances healthy, no error in their logs, data unchanged (2 products, 0 sales).
- Not checked: the iPad.

### 2027-01-01 13:25 Updates of the Pi, and four alerts

- Pi, all 9 waiting packages, after a backup (local and Drive): `libtirpc` (the one Ubuntu security update), Docker 29.9.2 to 29.10.2, containerd 2.4.3, Compose 5.6.1 to 5.8.1, Tailscale 1.104.6 to 1.106.6. Docker restarted every container once; nobody was using the app. No kernel, no reboot.
- After: 0 packages waiting, every container up, ready 200, no error in the logs, data unchanged (2 products, 0 sales), release still `2739caf1`.
- SSH to the Pi works only over Tailscale (the LAN address times out from the PC), so both updates ran as a systemd unit that does not stop when the connection drops.
- Four Dependabot alerts (#76 to #79, one medium, three low), all in development tools: `minimatch` 11.0.25, `tar` 8.2.2. Not the newest versions, which were hours old. `pnpm audit` 0.

### 2027-01-01 13:56 The fifth release is on the Pi

- Release #955, merge commit `41d8644f`: #952, #953, #954. 38 checks passed, none failed, the deploy rehearsal on its first run. `bedd328` still an ancestor; the tree of `main` is the tested one.
- Backup local and Drive, `deploy.yml` `failed=0`, `.current_sha` = `main`, ready 200, three API instances healthy, no error in their logs, data unchanged (2 products, 0 sales). No open Dependabot alert.
- Not part of this release: at 13:32 another session on this PC moved Home Assistant from 2026.10.4 to 2026.12.4 and turned `matter-server` off on purpose (end of life; the reason is in `/opt/homeassistant/compose.yml`). Home Assistant answers 200. Left alone.

### 2027-01-01 15:00 The small leftovers

On the Pi since 22:56 (next entry). Two Opus engineers (client, server), the third part and the review by the orchestrator.

- **#958 ops:** a manual "Deploy (pi5)" run without a runner is red at once and says why. No default names `mob04` any more: certificates and Gatus. The Pi sets its own; its certificate stays.
- **#959 client:** the category manager scrolls; a category deleted on another till goes away here too; "อื่นๆ" in the report has no colour; CanvasKit that does not load gives the message with the button instead of an empty page; the stock page shows what is on the till at once, and changing anything waits for the server.
- **#960 server:** the database refuses a credit bill without a mechanic (a trigger, not a CHECK: old ones must stay voidable and importable). Mutation tests, survived plus not covered: sales 175 to 57, voids 78 to 15. No bug found.
- **Already right when looked at:** points left over after a refund in parts (`thisNotesShare`).

**Left, on purpose**

- WebKit does not block yet: 9 clean runs in a row in CI, the rule is 20. Count by the step "container logs": skipped = clean.
- Changing a drawer entry after an error makes a second entry; a pull waits while a refused bill waits for the owner.
- A mechanic's payment history and the open shift do not come to a new device. The first needs a new server endpoint, the second client work on the shift rules: features, not small fixes.
- Not checked on an iPad: all of the above. The slow stock page is covered by widget tests only.

### 2027-01-01 22:56 The sixth release is on the Pi

- Release #962, merge commit `4d2ccf0e`: #957 to #961. 38 checks passed, none failed, the rehearsal on its first run. `bedd328` still an ancestor; the tree of `main` is the tested one.
- A reviewer who had not written it: ship, no blocker.
- Backup local and Drive, then a second dump by the playbook before the migration. `failed=0`, `.current_sha` = `main`, ready 200, three API instances healthy, no error in their logs, the trigger is on, the certificate unchanged (valid to 2029-01-26), data unchanged (2 products, 0 sales).
- **Left from the review:** after a failed product load on weak Wi-Fi the stock page works with the old figures and does not say so (labels with an old price; the release before did the same); `pc-watchdog.ps1`, `install-pc-watchdog.ps1` and `pc-pull-backups.ps1` still default to `mob04`'s address; the message for CanvasKit is not tested on WebKit; a comment in `server/docker-compose.yml:179` still names `mob04`.
- Not checked: the iPad.

## On this PC

- Test copy: containers `perfaudit-*`, ports 18443, 18444, 18001, 15432, 16379, 16380. Remove with `docker rm -f perfaudit-ng-old`, then `docker compose -p perfaudit -f dc.yml -f override.yml down -v` in the scratchpad's `perf-backend/stack/server`.
- Docker Desktop did not start because of stale sockets. Two folders were renamed, nothing deleted: `%LOCALAPPDATA%\docker-secrets-engine.stale-20261228-perfaudit` and `%LOCALAPPDATA%\Docker\run.stale-20261228-perfaudit`.
- The PC's AI link for the Pi stopped when the PC restarted at 18:02 and was started again. It does not start by itself after a restart.

## Not checked anywhere yet

A real iPad or Safari, several devices starting at once under load, a paper receipt, a refund on the live Pi.
