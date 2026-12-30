# Client-side Flutter

> Moved verbatim from `CLAUDE.md` on 2026-10-23 (docs review R9). These rules still bind; `CLAUDE.md`'s index says when to read this file.
> Scope: `frontend/lib/presentation/`, UI zoom, web build checks, tenant-scoped cache, customer/mechanic pull, web DB assets.

**Client-side Flutter:**
- `setState(() { x = …; })`, never the arrow form, **when the assigned value is a
  `Future`** — the arrow form trips a Flutter assertion (compiled out in release builds,
  which is why it hid for a while).
- **The look (owner 2026-12-29, `docs/report/new-look-2026-12-29/SPEC.md` + two pictures):** white sheets on the grey-blue
  page, no borders, square corners (7-10), no pills. Orange is the one main button of a screen (`FilledButton`), never an icon
  or a second button (`OutlinedButton` = grey block). Yellow = low stock, red = out or debt. Nothing under 13 px, 48 px to
  touch. Colours from `ColorScheme`/`AppTones`, sizes from `AppType`, filters are `PageChip`.
  Colour to find things by (owner 2026-12-30), always beside its word: a product category is a small square, `CategoryLabel`
  (the colour comes from its name, `AppColors.catColor`, and stays when others are added or deleted); a kind of work is an icon
  (`AppColors.selling`/`papers`/`goods`/`people`/`shop`/`setup`), the same in the menu, on the place's pages and in every other menu.
- **Whole-screen zoom (#686):** `UiZoom` wraps the app in `MaterialApp.builder`. Code that needs the real
  window size must use `MediaQueryData.fromView(View.of(context))`; everything else uses `MediaQuery`
  (the zoomed logical screen). The route smoke test runs every screen at 3x on 1920x1080 and 2x on
  1366x768 — a new screen must pass both. The zoom card's Thai strings are `agent ร่าง` (owner to ratify).
- **Look at the built web app, not only the tests (#693, 2026-10-12):** three layout bugs passed 1848 tests and were only
  seen by eye (a `Container(alignment:)` inside a `Wrap` fills the whole row — wrap it in `IntrinsicWidth`). For a local
  look: `flutter build web --no-web-resources-cdn` (CanvasKit from gstatic is blocked in the app's
  browser pane), serve `build/web`, and unregister the service worker + clear caches before re-checking a rebuild — `sw.js`
  otherwise serves the previous build.
- 🔴 **`web/sw.js` answers only for files of the web build** (`isBuildFile`, an allow-list). Until 2026-12-28 it cached everything
  outside `/api/`, `/health/ready` included: the app said "online" with the server stopped and queued no sale. A new file
  the app needs offline goes in `PRECACHE_ASSETS` or a build folder; a new server path needs nothing. The probe is a
  `HEAD`, which no worker answers. `test/service_worker_test.dart` runs the real file in Node.
- 🔴 **A till that stays open gets a release only through the update notice** (`initServiceWorker` in `web/index.html`). The page asks for a new
  `sw.js` itself (on load, every 30 minutes, when it comes back into view or online), because a till open all day is never
  reloaded. The notice needs a worker that waits for an OLDER one (`reg.waiting && reg.active`; WebKit gives a first visit a
  controller too early), and only its button reloads the page. Tested in Chromium and WebKit: `frontend/web_test` (no Flutter build; the command is in its `package.json`).
- **A products/customers/mechanics pull waits out a 429** (`SinglePull.page`: the same page again after
  Retry-After or 1-2 s; at most 10 s of waiting for the whole pull, because the pay button waits for it). One that still
  ends short sets `pullCutShort`, and the next good health probe goes on with it (`onOnlineProbe`); a 4xx verdict does not.
  A bill history that `failed` is started again there too, at most every 30 s.
- **Icons are tree-shaken** (the shipped icon font holds only the icons the code names): an `IconData` built at run time fails the build.
- **A table that can reach hundreds of rows uses `LazyDataTable`**, not `DataTable`, which builds every row before the first frame
  (2,000 products: 10 s frozen). Its columns need widths that do not depend on the content.
- **Local cache is tenant-scoped (API build, #539):** `AppMeta tenant_id` + `TenantCacheGuard`;
  a switch resets via `resetTenantCache`/`resetPulledCache` and is **refused with unsent work**
  (`TENANT_SWITCH_UNSENT_WORK`, `ENROL_UNSENT_WORK`). `cacheGeneration` fences late pulls/seeds, and
  `ApiClient` has a session generation so a stale refresh/401/token never acts for the next user
  (#534/#536). Replies to in-flight online writes are not fenced (accepted limit).
- **Bill history on the device (API build): `BillHistorySync`.** Every report, the VAT report and the returns search
  read Drift; it brings the shop's bills and credit notes there. 🔴 It adds rows to `sales` / `sale_items` / `returns` /
  `return_items` and changes nothing else (no stock, people, drawer, counters); on a bill that is here it only takes over
  a void, never while an outbox op names the bill; an unclear bill (`UnclearSaleStore`) is not written. State is in
  `sync_cursors` (`bills`, `bills:returns`, `bills:sales`), so every cache reset clears it with the bills. 🔴 The server
  filters by a bill's `date`, not by change: each run re-reads the last 7 days, and a bill older than that again when a
  new credit note names it; it ends by comparing `meta.total` with the rows here, and reads the whole history once more
  when some are missing. **A server change that can alter an older bill in another way needs its own signal here.**
  A screen that counts from local bills shows `BillHistoryNotice` with its `period` (one shared line; it also starts the
  runs: on opening, another period, app resume, and a retry after a failure). A run within a minute of one that ended
  well asks nothing (`goodFor`; 300 requests a minute per route per shop), except for `current: true`: the closing report and
  the tax report. Where only a count or a list is local, give the notice its own `text`: server totals are not in doubt.
- **Customer/mechanic pull keeps local totals under unsent money ops** (`outbox_ledger_refs.dart`): rows referenced by `sale.create`/`sale.void_offline`/`return.create`/`credit_payment.create` (any status) or a queued credit payment keep `points`/`totalSpend` / `creditBalance`/`totalSales`/`totalDiscount`/`totalMarkup`; the guard is recomputed per page inside the write txn and the saved cursor never passes a protected row. A new money-op type must be added to `_moneyOps`.

## Web DB assets (from the migration-status section)

**Web DB:** needs `web/sqlite3.wasm` + `web/drift_worker.js` matching the pub-locked
`sqlite3`/`drift` versions (`frontend/web/WEB_DB_ASSET_VERSIONS.txt`); CI fails the build
on any skew. 🔴 **Bumping `drift` or `sqlite3` → re-download both assets from the
matching GitHub release tags and update the version file** — a skew changes SQLite-core
or worker-cancellation behaviour, it isn't cosmetic. 🔴 **#266** (browsers without
`dedicatedWorkersInSharedWorkers` hit a `LinkError` on `xFileControl` in drift's
non-OPFS fallback): a fix (stub `xFileControl` → `SQLITE_NOTFOUND`) merged 2026-09-17
by `LomerAlloys` (`docs/handoff_log/ticket-266-web-db-linkerror.md`, PR #310), and the
GitHub issue was closed 2026-09-19 (verified 2026-09-23) — #241 (PWA precache manifest)
is no longer blocked on it.
