# Idempotency and the client write path

> Moved verbatim from `CLAUDE.md` on 2026-10-23 (docs review R9). These rules still bind; `CLAUDE.md`'s index says when to read this file.
> Scope: `server/src/idempotency/`, `frontend/lib/data/repositories/api*`, outbox, PendingWrites, drawer cash, returns, settings writes, doc numbers.

**Idempotency & the client write path (`server/src/idempotency/`, `frontend/lib/data/repositories/api*`):**
- The idempotency fingerprint is the **concrete request path**, never `req.route.path`
  (the pattern) — a reused key on two different bills must not collide.
- Only a **4xx is a verdict** (`isVerdict`); a 5xx, a 429, or a lost/timed-out reply
  means the write's fate is unknown — never fall back to a local write on anything but a
  genuine transport failure (`ApiTimeoutException` included). `api_repository_contract_test.dart`
  enforces this over both `data/repositories/api/` and `data/repositories/api_*.dart`.
- An `ApiRepository` never calls a Drift transactional service (double stock decrement).
- An `ApiException` must never reach a screen — convert via `rethrowThai` /
  `rethrowServerRefusal` to a plain Thai-string `Exception`/`PosException`. Enforced since
  2026-10-06 by `presentation_no_api_exception_test.dart` (no import in `presentation/`) and
  `api_exception_never_escapes_test.dart` (no repository lets one out at runtime).
- The bill id and `Idempotency-Key` are minted **once per cart**, not once per call; a
  fresh id+key on retry defeats both server defences and double-rings the sale.
- 🔴 **A sale whose answer was lost** (timeout, dropped socket, 5xx, unreadable reply) is one
  durable entry (AppMeta `unclear_sale:<id>`, `UnclearSaleStore`), written BEFORE the POST and
  removed in the transaction that writes the bill. **One sale id is one body, for ever** — never
  handed to another cart. Only the server ends one, and at once: **`POST /sales/:id/settle`, under
  the lost request's OWN `Idempotency-Key`** (02 §3.1).
  1. **recorded** — it answers with the bill (voided: said, and it may be sold again). Or the bill
     is in the cache by now: sent again (`resendUnclearSale`), or queued offline under its own
     id + key;
  2. **not recorded** — `recorded: false`. That call has used up the key, so the lost request is
     refused (`409 IDEMPOTENCY_KEY_REUSED`) however late it arrives.

  Everything else leaves it unclear: 503 `IN_FLIGHT` (still being written), 5xx, 401, an unreadable
  body, and a 404 (a server without that route). No clock and no waiting time has a say in it.
  `saveSale` asks once by itself after a lost answer; the cashier is asked only when that fails.
  While a bill is unclear its own products wait, **other goods are sold**, and the shift cannot be
  closed. So there can be several entries; each is settled alone. An entry whose body is damaged
  holds no products back, and is still settled by its id and key.
  A refusal settles only a bill that was sent once. A refusal of a re-send (401, stock, shift,
  credit…) says nothing of the first request; nor does an entry that another tab removed. A page
  knows that its own send was left without a result from the sending (`wasLeftUnclear`,
  `CartCubit.unclear`), never from the entry being there.
  Two releases share the entries while an old page is still open, and a page drops an entry that it
  cannot read (the goods can then be sold twice): a field that the live release reads stays written
  for one more release (`UnclearSaleStore.write`).
  🔴 The answer "not recorded" can be lost too, and the bill then be kept offline as sold: that
  `sale.create` push takes the key over from the settle (`SyncService.takeSettledKey`). It is safe
  only because a till that did get the answer never queues that bill: `_saveOffline` refuses when
  the entry is gone (`SALE_SETTLED_ELSEWHERE`). Keep the two together.
- Consent (e.g. `overrideCreditLimit`) is carried explicitly from a dialog the counter
  was actually shown — never inferred by re-running a stale local check.
