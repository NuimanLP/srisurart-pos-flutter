// flutter_bloc RepositoryProvider tree — 27 providers: 22 repositories plus
// ApiClient, BootstrapService, DocCounterSeeder, BillHistorySync and SyncFacade.
// Ported off Riverpod's providers.dart + shift_providers.dart (see
// docs/plans/riverpod-to-bloc.md).

import 'dart:async' show unawaited;

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/db/database.dart';
import '../../data/repositories/bills_repository.dart';
import '../../data/repositories/customers_repository.dart';
import '../../data/repositories/devices_repository.dart';
import '../../data/repositories/favorites_repository.dart';
import '../../data/repositories/mechanics_repository.dart';
import '../../data/repositories/movements_repository.dart';
import '../../data/repositories/parked_repository.dart';
import '../../data/repositories/payment_accounts_repository.dart';
import '../../data/repositories/products_repository.dart';
import '../../data/repositories/purchase_orders_repository.dart';
import '../../data/repositories/quotes_repository.dart';
import '../../data/repositories/returns_repository.dart';
import '../../data/repositories/sales_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/shifts_repository.dart';
import '../../data/repositories/snapshot_repository.dart';
import '../../data/repositories/suppliers_repository.dart';

import '../../core/network/api_client.dart';
import '../../data/repositories/api/api_returns_repository.dart';
import '../../data/repositories/api/api_sales_repository.dart';
import '../../data/repositories/api/api_shifts_repository.dart';
import '../../data/repositories/auth_repository.dart';
import '../../data/repositories/offline_pin_repository.dart';
import '../../data/repositories/owner_import_repository.dart';
import '../../data/storage/token_storage.dart';

import '../../data/repositories/api_customers_repository.dart';
import '../../data/repositories/api_mechanics_repository.dart';
import '../../data/repositories/api_payment_accounts_repository.dart';
import '../../data/repositories/api_products_repository.dart';
import '../../data/repositories/api_purchase_orders_repository.dart';
import '../../data/repositories/api_quotes_repository.dart';
import '../../data/repositories/api_settings_repository.dart';
import '../../data/repositories/api_suppliers_repository.dart';
import '../../data/repositories/review_items_repository.dart';
import '../../data/repositories/api_sale_photos_repository.dart';
import '../../data/repositories/sale_photos_repository.dart';
import '../../data/services/bootstrap_service.dart';
import '../../data/services/doc_counter_seeder.dart';
import '../../data/services/doc_number_service.dart';
import '../../data/services/tenant_cache_guard.dart';
import '../../data/sync/bill_history_sync.dart';
import '../../data/sync/sync_facade.dart';
import '../../data/sync/sync_service.dart';

