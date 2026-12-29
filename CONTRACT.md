# Srisurart POS — Flutter Migration CONTRACT

This is the **binding spec** for the parallel migration. The Contract agent has
made the whole project compile with stubs. Every service agent and screen agent
MUST follow this file so nothing collides. Source of truth for all behaviour:
`D:/Beestation/ร้านศรี/Srisurart Autopart Design System/pos/db.js`.

---

## 0. Hard environment rules (violating these breaks the build)

1. The Flutter project lives ONLY at `C:/srisurart_pos`. Edit with absolute
   paths under `C:/srisurart_pos/`. NEVER create app files under the `D:\` repo.
2. Build/test via the Bash tool with the exact prefix
   `cd /c/srisurart_pos && <cmd>` (cwd resets to the D: repo each call).
3. Use **`dart analyze`** for analysis. NEVER run `flutter analyze` (its LSP
   channel crashes on this machine).
4. Run **`dart run build_runner build`** ONLY if you changed Drift
   `@DataClassName` / `Table` / `@DriftDatabase` code (Schema agent only).
   No `--delete-conflicting-outputs` (removed/ignored). Most agents do NOT touch
   Drift tables and must NOT run build_runner.
5. Do NOT run `flutter pub get` or edit `pubspec.yaml` unless you are the Schema
   agent. Deps already installed: drift, sqlite3_flutter_libs, drift_flutter,
   flutter_bloc, bloc, go_router, intl, uuid, csv, path, path_provider,
   shared_preferences, equatable, google_fonts, flutter_localizations
   (+ dev: drift_dev, build_runner).
6. **Thai UI strings & Thai error messages are behaviour parity** — copy them
   EXACTLY from db.js / the .jsx files. Do not translate or paraphrase.
7. Money rounding must match JS exactly: `round2(v) = (v*100).round()/100`
   (in `lib/core/utils/money.dart`). points = `(total/10).floor()`
   (`pointsFor`). NEVER clamp stock to 0 on a SALE (strict arithmetic);
   manual `adjustStock` DOES clamp at 0.
8. Generate IDs/doc-numbers ONLY via `lib/core/utils/ids.dart`
   (`newUuid()` for entity ids, `docNo(prefix)`). Never inline `DateTime.now()` for a
   document number.
9. Only create/edit the files you are explicitly assigned. Do NOT edit
   `lib/data/db/database.dart`, `lib/core/router/app_router.dart`,
   `pubspec.yaml`, or another agent's file. Need a new shared symbol? Add it
   inside your own file or note it in your final report.
10. After writing your files run `cd /c/srisurart_pos && dart analyze` and fix
    every error IN A FILE YOU OWN. Ignore errors in other agents' files.

---

## 1. Folder layout

```
lib/
  core/
    router/app_router.dart        ← GoRouter + AppRoutes constants (Contract — frozen)
    theme/app_theme.dart          ← AppTheme.light / AppTheme.dark (Schema)
    theme/app_tones.dart          ← AppTones.of(context): text colours ≥ 4.5:1 in either theme; fills of the "next step" (orange, the only filled orange) and disabled buttons
    theme/app_colors.dart         ← brand colors (Schema)
    utils/ids.dart                ← newUuid() (UUIDv7), docNo(prefix) (Schema); `newIdempotencyKey(prefix)` (idempotency keys only; was `newId`, #620)
    utils/money.dart              ← baht(), round2(), pointsFor() (Schema)
    utils/csv_safe.dart           ← csvSafe(Object?) (Schema)
  data/
    db/database.dart              ← AppDatabase + @DriftDatabase + seed (Schema — frozen)
    db/database.g.dart            ← GENERATED (Schema)
    db/tables.dart                ← Drift tables (Schema — frozen)
    db/converters.dart            ← type converters (Schema)
    repositories/                 ← ONE file per repository (see §3)
  domain/
    models/aggregates.dart        ← read aggregates + input DTOs (Contract — frozen)
  presentation/
    repositories/repository_providers.dart ← flutter_bloc RepositoryProvider tree (Contract — frozen)
    blocs/                        ← Cubits (ThemeMode, FontScale, UiZoom, PendingQuote, Cart, ReviewCount)
    screens/                      ← one stub file per screen (screen agents fill in)
    widgets/app_shell.dart        ← nav frame (Contract; screen agents may extend)
  app.dart                        ← SrisurartApp (Contract)
  main.dart                       ← entry point, DB override (Contract)
test/widget_test.dart            ← trivial passing test (Contract)
```

**Frozen** = do not edit without coordinating; service/screen agents consume but
do not modify. Repositories list their owning agent in §3.

---

## 2. Drift tables + columns (from `lib/data/db/tables.dart`)

Row classes are generated with the **`Row` suffix** via `@DataClassName`.
Screens & services consume these row classes DIRECTLY for flat entities.

| Table | Row class | Companion | Key columns |
|---|---|---|---|
| Products | `ProductRow` | `ProductsCompanion` | id, partNo, name, nameTH, category, brand, price(real), cost(real), stock(int), minStock(int), compat?, zone?(legacy), updatedAt?, deletedAt?(v4), imageKey?(text — v15, the server's 32-hex image hash; `/img/<tenantId>/<imageKey>_t.webp`; bytes never in Drift) — offlineOk was dropped in v7 (#272) |
| Categories | `CategoryRow` | `CategoriesCompanion` | name (PK), position(int — palette order) |
| Customers | `CustomerRow` | `CustomersCompanion` | id, code, name, nameTH, phone?, address?, points(int=0), totalSpend(real=0), createdAt(text) |
| Mechanics | `MechanicRow` | `MechanicsCompanion` | id, code, name, nameTH?, nickname?, shopName?, phone?, note?, creditLimit(real=0), creditBalance(real=0), totalSales(real=0), totalCredit(real=0), totalDiscount(real=0), totalMarkup(real=0), createdAt(text) |
| Sales | `SaleRow` | `SalesCompanion` | id, receiptNo, subtotal, discount(=0), total, paymentMethod, customerId?, customerName?, mechanicId?, mechanicName?, mechanicDelta?(real), pointsGranted(int=0), date(dateTime), voided(bool=false), voidedAt?, shiftId?(text — v3, server-issued), paymentAccountId?(text — v14, the QR account of a `โอน/QR` bill; not an FK) |
| SaleItems | `SaleItemRow` | `SaleItemsCompanion` | rowId(autoInc PK), saleId→Sales.id, productId, partNo?, name, nameTH?, qty(int), price(real) |
| PurchaseOrders | `PurchaseOrderRow` | `PurchaseOrdersCompanion` | id, poNo, supplier, status(='open'), createdAt, receivedAt?, cancelledAt? |
| PoItems | `PoItemRow` | `PoItemsCompanion` | rowId(autoInc PK), poId→PurchaseOrders.id, partNo, name, qty(int), cost(real) |
| Returns | `ReturnRow` | `ReturnsCompanion` | id, cnNo, saleId, receiptNo, refundSubtotal, refundDiscount, refundTotal, refundMethod, reason(=''), customerId?, mechanicId?, mechanicName?, date |
| ReturnItems | `ReturnItemRow` | `ReturnItemsCompanion` | rowId(autoInc PK), returnId→Returns.id, productId, name, qty(int), price(real), originalQty?(int) |
| Quotes | `QuoteRow` | `QuotesCompanion` | id, quoteNo, status(='open'), date, validUntil, convertedAt?, subtotal?, discount?, total?, customerName?, customerPhone?, notes?, validDays?(int) |
| QuoteItems | `QuoteItemRow` | `QuoteItemsCompanion` | rowId(autoInc PK), quoteId→Quotes.id, productId?, name, qty(int), price(real) |
| Movements | `MovementRow` | `MovementsCompanion` | id, productId, partNo, name, delta(int), type, note?, stockAfter(int), date |
| Suppliers | `SupplierRow` | `SuppliersCompanion` | id, productId, name, unitCost(real), freight(real=0) |
| CreditPayments | `CreditPaymentRow` | `CreditPaymentsCompanion` | id, receiptNo, mechanicId, amount(real), date, note? |
| Shifts | `ShiftRow` | `ShiftsCompanion` | id(text PK holding a UUIDv7 — `newUuid()` offline / server-issued online; #616), dateStr(yyyy-MM-dd), startingCash(real), openedAt, closedAt?, physicalCash?(real), isActive(bool=false), autoArchived(bool=false), archivedAt? |
| DrawerEntries | `DrawerEntryRow` | `DrawerEntriesCompanion` | id, shiftId(text)→Shifts.id, type, amount(real), note?, createdAt |
| ParkedSales | `ParkedSaleRow` | `ParkedSalesCompanion` | id, parkedAt, payload(JSON string) |
| SettingsRow | `SettingsRowData` | `SettingsRowCompanion` | id(singleton=0), shopName, shopNameEN, taxRate(real=7), quoteValidDays(int=30), address?, phone?, cashierName?, taxId?, branchNo? |
| AppMeta | `AppMetaRow` | `AppMetaCompanion` | key(PK), value |
| PaymentAccounts | `PaymentAccountRow` | `PaymentAccountsCompanion` | id(PK), nickname, bankCode, kind(`promptpay`\|`image`), promptpayId?, image?(blob), imageMime?, isDefault(bool=false), sortOrder(int=0), updatedAt? — v14; API build = cache of `GET /payment-accounts`, Drift build = the list itself |

**Mapping notes (db.js → Drift):**
- The JS `sa_cash_drawer` (single active shift) is the `Shifts` row with
  `isActive = true`; `sa_shift_history` is every other `Shifts` row.
- `ParkedSales.payload` holds the cart blob (items/customer/mechanic/discount)
  as a JSON string.
- AppMeta seeds `schema_version=2` and `backup_format_version=2` (these are the
  JS `SCHEMA_VERSION` / `BACKUP_FORMAT_VERSION`).
- Drift's own `schemaVersion => 15` (each step is in `database.dart`
  onUpgrade; e.g. v2 = sync bookkeeping + costAtSale; v3 = the columns the
  server's shape forces, ADR-0010; v12 = #417 indexes via `@TableIndex`;
  v13 = #488 `OpEffects` — opId PK + JSON of the deltas an offline op applied;
  v14 = QR accounts (owner 2026-10-10) — `PaymentAccounts` + `Sales.paymentAccountId`;
  v15 = product images (owner 2026-10-10) — `Products.imageKey`);
  the JS migration counter value (2) lives in AppMeta, NOT in Drift's schemaVersion — the two numbers
  are unrelated and coincide only by accident.
- Every write that changes a `Products` row stamps `updatedAt` via
  `ProductsCompanion.stamped` (ADR-0010: the client fetches with
  `?updatedSince=`), and a companion that already carries a stamp keeps it, so
  a server timestamp is never overwritten by the local clock. Two paths are
  deliberately exempt and leave the value as-is: `_seed()` and
  `importLegacyBackup()`, which restore rows rather than change them — so a
  freshly seeded or freshly imported database has null stamps, which `fe.2`
  (#55) has to treat as "never synced" rather than "unchanged".
- `offlineOk` and `Sales.shiftId` are the server's to write; nothing offline
  derives them. Neither appears in `exportSnapshot()` — the backup keeps the JS
  `sa_*` shape, so a shiftId written online does not survive a backup/restore.

---

## 3. Repositories — class + methods + owning agent

All repositories live in `lib/data/repositories/`, take an `AppDatabase` in the
constructor, and are exposed through a flutter_bloc `RepositoryProvider` (§4).
Screens MUST go through these repos — never touch `AppDatabase` directly from
a screen.

Three repos are **already fully implemented** by the Contract agent (low-risk).
The other nine are **stubs that `throw UnimplementedError('<name>: pending <agent>')`**
— the owning service agent replaces the bodies (keep the signatures).

### Fully implemented (Contract agent — do not re-stub)

| File | Class | Methods |
|---|---|---|
| `bills_repository.dart` | `BillsRepository` (API build: `ApiBillsRepository`) | `Future<BillList> getBills({from, to, askServer})` — read-only; from inclusive, to exclusive; Drift build = local bills, API build = `GET /sales` + `GET /returns` (all pages) merged with this device's unsent work, or the local bills with `localOnly: true` when the server does not answer |
| `../sync/bill_history_sync.dart` | `BillHistorySync` (API build only) | `Future<bool> run()` — copies the shop's bills and credit notes from the server into Drift (whole history once, then the last 7 days, then the number of rows is compared); `upToDate` drives the shared `BillHistoryNotice` |
| `movements_repository.dart` | `MovementsRepository` | `Future<List<MovementRow>> getMovements()`; `Future<MovementRow> addMovement({productId,partNo,name,delta,type,note?,stockAfter})` |
| `suppliers_repository.dart` | `SuppliersRepository` | `getSuppliers()`; `getSuppliersForProduct(productId)`; `addSupplier({productId,name,unitCost,freight=0})`; `updateSupplier(id,{...Value patches})`; `deleteSupplier(id)` |
| `settings_repository.dart` | `SettingsRepository` | `Future<SettingsRowData> getSettings()`; `Stream<SettingsRowData> watchSettings()`; `Future<void> updateSettings(SettingsRowCompanion patch)` |
| `shifts_repository.dart` | `ShiftsRepository` | `Future<ShiftWithEntries?> getCashDrawer()` (single active shift, entries newest-first, or null); `Future<List<ShiftWithEntries>> getShiftHistory()` (inactive shifts, newest openedAt first); `Future<ShiftRow> openShift(double startingCash, {String? id})` (08 §11, #453 — several shifts a day: an `id` that already exists → returns that shift unchanged; else archives the prior active shift FIRST, even one opened today — autoArchived+archivedAt if it was never closed — then inserts a new active shift under `id` or a fresh one; wrapped in a txn); `Future<DrawerEntryRow> addDrawerEntry(String type, double amount, String? note)` (throws `'No open shift'` if none active; throws Thai `'ลิ้นชักปิดแล้ว ไม่สามารถบันทึกรายการเงินเพิ่มได้'` once the active shift is closed); `Future<ShiftRow?> closeShift(double physicalCash)` (stamps closedAt+physicalCash, shift stays isActive=true as the current drawer until next openShift archives it; null if none) |

### Stubs (each owned by a service agent)

| File | Class | Owning agent | Method signatures |
|---|---|---|---|
| `products_repository.dart` | `ProductsRepository` | **Products** | `Future<List<ProductRow>> getAll()`; `Future<List<ProductRow>?> getCached()` (what is on the device, for a screen that shows it while `getAll` asks the server; null on the Drift build; the sell screen only); `bool get upToDate` / `Stream<void> get caughtUp` (whether the last `getAll` had the server's whole answer; it came later by itself); `Future<List<String>> getCachedCategories()`; `Stream<List<ProductRow>> watchAll()`; `Future<ProductRow?> getById(id)`; `Future<ProductRow?> add(ProductsCompanion)` (null on dup/blank partNo); `Future<bool> update(id, ProductsCompanion)` (false on partNo collision); `Future<void> delete(id)`; `Future<Set<String>> productIdsWithUnsyncedOps()` (ids an unsent outbox op references); `Future<Map<String, List<ProductDocRef>>> openDocumentRefs(List<ProductRow>)` (open PO / active quote / parked bill naming each product — bulk-delete WARNING only, local Drift reads); `Future<BulkDeleteResult> deleteMany(ids)` (one `delete` per id, refuses outbox-referenced ids, never throws — per-id Thai reasons; `BulkDeleteResult { List<String> deleted; Map<String,String> failed /* id → Thai reason */ }`, same file); `Future<void> adjustStock(productId,delta,type,note?)` (CLAMPS at 0 + movement); `Future<List<String>> getCategories()`; `Future<void> addCategory(name)`; `Future<void> deleteCategory(name)`; `static String catColor(name, categories)`; product images (v15, owner 2026-10-10): `Future<ProductImageUrls?> getImageUrls()` (null on the Drift build / no tenant — placeholders), `Future<void> setImage(productId, Uint8List jpeg)` / `Future<void> removeImage(productId)` (API build only: raw `PUT` / `DELETE /products/:id/image`, `PendingWrites` key, only the reply's `imageKey` written to Drift; the Drift build throws `UnsupportedError` — callers gate on `getImageUrls`) |
| `sales_repository.dart` | `SalesRepository` | **Sales** | `Future<SaleRow> saveSale(SaleInput)` (transactional, Thai 'สต็อกไม่พอ…' throw, strict stock); `Future<List<SaleWithItems>> getSales({DateTime? from, DateTime? to})` (from inclusive, to exclusive, none = all; #417); `Stream<List<SaleWithItems>> watchSales()`; `Future<Map<String,int>> getRefundedQty(saleId)`; a bill whose answer was lost (API build; no-ops on Drift): `wasLeftUnclear(id)`, `hasUnclearSale()`, `unclearSale({selling})`, `watchUnclearSales()`, `checkUnclearSale(id)` (the server settles it for good), `resendUnclearSale(id)` → `UnclearSaleResult` or a throw while unknown; `saveSale` itself asks once after a lost answer (`docs/rules/client-write-path.md`) |
| `returns_repository.dart` | `ReturnsRepository` | **Returns** | `Future<ReturnRow> createReturn(ReturnInput)` (transactional, over-refund/void Thai throws, auto-void parent); `Future<List<ReturnWithItems>> getReturns({DateTime? from, DateTime? to})` (same bounds as getSales) |
| `purchase_orders_repository.dart` | `PurchaseOrdersRepository` | **Purchase Orders** | `Future<List<PurchaseOrderWithItems>> getPOs()`; `Future<PurchaseOrderRow> savePO(PoInput)`; `Future<List<String>> receivePO(id)` (weighted-avg cost, returns unmatched partNos); `Future<void> cancelPO(id)`; `Future<void> deletePO(id)` |
| `quotes_repository.dart` | `QuotesRepository` | **Quotes** | `Future<List<QuoteWithItems>> getQuotes()`; `Future<QuoteRow> saveQuote(QuoteInput)`; `Future<void> updateQuote(id, QuotesCompanion)`; `Future<QuoteRow?> duplicateQuote(id)`; `Future<int> purgeOldQuotes({olderThanDays=90})`; `Future<void> deleteQuote(id)` |
| `parked_repository.dart` | `ParkedRepository` | **Parked** | `Future<List<ParkedSaleRow>> getParked()`; `Future<ParkedSaleRow> parkSale(ParkedInput)`; `Future<ParkedSaleRow> parkPayload(Map)` (a kept `payloadOf`); `Future<bool> takeParked(id, {current, go})` (recall: parks the current cart and deletes the row in one transaction, or changes nothing when `go()` is false; throws when the row is gone already); `Future<void> deleteParked(id)` |
| `favorites_repository.dart` | `FavoritesRepository` | **Favorites** | `Future<Set<String>> getFavorites()`; `Future<Set<String>> toggle(productId)` (returns the new set); top-level `List<ProductRow> favoritesFirst(products, favorites, {onlyFavorites=false})` (starred first, stable). THIS DEVICE ONLY: one JSON array in AppMeta `pos_favorite_product_ids`, no server — same class on the Drift and API builds; a tenant switch (`resetTenantCache`) clears it |
| `mechanics_repository.dart` | `MechanicsRepository` | **Mechanics** | `Future<List<MechanicRow>> getMechanics()`; `Future<List<MechanicRow>?> getCached()` (see Products); `Future<MechanicRow> addMechanic(MechanicsCompanion)` (auto M### code); `Future<void> updateMechanic(id, MechanicsCompanion)`; `Future<void> deleteMechanic(id)`; `Future<CreditPaymentRow> addCreditPayment({mechanicId,amount,note?,paymentMethod,allowOverpayment=false})` (reduces balance, clamp 0; `paymentMethod` + `allowOverpayment` are for the API write, #24 — Drift has no method column and ignores both; the API build queues instead and may throw `CreditPaymentQueued`); `Future<List<CreditPaymentRow>> getCreditPayments({DateTime? from, DateTime? to})` (from inclusive, to exclusive, none = all; #417); outbox (#24, API build only writes it): `Future<List<PendingCreditPaymentRow>> getPendingCreditPayments()`, `Future<void> flushPendingCreditPayments()`, `Future<void> discardRejectedCreditPayment(id)`, `Future<void> resendRejectedAllowingOverpayment(id)` |
| `customers_repository.dart` | `CustomersRepository` | **Customers** | `Future<List<CustomerRow>> getCustomers()`; `Future<List<CustomerRow>?> getCached()` (see Products); `Future<CustomerRow> addCustomer(CustomersCompanion)` (auto CUS### code); `Future<void> updateCustomer(id, CustomersCompanion)`; `Future<void> deleteCustomer(id)` |
| `payment_accounts_repository.dart` | `PaymentAccountsRepository` | **QR accounts** (2026-10-10) | `Future<List<PaymentAccountRow>> getAccounts()` (Drift, `sortOrder` then id); `Future<List<PaymentAccountRow>> getLatestAccounts()` (pulls first on the API build unless Degraded); `Future<PaymentAccountRow> addAccount(PaymentAccountInput)` (max 5 → `PAYMENT_ACCOUNT_LIMIT`; `isDefault` clears the others); `Future<void> updateAccount(id, PaymentAccountsCompanion)` (kind never changes); `Future<void> setDefault(id)`; `Future<void> deleteAccount(id)`; `bool get ownerOnly`; top-level `defaultPaymentAccount(list)` (default, else first). `ApiPaymentAccountsRepository` (`useApi`): online-only writes like settings, `pullFromServer()` replaces the cache (sign-in + `triggerEntityPull`) |
| `snapshot_repository.dart` | `SnapshotRepository` | **Snapshot** | `Future<Map<String,dynamic>> exportSnapshot()` (sa_* keyed + __meta); `Future<void> importLegacyBackup(Map<String,dynamic>)` (atomic; Thai 'ไฟล์สำรองไม่ถูกต้อง — ไม่พบข้อมูล __meta' throw on missing __meta) |

**Behaviour details for the implementers are documented inline at the top of
each stub file** (ported directly from db.js). Read your stub file's header
comment before implementing.

- API build (`USE_API_WRITES`) never seeds demo business data; an already-seeded DB gets a one-time `purgeDemoSeed()` (skipped while outbox ops or queued credit payments exist; deletes only untouched `updatedAt IS NULL` seed rows no local record references; AppMeta marker `demo_seed_purged`, also set by `importLegacyBackup`). The seeded settings identity persists until the first successful `GET /settings`.

---

## 4. Dependency injection (`lib/presentation/repositories/repository_providers.dart` + `lib/presentation/blocs/`)

Repositories are wired via flutter_bloc's `RepositoryProvider`, not Riverpod.

```dart
repositoryProviders(
  AppDatabase db, {
  AuthRepository? authRepository,   // #54
  ApiClient? apiClient,             // #54
  bool useApi = const bool.fromEnvironment('USE_API_WRITES'),  // #56 — WRITES
  bool useApiRepositories = true,                              // #55 — READS
})
```

There are **two switches and they default differently**, because they gate
different halves of the cutover: `useApi` swaps in #56's API **write** paths
(sales, returns, shifts) and is **off** unless a developer passes
`--dart-define=USE_API_WRITES=true`; `useApiRepositories` swaps in #55's API
**read** paths (products, customers, mechanics, purchase orders, quotes) and is
**on**. Read that pairing before changing either: with reads on and writes off,
a Drift `saveSale` moves local stock and the ledger for a bill the server never
saw, and the next sync overwrites those rows with the server's numbers.

It returns the 13 `RepositoryProvider` entries below **plus `AuthRepository`,
`ApiClient` and `BootstrapService`** (#54/#55), 16 in all; `main.dart` wires them via
`MultiRepositoryProvider`, wrapping `AppDatabase.open()`'s single instance.
Screens read a repo with `context.read<XRepository>()` (never `context.watch` —
repos are DI, not reactive state).

`useApi` (#56) is the phase-1 cutover switch and **defaults to false**: the shop
keeps running the Drift build (CLAUDE.md, *"no cutover is planned for phase 1"*),
and `--dart-define=USE_API_WRITES=true` is what a developer flips to test against
a server. When true, three of the entries below are swapped for their
write-through API implementations from `lib/data/repositories/api/` —
`SalesRepository` → `ApiSalesRepository`, `ReturnsRepository` →
`ApiReturnsRepository`, `ShiftsRepository` → `ApiShiftsRepository`. **The types
in the table do not change**, which is the whole point of ADR-0010: each API
class `implements` the concrete Drift class's implicit interface and keeps a
Drift instance to delegate its reads to, so no screen can tell the difference.
`useApi` also arms the owner's 2026-09-13 shift guards, all on the API side of
the interface: `ApiSalesRepository.saveSale` and
`ApiMechanicsRepository(db, client, writesToServer: useApi).addCreditPayment`
(with `writesToServer` false — the Drift build — it is the plain Drift write:
no outbox, no shift check)
refuse with `PosException('NO_OPEN_SHIFT', …)` while the cached drawer is not
open (`isActive && closedAt == null`, `api_wire.dart hasOpenShift`), and
`ApiShiftsRepository(…, mechanics:, syncService:)` sends the outbox before
`closeShift` and refuses (`OUTBOX_NOT_EMPTY`) while ANY `outbox_ops` row remains
— `pending`, `stuck` or `rejected`, any type (08 §11, #452) — and queues
`shift.open` / `drawer.entry` offline under the client id + key it minted. With `useApi` false none of this runs.
`useApi` also swaps `SettingsRepository` → `ApiSettingsRepository`
(`lib/data/repositories/api_settings_repository.dart`, #460): reads stay on
the Drift row, `updateSettings` is `PATCH /settings` (online-only, 08 §6.2 —
Degraded or no link → a Thai `PosException`, never a local write), and
`pullFromServer` (`GET /settings`) runs on app open / login via
`pullSettingsOnSignIn` in `main.dart`, and again from `triggerEntityPull`
(`SyncService.onPull`, #474) so a reconnect after an offline app-open
refreshes it without waiting for the next login. `BootstrapService` stays
unwired.

| Repository | Type |
|---|---|
| `ProductsRepository` | `RepositoryProvider<ProductsRepository>` |
| `CustomersRepository` | `RepositoryProvider<CustomersRepository>` |
| `MechanicsRepository` | `RepositoryProvider<MechanicsRepository>` |
| `SalesRepository` | `RepositoryProvider<SalesRepository>` |
| `ReturnsRepository` | `RepositoryProvider<ReturnsRepository>` |
| `PurchaseOrdersRepository` | `RepositoryProvider<PurchaseOrdersRepository>` |
| `QuotesRepository` | `RepositoryProvider<QuotesRepository>` |
| `ParkedRepository` | `RepositoryProvider<ParkedRepository>` |
| `FavoritesRepository` | `RepositoryProvider<FavoritesRepository>` |
| `BillsRepository` | `RepositoryProvider<BillsRepository>` |
| `MovementsRepository` | `RepositoryProvider<MovementsRepository>` |
| `SuppliersRepository` | `RepositoryProvider<SuppliersRepository>` |
| `SettingsRepository` | `RepositoryProvider<SettingsRepository>` |
| `PaymentAccountsRepository` | `RepositoryProvider<PaymentAccountsRepository>` (QR accounts; `useApi` → `ApiPaymentAccountsRepository`) |
| `SalePhotosRepository` | `RepositoryProvider<SalePhotosRepository?>` — **nullable**: `ApiSalePhotosRepository` when `useApi`, `null` on the Drift build (no server holds photos; the button and strips then do not show). Read it with `salePhotosRepositoryOf(context)`, never `context.read<SalePhotosRepository>()`. Sale photo evidence, `docs/Backend_design/10_SALE_PHOTO_EVIDENCE.md` |
| `SnapshotRepository` | `RepositoryProvider<SnapshotRepository>` |
| `ShiftsRepository` | `RepositoryProvider<ShiftsRepository>` |
| `AuthRepository` | `RepositoryProvider<AuthRepository>` (#54) |
| `ApiClient` | `RepositoryProvider<ApiClient>` (#54) |
| `BootstrapService` | `RepositoryProvider<BootstrapService>` (#55 — fills the cache at login) |

Cross-screen/app-wide UI state lives in Cubits under `lib/presentation/blocs/`
(plus `ThemeModeCubit`/`FontScaleCubit` in `lib/presentation/widgets/`, kept
alongside their persistence helpers), wired via `MultiBlocProvider` in
`main.dart`:

| Cubit | State | Purpose |
|---|---|---|
| `ThemeModeCubit` | `ThemeMode` | app-wide light/dark, persisted `sa_pos_theme` |
| `FontScaleCubit` | `double` | app-wide text scale, persisted `sa_pos_font_scale` |
| `UiZoomCubit` | `double` | whole-screen zoom (1/1.5/2/2.5/3x, capped per screen), persisted `sa_pos_ui_zoom`; applied via `UiZoom` in `MaterialApp.builder` |
| `PendingQuoteCubit` | `QuoteWithItems?` | QuotesScreen → CheckoutScreen quote hand-off |
| `CartCubit` | `List<CartLine>` | checkout cart (add/setQty/setPrice/clear). Also holds the bill while it is being saved (`startSaving`/`endSaving`, `saving`, `heldScans`, `saveNote`): the save outlives the screen, so a screen opened meanwhile is locked, only the bill that was sold is cleared, and a failure is still said. `signedOut()` for a deliberate logout |
| `ReviewCountCubit` | `int` | items pending in รอเจ้าของ → รอตรวจ, for the menu's owner count (`refresh`/`reviewedOne`; no polling) |

Screen agents may add their own Cubit **inside their own screen file or a new
file under `lib/presentation/blocs/`** — do not add repositories to
`repository_providers.dart` (Contract-owned).

---

## 5. Screens — class + file + route + sub-views + owning agent

All screens are `StatelessWidget`/`StatefulWidget` stubs returning a
`Scaffold`. The router imports them by these exact class names. Each screen
agent fills in its file (and may create additional widget files under
`lib/presentation/`).

Screens consume **Drift row classes + repository injection** (rule §3) —
never `AppDatabase`. One-shot loads use a `FutureBuilder` fed by a future
created in `initState` (or an explicit `_refresh()` that calls `setState`) —
never inline in `build`.

| File (`lib/presentation/screens/`) | Class | Route path (AppRoutes) | Sub-views OWNED by this screen agent |
|---|---|---|---|
| `checkout_screen.dart` | `CheckoutScreen` | `/` (`checkout`, home) | Receipt modal (+ `ถ่ายรูปหลักฐานสินค้า` button → `SalePhotoSheet`, `widgets/sale_photo_sheet.dart`), LowStockAlert (one closable line under the chips; its list is a dialog), parked bills (their count is always in sight: a line in the bill head, `พัก N` on the phone's tab), `UnclearSaleDialog` + its banner (a bill whose answer was lost), save-quote, mechanic override. Two steps (UX stage C): the bill beside the products (from `AppBreakpoints.checkoutTwoPane` of its own width; below it two tabs), then `PaymentStep` over the products with the bill read-only beside it. This file owns the state and the rules; its widgets take values and callbacks: `checkout_product_pane.dart` (one box for scan + `ProductSearchIndex` search, chips with `ค้นหารุ่น` pinned at the end, tiles two across on an iPad on its side), `checkout_product_card.dart` (a picture only when the product has one), `checkout_bill_pane.dart` (navy head with who the bill is for, the discount opens from its row, total and buttons pinned), `checkout_cart_line.dart`, `checkout_party_picker.dart`. Every scan goes through `_onScan` (see `scan_keys.dart` below); a sale never starts from it |
| `products_screen.dart` | `ProductsScreen` | `/products` (`products`) | Opens on the stock list (search · `งานสต็อก` · `เพิ่มสินค้า`; no tabs since 2026-12-29). The `งานสต็อก` menu reaches the rest: LabelPrinter (barcode print; one product also from its Edit form), `สั่งซื้อ`, supplier editor, price calculator, stock report (these three replace the list, chip `products-back` returns), vehicle search (dialog), categories, bulk delete, stocktake `ตรวจนับสต็อก` (`StocktakePage`, `widgets/stocktake_view.dart`; full-screen page, no route; applies through `adjustStock` only), `เพิ่มสินค้า` = `AddByPhotoPage` on a touch device with the API build (`add_by_photo.dart`, full-screen page, no route: photos → price → count → card; parts `photo_camera_session.dart`, `photo_code_reader.dart`, `number_pad.dart`, `domain/models/product_draft.dart`), else the Add form, which stays its `รายละเอียดเพิ่มเติม`; Add-form `วางข้อมูลจาก AI` (`_AiPasteDialog`: paste-only, no clipboard read; `คัดลอกคำสั่งสำหรับ AI` writes `aiProductPrompt(categories)` to the clipboard; `core/utils/ai_product_paste.dart` reads the `#SRI-PRODUCT v1` format of `docs/ai-form-fill/instructions.md`; fills only empty text fields + an unpicked category, marks them `จาก AI — ตรวจ` until edited, a pasted part number goes through the scan dup check, CHECK = warning banner never saved, price/cost/stock never touched; Add only) |
| `purchase_orders_screen.dart` | `PurchaseOrdersScreen` | `/purchase-orders` (`purchaseOrders`) | PO create + receive, PO A4 print (`PurchaseOrderA4View`, `widgets/purchase_order_a4.dart`; no prices on paper) |
| `vehicle_search_screen.dart` | `VehicleSearchScreen` | `/vehicle-search` (`vehicleSearch`) | — (searches with `ProductSearchIndex`; `เปิดในหน้าขาย` goes to `/` with the part number as `extra`, which fills the sell search box) |
| `customers_screen.dart` | `CustomersScreen` | `/customers` (`customers`) | The open customer: everything known, `แก้ไข`, `ลบลูกค้า` |
| `mechanics_screen.dart` | `MechanicsScreen` | `/mechanics` (`mechanics`) | The open mechanic (ยอดค้าง, `รับชำระ`, `พิมพ์ใบแจ้งยอด`, account history, edit, delete); credit-payment intake, credit statement A4 print (`MechanicStatementA4View`, `widgets/mechanic_statement_a4.dart`; total = `creditBalance`, allocation in `domain/reports/credit_statement.dart`) |
| `bills_screen.dart` | `BillsScreen` | `/bills` (`bills`) | Read-only list of a day's (or the last 7 / 30 days') bills + the open bill; reprint = `showReceiptDialog(ReceiptData.copy(…))`: stored figures only, marked `สำเนา`, no sale-done banner; cash received, change, cashier and points balance are not stored, so not printed |
| `returns_screen.dart` | `ReturnsScreen` | `/returns` (`returns`) | the open bill to refund (lines, method, total and submit pinned; whole-bill void), credit-note history + view, `SalePhotoStrip` in the refund detail (`widgets/sale_photo_strip.dart`) |
| `quotes_screen.dart` | `QuotesScreen` | `/quotes` (`quotes`) | QuotesManager (list/filter/CSV/purge; the open quote: convert/view/edit/duplicate/delete), Quote A4 preview |
| `reports_screen.dart` | `ReportsScreen` | `/reports` (`reports`) | net revenue and estimated profit (`NetSales`, as the closing report), bill figures, top products, by-category, low stock, bill sheet (`showSaleBillSheet`: header + `SalePhotoStrip`) |
| `settings_screen.dart` | `SettingsScreen` | `/settings` (`settings`) | a list of topics (ทั่วไป, บัญชี / ผูกเครื่อง, บัญชีรับเงิน QR, ธีม, สำรอง/กู้คืน, ส่งออก CSV): from 900 px beside the open topic, narrower over it with `← ตั้งค่า` as the way back; BackupRestore (export/import snapshot), ExportCSV, tax id + branch fields (ทั่วไป), sales-tax report for ภ.พ.30 in the export tab (`SalesTaxReportSection`, `widgets/sales_tax_report_section.dart`; figures in `domain/reports/sales_tax_report.dart`; never prints "ใบกำกับภาษีอย่างย่อ") |
| `cash_drawer_screen.dart` | `CashDrawerScreen` | `/cash-drawer` (`cashDrawer`) | ClosingReport popup (+ `พิมพ์รายการ โอน/QR` → `QrTickListPage`, `widgets/qr_bill_ticklist.dart`: A4 tick list of a day's โอน/QR bills, per-account totals = the closing report's split), open/close shift (the shift's sum stands at the right; its `ปิดลิ้นชัก` puts the count in the place of the entries), cash in/out (+ cash-out category chips), `เงินสดออกไปไหน` monthly popup (`DrawerExpenseSummaryView`, `widgets/drawer_expense_summary.dart`; rules in `domain/reports/drawer_expense.dart`) |

**ช่าง, ลูกค้า, บิลทั้งหมด, คืนสินค้า and ใบเสนอราคา are one kind of page** (new look, 2026-12-29):
`ListPage` in `widgets/list_page.dart` = `PageControls`, a `FilterRow`, a `SheetTable` (lazy, 64 px
rows, fewer columns on a narrow window) and the tapped row open in a `SidePane`: beside the table
from 900 px, in place of the page below that (the list stays built behind it; the device's back
button closes it). What belongs to one row is done in its `SidePane`; บิลทั้งหมด and คืนสินค้า share
`BillTable` (`widgets/bill_table.dart`). On คืนสินค้า and ใบเสนอราคา, where the open row has
its buttons pinned at the bottom, messages go through `listSnackBar`, which stays over the table.

`lib/presentation/widgets/app_shell.dart` (`AppShell`) is the persistent nav
frame (a dark rail from 760 px and no top bar, else a top bar and a Drawer). Contract-owned; a screen agent
may extend nav affordances only by coordinating.

**Menu (UX stage D, 2026-12-26): five places + ตั้งค่า.** `lib/presentation/widgets/place_nav.dart`
(`navPlaces`, `navSettings`, `PlaceSwitcher`) groups the routes; the screens and their paths did not
change. The menu opens a place on its first screen, and a switcher at the top of the place reaches
the others; ขาย has none, its ค้นหารุ่น is a chip. On a narrow window under 480 px tall, or with the
on-screen keyboard open, the switcher is in the top bar. Tapping the place you are in does nothing.

| Place | Screens, in switcher order |
|---|---|
| ขาย | `/` ขายสินค้า · `/vehicle-search` ค้นหารุ่น |
| บิล | `/bills` บิลทั้งหมด · `/returns` คืนสินค้า · `/quotes` ใบเสนอราคา |
| สินค้า | `/products` สินค้า/สต็อก · `/purchase-orders` สั่งซื้อ (no switcher: in the `งานสต็อก` menu) |
| ลูกค้า·ช่าง | `/mechanics` ช่าง (whoever owes first, largest balance on top) · `/customers` ลูกค้า |
| ร้านวันนี้ | `/cash-drawer` ลิ้นชัก + the shift state (`ShiftsRepository.watchShiftOpen`; not on a back-office session) · `/reports` รายงาน · `/sales-tax` ภาษีขาย · `/owner-review` รอเจ้าของ; its menu icon carries the `needsOwner` count plus the รอตรวจ count (`ReviewCountCubit`) |
| ตั้งค่า (bottom, apart) | `/settings`; `/devices` is opened from inside it and highlights nothing |

A new screen goes into a place in `navPlaces`, never as a new menu item.

**Sub-views need no stub now** — the owning screen agent creates them. They are
the Flutter equivalents of these JSX files:
Receipt.jsx, ClosingReport.jsx, LabelPrinter.jsx, LowStockAlert.jsx,
QuotesManager (in Quote.jsx), BackupRestore.jsx / SettingsScreen backup sub-tab.

---

## 6. Domain models (`lib/domain/models/aggregates.dart`) — Contract-owned, frozen

**Read aggregates** (header row + item rows):
- `SaleWithItems(SaleRow sale, List<SaleItemRow> items)`
- `PurchaseOrderWithItems(PurchaseOrderRow po, List<PoItemRow> items)`
- `QuoteWithItems(QuoteRow quote, List<QuoteItemRow> items)`
- `ReturnWithItems(ReturnRow ret, List<ReturnItemRow> items)`
- `ShiftWithEntries(ShiftRow shift, List<DrawerEntryRow> entries)`

**Input DTOs** (what transactional services accept):
- `SaleInput { double subtotal, discount, total; String paymentMethod;
  String? customerId, customerName, mechanicId, mechanicName; double? mechanicDelta;
  bool overrideCreditLimit = false; String? id; Map<String, dynamic>? cart; List<SaleLineInput> items }`
  - `overrideCreditLimit` (#56) is the counter's answer to
    'ยืนยันขายเครดิต?', **carried** rather than re-derived: the server refuses an
    over-limit credit bill with `409 CREDIT_LIMIT_EXCEEDED` unless it is set, and
    consent cannot be worked out from a mechanic row a later reader sees.
  - `id` is new for every press; `CartCubit.unclear` keeps the bill whose answer was
    lost, so what is found out about it later never touches another customer's cart,
    and that cart is not sold before. Other goods are.
  - `cart` is the parked-bill payload of the same cart, kept on the device while the
    result is unknown; it is never sent.
  - `SaleLineInput { String productId, name; int qty; double price; String? partNo, nameTH }`
- `ReturnInput { String saleId; List<ReturnLineInput> items; String refundMethod; String? reason }`
  - `ReturnLineInput { String productId, name; int qty; double price; int? originalQty }`
- `PoInput { String supplier; List<PoLineInput> items }`
  - `PoLineInput { String partNo, name; int qty; double cost }`
- `QuoteInput { double? subtotal, discount, total; String? customerName,
  customerPhone, notes; int? validDays; String? status; List<QuoteLineInput> items }`
  - `QuoteLineInput { String? productId; String name; int qty; double price }`
- `ParkedInput { List<SaleLineInput> items; String? customerId, customerName,
  mechanicId, mechanicName; double? discount; Map<String,dynamic> extra }`

The services compute id / docNo / date / pointsGranted / receiptNo themselves —
those are NOT input fields.

---

## 7. Shared helper signatures (`lib/core/utils/`) — Schema-owned

- `String newUuid()` — lowercase UUIDv7 (`Uuid().v7()`); every entity id and id reference (#616, ADR-0010 addendum 2026-10-05). Malformed/uppercase ids are `400 INVALID_ID` server-side.
- `String newIdempotencyKey(String prefix)` — idempotency keys only (renamed from `newId`, #620); legacy `prefix + base36(nowMs) + "_" + uuidShort + "_" + base36(++counter)`; not for entity ids
- `String docNo(String prefix)` — `prefix + last-8-digits(nowMs) + uppercase(first-4 uuidShort)`
- `double round2(num v)` — `(v*100).round()/100` (JS `Math.round(v*100)/100`)
- `int pointsFor(num total)` — `(total/10).floor()`
- `String baht(num v)` — `'฿' + #,##0.##` formatted
- `String baht2(num v)` — `'฿' + #,##0.00` (fixed 2-decimal, for cost/margin views)
- `String csvSafe(Object? v)` — prefixes `'` when value starts with `= + - @ \t \r`
- `dates.dart`: `String dateKey(DateTime)` (yyyy-MM-dd), `String todayKey()`,
  `String monthKey([DateTime? d])` (yyyy-MM, default now), `dayBounds(DateTime)` ([midnight, next midnight) for a SQL WHERE) — the db.js `toISOString().slice(…)` key idiom,
  in LOCAL time; never re-slice `toIso8601String()` inline
- `money.dart`: `int toSatang(num)`, `String csvMoney(int satang)` (`1234.50`, negatives `(107.00)` —
  a leading `-` would be escaped by `csvSafe`)
- `tax_identity.dart`: `parseTaxId(raw)` (13 digits; spaces/dashes are separators; empty = clear) /
  `parseBranchNo(raw)` (5 digits) → `({String? value, String? error})` — validate before saving;
  `formatTaxId` (`X-XXXX-XXXXX-XX-X`), `branchLabel` (`00000` → `สำนักงานใหญ่`)

**Use these — never inline equivalents.** All CSV exporters MUST pass values
through `csvSafe` before quote-escaping. ID/doc numbers come ONLY from `ids.dart`.

---

## 8. Money / stock / Thai-string rules (parity-critical)

- Round money with `round2`. Points = `pointsFor(total)`.
- **SALE stock = strict** (never clamp to 0; underflow is a bug → throw).
  **Manual `adjustStock` clamps at 0.**
- Weighted-average cost on PO receive:
  `round2((oldStock*oldCost + newQty*newCost)/(oldStock+newQty))`.
- Copy Thai error strings EXACTLY from db.js. Key ones:
  - insufficient stock header: `สต็อกไม่พอ:\n` + per-line
    `<name>: ไม่พบในสต็อก` / `<p.name>: สต็อก <stock> แต่ต้องการ <qty>`
  - over-refund header: `คืนเกินจำนวนที่ขาย:\n` + per-line
    `<name>: ไม่อยู่ในบิลนี้` / `<name>: คืนได้อีก <remaining> แต่ขอคืน <qty>`
  - sale not found / voided: `Sale not found` / `Bill already voided`
  - bad backup: `ไฟล์สำรองไม่ถูกต้อง — ไม่พบข้อมูล __meta`
  - payment method literals: `เครดิตช่าง` (mechanic credit sale),
    refund methods `เงินสด` / `หักจากเครดิต` / `โอน`.

---

## 9. Routes (frozen — `lib/core/router/app_router.dart`)

`AppRoutes` constants:

| Constant | Path |
|---|---|
| `AppRoutes.checkout` | `/` |
| `AppRoutes.products` | `/products` |
| `AppRoutes.purchaseOrders` | `/purchase-orders` |
| `AppRoutes.vehicleSearch` | `/vehicle-search` |
| `AppRoutes.customers` | `/customers` |
| `AppRoutes.mechanics` | `/mechanics` |
| `AppRoutes.bills` | `/bills` |
| `AppRoutes.returns` | `/returns` |
| `AppRoutes.quotes` | `/quotes` |
| `AppRoutes.reports` | `/reports` |
| `AppRoutes.settings` | `/settings` |
| `AppRoutes.cashDrawer` | `/cash-drawer` |
| `AppRoutes.ownerReview` | `/owner-review` |
| `AppRoutes.devices` | `/devices` |
| `AppRoutes.salesTax` | `/sales-tax` (`SalesTaxScreen` in `settings_screen.dart`: the export tab's `SalesTaxReportSection` on its own page; still in the export tab too) |

All wrapped in a `ShellRoute` → `AppShell(child: …)`. Navigate with
`context.go(AppRoutes.x)`.

**#143 amendment (API build only).** `AppRoutes.login` = `/login` → `LoginScreen`, outside the
`ShellRoute`, registered only when `USE_API_WRITES` is on (`buildAppRouter(auth: …)`). There, every
route but `/login` redirects to `/login?from=<requested>` unless `AuthCubit` is `Authenticated`, and a
signed-in session on `/login` returns to `from` (in-app paths only). With the flag off the router is
the shell routes above, unchanged.

**#443 PR3 amendment.** No new route. A login with a temporary owner password puts `AuthCubit` in
`AuthPasswordChangeRequired` (not `Authenticated`), so the redirect above keeps it on `/login`, where
`LoginForm` swaps itself for `ChangePasswordForm` (`widgets/change_password_form.dart`) — the same
swap happens inside the Settings `LoginDialog`. A successful change is an ordinary `Authenticated`.
`AppShell` also hosts `CreditNotDeductedBanner` (what a credit note or void could not
take off a mechanic's tab, until read) and `PasswordChangedBanner` under `SyncAlertBanner`.

---

## 10. Workflow reminder for every later agent

1. Read your stub file's header comment + the matching section of db.js.
2. Implement ONLY your assigned file(s). Keep the public signatures in §3 / §5.
3. Use providers (§4) + Drift row classes (§2) + helpers (§7). Never touch
   `AppDatabase` from a screen; never re-inline ids/money/csvSafe.
4. Run `cd /c/srisurart_pos && dart analyze`; fix every error in YOUR files.
5. Do NOT run build_runner / pub get / edit pubspec (Schema agent only).

---

## 11. Shared widgets (`lib/presentation/widgets/`) — UIKit agent

Brand-styled, mostly-const building blocks for all 11 screens. Import the file
you need; do NOT re-implement these. Money goes through `MoneyText`/`baht()`,
confirmations through `showConfirm`, never `showDialog` ad-hoc for yes/no.

| File | Public API | One-liner usage |
|---|---|---|
| `app_button.dart` | `AppButton({required String label, required VoidCallback? onPressed, AppButtonVariant variant = primary, IconData? icon, bool busy=false, bool fullWidth=false, bool big=false})` — `big` = 60 px high: the page's one next step, or beside a big search box; named ctors `AppButton.secondary(...)`, `AppButton.danger(...)`; enum `AppButtonVariant { primary, secondary, danger }` | `AppButton(label: 'บันทึก', onPressed: _save, icon: Icons.save)` |
| `list_page.dart` | `ListPage({controls, filters, list, detail, onCloseDetail})`, `FilterRow`, `SheetTable`, `NameCell`, `AmountCell`, `QuietText`, `SidePane`, `PaneBody`, `PaneRow`, `PaneLine`, `PaneTotal`, `ChoiceButton`, `listSnackBar` | see the head of the file |
| `app_card.dart` | `AppCard({String? title, Widget? trailing, required Widget child, EdgeInsetsGeometry padding = EdgeInsets.all(16)})` | `AppCard(title: 'สรุป', child: ...)` |
| `app_text_field.dart` | `AppTextField({String? label, hint, TextEditingController? controller, String? initialValue, ValueChanged<String>? onChanged, VoidCallback? onSubmitted, bool numeric=false, autofocus=false, enabled=true, String? errorText, Widget? suffix, TextInputAction? textInputAction, int? maxLines=1})`; named ctor `AppTextField.numeric(...)` (decimal keyboard, digit/`.` filter) | `AppTextField.numeric(label: 'ราคา', controller: _price)` |
| `payment_step.dart` | `PaymentStep({total, method, onMethodChanged, cashText, onCashChanged, onConfirm, onBack, mechanic, accounts, selectedAccount, onAccountSelected, submitting})` — values in, callbacks out; `onConfirm` is `Future<void> Function()?` and further presses are ignored until it completes; takes the physical keyboard for cash (Enter never confirms, F9 does what the confirm button does; a scan is the screen's `ScanCatcher`'s, which puts the amount back); also `PaymentMethod`, `cashChange()`, `quickCashAmounts()` | checkout's payment step |
| `not_loaded.dart` | `NotLoaded(String message, {required VoidCallback onRetry})`, `NotLoaded.products({required bool none, …})` — in place of "none" / "not found" when the repository's `upToDate` is false |
| `../../domain/search/product_search.dart` | `ProductSearchIndex(Iterable<ProductRow>)`, `.search(String query)` → matching rows in list order (all for a blank query) — one query over Thai/English name, part number, brand and vehicle, makes and models in either language; build once per list. No regex lookbehind anywhere in `lib/` (Safari < 16.4) | `ProductSearchIndex(products).search('ผ้าเบรก hilux')` |
| `scan_keys.dart` | `ScanCatcher({ValueChanged<String> onScan, Widget child})` — hands over every USB scan on its screen whatever has the focus (also over a dialog), gives the field its text back and swallows the scanner's Enter. Off under another page and in the text field of a dialog not wrapped in `ScanThrough` (sign-in, offline PIN). A widget that takes keys without being a text field (`PaymentStep`) mixes in `ScanUndo` so that its value can be put back. For one amount box on a screen with no use for scans: `scan_guard.dart` (`ScanGuard`, cash drawer; also `isImplausibleCash()`), whose limits `ScanDetector` shares | `ScanCatcher(onScan: _onScan, child: ...)` |
| `money_text.dart` | `MoneyText(num value, {bool emphasis=false, TextStyle? style, Color? color})` — uses `baht()`; `emphasis` = large bold price | `MoneyText(total, emphasis: true)` |
| `confirm_dialog.dart` | `Future<bool> showConfirm(BuildContext context, String title, String message, {bool danger=false, String confirmLabel='ตกลง', String cancelLabel='ยกเลิก'})` — replaces JS `window.confirm` | `if (await showConfirm(context, 'ลบ', 'ยืนยัน?', danger: true)) ...` |
| `empty_state.dart` | `EmptyState({IconData icon=Icons.inbox_outlined, required String message, String? hint, Widget? action})` | `const EmptyState(message: 'ยังไม่มีรายการ')` |
| `loading_view.dart` | `LoadingView({String? message})` | `loading: () => const LoadingView()` |
| `search_field.dart` | `SearchField({String hint='ค้นหา…', ValueChanged<String>? onChanged, TextEditingController? controller, bool autofocus=false})` — leading magnifier + auto clear (✕) button | `SearchField(hint: 'ค้นหาอะไหล่…', onChanged: (q)=>...)` |
| `section_header.dart` | `SectionHeader(String title, {String? subtitle, Widget? trailing})` | `SectionHeader('สินค้าทั้งหมด', trailing: addBtn)` |
| `status_chip.dart` | `StatusChip(String label, {StatusTone tone = neutral})`; factory `StatusChip.of(String status)` maps open/converted/received/expired/cancelled/voided → Thai label+tone; enum `StatusTone { success, info, warning, danger, neutral }` | `StatusChip.of('converted')` or `StatusChip('ค้างชำระ', tone: StatusTone.warning)` |
| `thai_format.dart` | top-level fns: `String thaiInt(num)`; `String thaiDate(DateTime)` (พ.ศ.); `String thaiDateTime(DateTime)`; `String thaiTime(DateTime)`; `String thaiDateSlash(DateTime)` (numeric "23/06/2569", CSV/receipt shape); `String thaiDateTimeSlash(DateTime)` — dates only; money stays in `baht()` | `Text(thaiDate(sale.date))` |
| `theme_controller.dart` | `ThemeModeCubit extends Cubit<ThemeMode> { Future<void> toggle(); Future<void> set(ThemeMode) }`; persists to shared_preferences key `sa_pos_theme` | `context.read<ThemeModeCubit>().toggle()` |
| `ui_zoom.dart` | `UiZoom({required double zoom, required Widget child})` — whole-screen zoom wrapper (scales text, buttons, spacing); wrapped around the app in `MaterialApp.builder` (`lib/app.dart`); `zoom` is `effectiveUiZoom(...)` of `UiZoomCubit` | `builder: (context, child) => UiZoom(zoom: z, child: child!)` |
| `page_controls.dart` | `PageControls({search, actions})` — a list screen's first row; `PageChip({selected, tone, onNavy, trailing, onTap, child})` — the square chip of filters and switchers, for the page (not for a white sheet) | `PageChip(selected: on, onTap: f, child: Text('เบรก'))` |
| `amount_row.dart` | `AmountRow(String label, String value, {String? note, bool total=false})` — one line of a money list, amount at the right; `total` = the sum under a dark line | `AmountRow('รวมทั้งหมด', baht(total), total: true)` |
| `stock_block.dart` | `StockBlock(ProductRow)` — how many are left: grey, yellow when low, red หมด (`stockLevel`); takes its height from the parent | `SizedBox(height: 76, child: StockBlock(p))` |
| `../../core/theme/app_type.dart` | `AppType.name/second/amount/partNo/stock` — the sizes of a list row | `Text(p.partNo, style: AppType.partNo)` |
| `app_shell.dart` | `AppShell({required Widget child})` — Contract+UIKit owned nav frame; a rail (>=760px, no top bar) or a top bar + Drawer with the five places of `place_nav.dart` (§5) and the sync state, whose tap shows the shop name, the state in full and who is signed in; the light/dark toggle is in ตั้งค่า → ธีม since 2026-11-30; do not edit | router `ShellRoute → AppShell(child: ...)` |

**Coordination note (theme toggle):** ตั้งค่า → ธีม sets
`ThemeModeCubit` (`set()`; the topbar toggle was removed 2026-11-30, so
`toggle()` is unused) and persists it; the root `MaterialApp` in `lib/app.dart`
(Contract-owned) reads it via `themeMode: context.watch<ThemeModeCubit>().state`
so the switch repaints the app. Read and write sides must stay on the same
Cubit — converting one without the other compiles clean but breaks silently
at runtime (see `handoff_log/riverpod-to-bloc.md`'s silent-coupling risks).