- Money crosses the wire as the string `"1234.50"`; a field the response omits leaves
  its row alone — the online customer/mechanic patch and the `/sync/push` reply patch
  share `patchCustomerAfter`/`patchMechanicAfter` (`api_wire.dart`, #455) for this.
- **Closing a shift needs the whole outbox empty** (08 §11, #456): `ApiShiftsRepository.closeShift`
  first sends what it can (the outbox via `SyncService` when wired, else only queued credit
  payments), then refuses with `OUTBOX_NOT_EMPTY` while **any** `outbox_ops`
  row remains — `pending`, `stuck` or `rejected`, of any type — and the close button is
  disabled while `outboxRemaining > 0`. The server cannot see the outbox, so this check is
  client-only; never narrow it back to one op type (it replaced the cash-credit-only
  `CASH_CREDIT_PAYMENTS_UNSENT`). Its Thai string was ratified by the owner 2026-09-27.
- **Expected drawer cash is counted BY SHIFT** (owner decision 2026-10-03, PR #580;
  history: #452/PR #469 counted a time window — the day's first shift from midnight, a
  later one from its opening — via `cashCountFrom`, now deleted). Every baht taken or paid
  while a shift is open belongs to that shift, even past midnight — the server's
  `shift_id` rule (`server/src/reports/drawer-cash.sql.ts`, shared by `GET /reports/closing`
  and the cash-out refusal). Client: `ShiftsRepository.drawerCash` is the only rule — the
  cash-drawer screen, the closing report's drawer check and `assertCashOutFits` all use it.
  Attribution: drawer entries by `shiftId`; sales by `Sales.shiftId`, or (no `shiftId`, the
  Drift build) by `date` in the shift's `[openedAt, closedAt]`; returns and credit payments
  (no local shift column) by `date` in that interval; credit payments only when
  `isCashCreditPayment()`. Both sides must keep passing
  `docs/Backend_design/fixtures/drawer-cash/agreement.json`. Never compute expected cash a
  second way; the report's revenue/payment/top-item sections stay whole-day.
- **A cash-out larger than the drawer's expected cash is refused** (owner 2026-10-03,
  PR #580): `409 DRAWER_INSUFFICIENT_CASH` online, `PosException` on the Drift build and the
  API build's offline queue; a `/sync/push` `drawer.entry` replay is never refused (the cash
  already left) — one that takes the shift's expected cash below zero files one owner review
  item `drawer_overdrawn_offline` per entry (PR #585, migration `1788652804800`).
- **Returns share one pure rule set:** `planReturn()` + `refundedQtyOf()`
  (`return_plan.dart`) are used by both `ReturnsRepository` and `ApiReturnsRepository`;
  the offline `return.create` numbers its CN inside the local transaction, after every
  guard, and refuses `OFFLINE_SEED_REQUIRED` rather than guess a `device_no` (#469).
  🔴 The discount is counted over all credit notes of the bill together (`refundMoney`),
  and `refundAmounts` in `returns.service.ts` is the same arithmetic: change both or neither.
  The same goes for the customer's points and the mechanic's discount/markup (`thisNotesShare`,
  one of the same name on each side). A note does not store the points it took, so what notes
  made before that rule left behind stays left behind (at most a point per note).
- **Stock and running totals in the reply to any write may be older than what is here**: the stored
  reply of the first press, or one that a pull has overtaken. `ReplyFigures` takes a figure only when the row has
  not changed since the request was sent for the FIRST time, so keep it with the attempt
  (`attempt.figures ??= …`). 🔴 A figure that was left out is pulled at once (`withheld`): a clerk who sees
  "saved" with the old stock does it again. That pull never turns the write into an error. An edit's reply is a
  whole row: like a pull, it leaves alone what an unsent op has counted here. Never compare `updatedAt` for this:
  it is when a transaction began, and Drift keeps whole seconds.
- 🔴 **A sale or refund that was sent and is then queued may be counted twice here**: a pull can bring the recorded
  one before its answer is lost. `ReplyFigures.readAgain` (in the transaction that queues it) puts its rows and the
  pull cursors back to before the first press. Do not rely on the push's answer: it is skipped while another op holds the row.
- 🔴 **A pushed credit payment writes no balance here**: its answer may be the stored one of long ago. Queued, it
  changed nothing on the till, and the pull after the push brings the debt.
- **A queued op is `rejected` only when nothing can make it pass.** `refusedForGood`
  (`server/src/common/unstorable-input.ts`): SQLSTATE classes 22 and 23 but not 23505. 🔴 Everything
  else (deadlock, timeout, lost connection, a bug of ours) stays `retry`: a wrong "final" loses a sale.
  A NUL character is dropped from bills, credit notes and queued ops (`withoutNul`), refused elsewhere.
- **A queued bill for a part deleted meanwhile is taken** (`SalesService.lockProducts`, `coverDeleted`): the
  goods and the money have changed hands. The part stays deleted; pieces beyond its stock go on record as
  an `adjustment-in` first, because nobody can correct the stock of a deleted part. Online it is refused.
- **A `เครดิตช่าง` bill must name its mechanic** (`parseSaleParty`): sales, quote conversion and queued bills.
- **A refund with no verdict keeps one note id per BILL**, whatever the cashier changes
  before pressing again (method, reason, goods); the `Idempotency-Key` goes with the body.
  The server then answers `409 CLIENT_ID_REUSED` instead of making a second note, and the
  screen asks (`ReturnAlreadyRecorded`). A changed refund is not queued offline while the
  first is unclear, and `/sync/push` compares the refund method too. Another id: a verdict
  (not 401/403), the cashier's "more goods", or a page reload.
- **Settings writes are online-only on the API build** (#460, PR #467):
  `ApiSettingsRepository.updateSettings` is `PATCH /settings` with an `Idempotency-Key`,
  refuses when Degraded, and writes Drift **only** from the server's accepted reply —
  never a local-first write, never on a failure; `pullFromServer` (`GET
  /settings`) runs on app open/login, again from `triggerEntityPull`
  (`SyncService.onPull`) on reconnect (#474, fixed), and when the sell screen opens or has sold.
- **`getMechanics()` pushes only when the outbox holds something to send** (`SyncService.hasSendableOps`, the
  rule of `push()` itself): a push ends with `triggerEntityPull`, a week of bills included, and the sell
  screen reads the mechanics on every opening and after every sale. So nothing may count on that pull: a
  screen that needs newer settings, suppliers, QR accounts or bills asks for them itself.
- **The sell screen shows the device's rows first** (`getCached`), then the server's in their place. Until the
  first answer a scan that finds nothing, or nothing in stock, waits; it is not told "ไม่พบรหัส". A staged
  quote and a parked bill still wait for the server.
  🔴 **Nothing is sold at a price from before that answer.** A line added until then is `CartLine.unchecked`: when the
  products are current (`_afterLoad`) it takes the new price, or leaves the bill when the part is gone, and the notice
  says so. The mark goes with the bill (parked, screen left). Lines of a quote or a parked bill, and prices set by hand,
  are never marked or stay as they are. The pay button waits for the answer (or its timeout) and opens payment by itself
  only when nothing on the bill changed. A scan still waiting when its bill is parked, cleared or replaced is dropped and
  said (`_takeNotAdded`): it must never land on the next bill.
  A load that **failed or ended short** is not that answer (`ProductsRepository.upToDate`): payment opens, but lines
  stay `unchecked` until one brings the whole list. When the pull goes on by itself later, `caughtUp` tells the open
  screen, which shows the new list and takes the prices.
- **The open bill survives a visit to another screen, whole**: lines, customer, mechanic, discount, payment method.
  The screen registers with `CartCubit.openScreen` and hands its part over in `closeScreen` (its `dispose`). A new field
  of the bill in `_CheckoutScreenState` belongs in `CheckoutDraft`, or it is lost without a word. Dropped by a finished
  sale, a park, ล้างรายการ, sign-out (`signedOut`) and a quote that takes its place.
  🔴 **Do not wire `BootstrapService.bootstrap()` as it stands** — its product upsert
  skips the pending-outbox stock guard (08 §15), nulls `zone`, and its settings mapping
  reads `shopNameEN` where the server sends `shopNameEn` and ignores `quoteValidDays`
  (the `bootstrap_service.dart` header names the stock guard; all three are in PR #467's
  body).


## From the phase-1 "Still open" log (binding rules)

- **5xx does not queue — owner decision 2026-09-27, `08 §5` amended (PR #469).** On the
  API build a 5xx/429 leaves the attempt parked (same id + key) and shows the error, for
  sales, shifts and returns alike — and since PR #645 (2026-10-06) customers and credit payments,
  since PR #657 (2026-10-07) `adjustStock` too (parked with `PendingWrites`, no offline queue); only a
  transport failure queues to the outbox. Two rules came with #657 (`08 §5`, owner 2026-10-07): a
  parked attempt closes **only after the local apply succeeded** (a failed apply keeps it parked,
  else the next press mints a new key = a duplicate), and a **new, different edit of a record
  supersedes that record's older parked edits at send time** (`PendingWrites.closeWhere`; a PATCH
  replaces whole values, so the older edit gets a fresh key instead of replaying a stale reply).
  A credit-payment retry re-sends its parked body and skips the local overpayment check.
  `PendingWrites` TTL = 10 min by design — past that a repeat is a new action. **Not for sales:**
  those have the durable entry above, without a TTL. 🔴 **Nor for a page left open with its ลองอีกครั้ง:**
  a stock adjustment and a credit payment are sent with an `action` (one `Object()` per dialog, stocktake or
  photo box), and from the same one it is the same write for 23 h; then it is refused (`RETRY_TOO_LATE`),
  because the server forgets a key after 24 h and would do it again. A new write whose page keeps a retry
  needs one too. A form that stays open all day (cash drawer) begins a new one whenever it is edited or answered:
  there the same numbers may be meant twice.
- **#489/#490 fixed 2026-09-28** (PR #491, PR #492) — an online-issued `receiptNo`/`cnNo`
  was never written to the local `DocCounters`, so an offline sale/CN after an online one
  could reissue a number the server had already given out. **Rule: any RC/CN number the
  server issues — the online reply *and* a `/sync/push` replay — must be committed into the
  local `DocCounters` via `DocNumberService.commitServerIssued`** before offline issuing can
  trust its own high-water mark (offline issuing depends on it) — `ApiSalesRepository
  ._patchFromResponse` and `ApiReturnsRepository`'s equivalent do this today. 🔴 **The
  `/sync/push` replay half of that rule (`SyncService._patchDocNo`) was pushed as commit
  `dbaa7e5` *after* PR #491/#492 had already merged, so it never reached `main` from those
  two PRs** — verified 2026-09-28 by diffing `main` against `dbaa7e5`: `sync_service.dart`
  on `main` had no reference to `DocNumberService` at all. Cherry-picked into **PR #494**
  (`fix/489-push-replay-counter`, open, not merged) — its own replay tests fail without the
  commit. 🔴 **Lesson: check a PR's head SHA at merge time
  (`gh pr view N --json headRefOid`) — a review-fix pushed after the merge button is
  clicked silently misses `main`, and the PR body describing it reads as done when it
  isn't.** Recurred 2026-10-03 (#551/#552, #579, #580, #587 — see
  `handoff_log/session-2026-10-03-ux-test-drawer-ci.md`) 2026-10-05 (#611 auto-squashed
  at `03eb17a`, review fixes `49cd4c0` pushed 12 min later; recovered by PR #613) and 2026-10-07
  (#654 auto-merged 07:56Z at head `3b251a0`, its k6 review-fix commit pushed after; recovered by
  PR #655) — so no auto-merge while an agent is still pushing review fixes. 🔴 **Same trap on the branch side (found 2026-09-30):** before deleting a
  merged-PR branch, compare its tip with the PR's `headRefOid` — a mismatch means commits
  pushed after the merge that may exist nowhere else. That is how PR #486's review fix
  (`_writeGen` guard against a stale `GET /settings` clobbering a newer `PATCH`, commits
  `47653b1`/`c57019a`, pushed after the 2026-09-28 01:21:43Z merge) was found and recovered by PR #521
  (`ca2fef1`). This unblocked #490: `ensureSeedMarker`
  now accepts a seed from **any** period, so an offline sale after a month rollover starts
  at `0001` instead of refusing with
  `ต้องเชื่อมต่ออินเทอร์เน็ตหนึ่งครั้งเพื่อเตรียมเลขเอกสารก่อนใช้งานออฟไลน์` (08 §9 E8).
  #488 (discard exactness / `void_offline` follow-up) closed 2026-09-28.