/// The sale-photo repository, or null on the Drift build (and in a test that
/// does not provide one): the photo button and strips then do not show.
SalePhotosRepository? salePhotosRepositoryOf(BuildContext context) {
  try {
    return context.read<SalePhotosRepository?>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// The bill-history pull, or null on the Drift build (and in a test that does not
/// provide one), whose bills are all made on this device.
BillHistorySync? billHistoryOf(BuildContext context) {
  try {
    return context.read<BillHistorySync?>();
  } on ProviderNotFoundException {
    return null;
  }
}

/// The repository providers, mirroring providers.dart + shift_providers.dart,
/// plus AuthRepository, ApiClient, and ApiRepositories (Ticket #55 / ADR-0010).
/// Wired via `MultiRepositoryProvider` in main.dart.
///
/// [useApi] switches the #56 API-backed WRITE repositories (sales, returns,
/// shifts) in behind the same interfaces (ADR-0010) instead of the Drift-only
/// versions. Read paths (#55) are switched independently by [useApiRepositories].
List<RepositoryProvider> repositoryProviders(
  AppDatabase db, {
  AuthRepository? authRepository,
  OfflinePinRepository? offlinePinRepository,
  ApiClient? apiClient,
  SyncFacade? syncFacade,
  ReviewItemsRepository? reviewItemsRepository,
  DevicesRepository? devicesRepository,
  bool useApi = const bool.fromEnvironment('USE_API_WRITES'),
  bool useApiRepositories = true,
}) {
  final storage = SharedPrefsTokenStorage();
  final client = apiClient ?? ApiClient(tokenStorage: storage);
  final offlinePinRepo = offlinePinRepository ??
      OfflinePinRepository(
        db: db,
        tokenStorage: storage,
        apiClient: client,
      );
  late final Future<void> Function() triggerEntityPull;
  final authRepo = authRepository ??
      AuthRepository(
        apiClient: client,
        tokenStorage: storage,
        offlinePinRepository: offlinePinRepo,
        // Only the API build caches a tenant's data; the Drift build is one shop.
        tenantGuard: useApi ? TenantCacheGuard(db) : null,
        onTenantCacheReset: () => triggerEntityPull(),
      );

  // Bills other devices sold, or this one before its cache was emptied.
  final billHistory = useApi ? BillHistorySync(db, client) : null;

  late final ProductsRepository productsRepo;
  late final CustomersRepository customersRepo;
  late final MechanicsRepository mechanicsRepo;
  late final SettingsRepository settingsRepo;
  late final SuppliersRepository suppliersRepo;
  late final PaymentAccountsRepository paymentAccountsRepo;

  triggerEntityPull = () async {
    // #474: settings ride the same reconnect hook as products/customers/
    // mechanics — gated on the repo actually being the API one (useApi),
    // not on useApiRepositories, since that's what selects it below.
    final s = settingsRepo;
    final sup = suppliersRepo;
    final pa = paymentAccountsRepo;
    // Not awaited: the first one reads the shop's whole history.
    if (billHistory != null) unawaited(billHistory.run());
    final futures = <Future<void>>[
      if (s is ApiSettingsRepository) s.pullFromServer().then((_) {}),
      // Suppliers follow the same switch as settings (useApi).
      if (sup is ApiSuppliersRepository) sup.pullFromServer().then((_) {}),
      // QR payment accounts: same switch (useApi), pulled whole.
      if (pa is ApiPaymentAccountsRepository) pa.pullFromServer().then((_) {}),
    ];
    if (useApiRepositories) {
      final p = productsRepo;
      final c = customersRepo;
      final m = mechanicsRepo;
      futures.addAll([
        if (p is ApiProductsRepository) p.syncFromServer(),
        if (c is ApiCustomersRepository) c.syncFromServer(),
        if (m is ApiMechanicsRepository) m.syncFromServer(),
      ]);
    }
    await Future.wait(futures);
  };

  // A pull that was cut short goes on by itself, with the next good probe. The
  // bills at most every 30 s: each run reads the newest pages again first.
  final sinceBills = Stopwatch()..start();
  Future<void> finishPulls() async {
    if (billHistory != null &&
        billHistory.failed &&
        sinceBills.elapsed >= const Duration(seconds: 30)) {
      sinceBills.reset();
      unawaited(billHistory.run());
    }
    final p = productsRepo;
    final c = customersRepo;
    final m = mechanicsRepo;
    await Future.wait([
      if (p is ApiProductsRepository && p.pullCutShort) p.syncFromServer(),
      if (c is ApiCustomersRepository && c.pullCutShort) c.syncFromServer(),
      if (m is ApiMechanicsRepository && m.pullCutShort) m.syncFromServer(),
    ]);
  }

  final docNumberService = DocNumberService(db: db);
  final realSyncService = syncFacade is SyncService
      ? syncFacade
      : (syncFacade == null
          ? SyncService(
              db: db,
              apiClient: client,
              tokenStorage: storage,
              onPull: triggerEntityPull,
              onOnlineProbe: finishPulls,
              docNumberService: docNumberService,
            )
          : null);

  // The three write paths of #56. Each API implementation keeps a Drift
  // instance of the same repository to delegate its READS to — those belong to
  // #55 and are untouched here — so the Drift object is constructed either way.
  final driftSales = SalesRepository(db);
  final driftReturns = ReturnsRepository(db);
  final driftShifts = ShiftsRepository(db);

  final salesRepository = useApi
      ? ApiSalesRepository(
          api: client,
          db: db,
          drift: driftSales,
          syncService: realSyncService,
          syncFacade: syncFacade,
          docNumberService: docNumberService,
        )
      : driftSales;
  final returnsRepository = useApi
      ? ApiReturnsRepository(
          api: client,
          db: db,
          drift: driftReturns,
          // A credit note is a queued op (08 §6.1, #452).
          syncService: realSyncService,
          docNumberService: docNumberService,
        )
      : driftReturns;
  // The five read paths of #55, switched by their own flag.
  productsRepo = useApiRepositories
      ? ApiProductsRepository(db, client)
      : ProductsRepository(db);
  customersRepo = useApiRepositories
      ? ApiCustomersRepository(
          db,
          client,
          syncService: realSyncService,
          syncFacade: syncFacade,
        )
      : CustomersRepository(db);
  // 🔴 A credit payment is a money WRITE, so it follows the write switch, not
  // this read one: on the Drift build it stays a local Drift write, and only
  // with `useApi` does it go through the outbox and require an open drawer.
  mechanicsRepo = useApiRepositories
      ? ApiMechanicsRepository(
          db,
          client,
          writesToServer: useApi,
          syncService: realSyncService,
          syncFacade: syncFacade,
        )
      : MechanicsRepository(db);

  // Built after the mechanics repository: closing a shift on the API build
  // sends the outbox first and refuses while anything is left in it (08 §11).
  final shiftsRepository = useApi
      ? ApiShiftsRepository(
          api: client,
          db: db,
          drift: driftShifts,
          mechanics: mechanicsRepo,
          // A parked sale attempt blocks a close too (its fate is unknown).
          sales: salesRepository,
          syncService: realSyncService,
          syncFacade: syncFacade,
        )
      : driftShifts;
  final poRepo = useApiRepositories
      ? ApiPurchaseOrdersRepository(db, client)
      : PurchaseOrdersRepository(db);
  final quotesRepo = useApiRepositories
      ? ApiQuotesRepository(db, client)
      : QuotesRepository(db);
  final bootstrapService = BootstrapService(db: db, apiClient: client);
  final docCounterSeeder = DocCounterSeeder(db: db, apiClient: client);
  // #460: on the API build a settings edit is `PATCH /settings` (online
  // only, 08 §6.2) and sign-in pulls `GET /settings` (main.dart); #474: the
  // reconnect hook (`triggerEntityPull` above) pulls it too.
  settingsRepo = useApi
      ? ApiSettingsRepository(
          db,
          client,
          syncFacade: syncFacade ?? realSyncService,
        )
      : SettingsRepository(db);
  // On the API build the server's suppliers are the truth (an owner import
  // writes them): pulled into Drift, edited online only (2026-10-08).
  suppliersRepo = useApi
      ? ApiSuppliersRepository(db, client, syncFacade: syncFacade ?? realSyncService)
      : SuppliersRepository(db);
  // QR payment accounts (owner 2026-10-10): on the API build the server's are
  // the truth — pulled into Drift, edited online only by the owner.
  paymentAccountsRepo = useApi
      ? ApiPaymentAccountsRepository(
          db,
          client,
          syncFacade: syncFacade ?? realSyncService,
        )
      : PaymentAccountsRepository(db);

  return [
    RepositoryProvider<ProductsRepository>.value(value: productsRepo),
    RepositoryProvider<CustomersRepository>.value(value: customersRepo),
    RepositoryProvider<MechanicsRepository>.value(value: mechanicsRepo),
    RepositoryProvider<SalesRepository>.value(value: salesRepository),
    // The บิลทั้งหมด list: the server's bills on the API build (read-only).
    RepositoryProvider<BillsRepository>.value(
      value: useApi ? ApiBillsRepository(db, client) : BillsRepository(db),
    ),
    RepositoryProvider<BillHistorySync?>.value(value: billHistory),
    RepositoryProvider<ReturnsRepository>.value(value: returnsRepository),
    RepositoryProvider<PurchaseOrdersRepository>.value(value: poRepo),
    RepositoryProvider<QuotesRepository>.value(value: quotesRepo),
    RepositoryProvider<ParkedRepository>.value(value: ParkedRepository(db)),
    // Sell-screen favorites: this device only (AppMeta), same on both builds.
    RepositoryProvider<FavoritesRepository>.value(
      value: FavoritesRepository(db),
    ),
    RepositoryProvider<MovementsRepository>.value(value: MovementsRepository(db)),
    RepositoryProvider<SuppliersRepository>.value(value: suppliersRepo),
    RepositoryProvider<SettingsRepository>.value(value: settingsRepo),
    RepositoryProvider<PaymentAccountsRepository>.value(
      value: paymentAccountsRepo,
    ),
    // Sale photo evidence (10_SALE_PHOTO_EVIDENCE.md): the API build only —
    // null on the Drift build, where no server holds photos and no button shows.
    RepositoryProvider<SalePhotosRepository?>.value(
      value: useApi ? ApiSalePhotosRepository(db, client) : null,
    ),
    RepositoryProvider<SnapshotRepository>.value(value: SnapshotRepository(db, restoresViaServer: useApi)),
    RepositoryProvider<ShiftsRepository>.value(value: shiftsRepository),
    RepositoryProvider<AuthRepository>.value(value: authRepo),
    RepositoryProvider<OfflinePinRepository>.value(value: offlinePinRepo),
    RepositoryProvider<ApiClient>.value(value: client),
    RepositoryProvider<BootstrapService>.value(value: bootstrapService),
    // #188: seeded on app open / login by `seedDocCountersOnSignIn` (main.dart).
    RepositoryProvider<DocCounterSeeder>.value(value: docCounterSeeder),
    RepositoryProvider<ReviewItemsRepository>.value(
      value: reviewItemsRepository ?? ReviewItemsRepository(client),
    ),
    RepositoryProvider<DevicesRepository>.value(
      value: devicesRepository ?? DevicesRepository(client),
    ),
    // Settings → กู้คืนข้อมูล on the API build: the owner replaces the shop's
    // data on the server; then this cache is emptied, pulled from zero and its
    // document counters re-read.
    RepositoryProvider<OwnerImportRepository>.value(
      value: OwnerImportRepository(
        client,
        db,
        pull: triggerEntityPull,
        seedDocCounters: docCounterSeeder.seed,
        history: billHistory,
      ),
    ),
    // Phase 2: SyncFacade contract seam (Slice 0d / Ticket #269).
    // Swapped to real SyncService in slice 8-c (#228).
    RepositoryProvider<SyncFacade>.value(
      value: syncFacade ??
          realSyncService ??
          const NullSyncFacade(),
    ),
  ];
}
