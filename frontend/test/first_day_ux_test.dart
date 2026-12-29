// What a new clerk ran into in the review of 2026-12-29: a list that did not
// come from the server read as "none", the vehicle search found less than the
// sell box and led nowhere, bills spoke English, and a grey button or an
// unprotected browser gave no reason.

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/app.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/router/app_router.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_purchase_orders_repository.dart';
import 'package:srisurart_pos/data/repositories/api_quotes_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/purchase_orders_repository.dart';
import 'package:srisurart_pos/data/repositories/quotes_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/data/repositories/snapshot_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/bills_screen.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/purchase_orders_screen.dart';
import 'package:srisurart_pos/presentation/screens/quotes_screen.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/screens/settings_screen.dart';
import 'package:srisurart_pos/presentation/screens/vehicle_search_screen.dart';
import 'package:srisurart_pos/presentation/widgets/credit_not_deducted_banner.dart';
import 'package:srisurart_pos/presentation/widgets/app_shell.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_product_card.dart';
import 'package:srisurart_pos/presentation/widgets/font_scale_controller.dart';
import 'package:srisurart_pos/presentation/widgets/list_page.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/theme_controller.dart';

import 'support/checkout_actions.dart';
import 'support/fake_sync_facade.dart';
import 'support/real_fonts.dart';
import 'support/stock_tasks.dart';

/// The server does not answer until [ok].
class _NoAnswer extends ProductsRepository {
  _NoAnswer(super.db);

  bool ok = false;

  @override
  bool get upToDate => ok;
}

class _ServerSnapshots extends SnapshotRepository {
  _ServerSnapshots(super.db);

  @override
  bool get restoresViaServer => true;
}

const _retry = Key('not-loaded-retry');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  late AppDatabase db;
  late _NoAnswer products;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> addProduct(
    String partNo, {
    String name = 'Oil Filter',
    String nameTH = 'ไส้กรองน้ำมันเครื่อง',
    String? compat,
  }) => db
      .into(db.products)
      .insert(
        ProductsCompanion.insert(
          id: 'id-$partNo',
          partNo: partNo,
          name: name,
          nameTH: nameTH,
          category: 'เครื่องยนต์',
          brand: 'NIKKO',
          price: 185,
          cost: 100,
          stock: 9,
          minStock: 1,
          compat: Value(compat),
        ),
      );

  void size(WidgetTester tester, [Size size = const Size(1180, 820)]) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// One page on an empty shop filled by [seed].
  Future<void> withPage(
    WidgetTester tester,
    Widget page,
    Future<void> Function() body, {
    Future<void> Function()? seed,
    List<RepositoryProvider<dynamic>> Function()? also,
    SyncStatus status = SyncStatus.online,
  }) => tester.runAsync(() async {
    size(tester);
    db = AppDatabase(NativeDatabase.memory());
    products = _NoAnswer(db);
    await db.delete(db.products).go();
    await seed?.call();
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(
            db,
            useApi: false,
            useApiRepositories: false,
            syncFacade: FakeSyncFacade(initialStatus: status),
          ),
          RepositoryProvider<ProductsRepository>.value(value: products),
          ...?also?.call(),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider(create: (_) => PendingQuoteCubit()),
            BlocProvider(create: (_) => CartCubit()),
          ],
          child: MaterialApp(home: Scaffold(body: page)),
        ),
      ),
    );
    await settle(tester);
    await body();
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await db.close();
  });

  Finder box(String hint) => find.widgetWithText(TextField, hint);
  const productHint = 'ค้นหาชื่อ รหัส รุ่นรถ';
  const carHint = 'เช่น Toyota Hilux, Honda Civic, Isuzu D-Max...';

  group('a list that did not come is not an empty one', () {
    testWidgets('products: says so, and asks again', (tester) async {
      await withPage(tester, const ProductsScreen(), () async {
        expect(find.text('ไม่พบสินค้า'), findsNothing);
        expect(find.text('โหลดรายการสินค้าไม่สำเร็จ'), findsOneWidget);
        products.ok = true;
        await addProduct('NK-1');
        await tester.tap(find.byKey(_retry));
        await settle(tester);
        expect(find.byKey(_retry), findsNothing);
        expect(find.text('NK-1'), findsOneWidget);
      });
    });

    testWidgets('products: a code not found in an old list is not offered as '
        'a new part', (tester) async {
      await withPage(tester, seed: () => addProduct('NK-1'),
          const ProductsScreen(), () async {
        final add = find.byKey(const Key('products-add-from-search'));
        await tester.enterText(box(productHint), 'ZZ-404');
        await settle(tester);
        expect(find.text('ไม่พบสินค้า'), findsNothing);
        expect(find.text('ไม่พบในรายการของเครื่องนี้'), findsOneWidget);
        expect(add, findsNothing);
        products.ok = true;
        await tester.tap(find.byKey(_retry));
        await settle(tester);
        expect(find.text('ไม่พบสินค้า'), findsOneWidget);
        expect(add, findsOneWidget);
      });
    });

    testWidgets('vehicle search', (tester) async {
      await withPage(tester, const VehicleSearchScreen(), () async {
        await tester.enterText(box(carHint), 'hilux');
        await settle(tester);
        expect(find.textContaining('ไม่พบอะไหล่'), findsNothing);
        products.ok = true;
        await addProduct('NK-1', compat: 'Hilux Vigo');
        await tester.tap(find.byKey(_retry));
        await settle(tester);
        expect(find.text('NK-1'), findsOneWidget);
      });
    });

    for (final (name, page, none, failed) in [
      (
        'quotes',
        const QuotesScreen(),
        'ยังไม่มีใบเสนอราคา · กดปุ่มในหน้าขายเพื่อบันทึก',
        'โหลดใบเสนอราคาไม่สำเร็จ',
      ),
      (
        'purchase orders',
        const PurchaseOrdersScreen(),
        'ยังไม่มีใบสั่งซื้อ',
        'โหลดใบสั่งซื้อไม่สำเร็จ',
      ),
    ]) {
      testWidgets(name, (tester) async {
        var answer = http.Response('<html>', 502);
        final api = ApiClient(httpClient: MockClient((_) async => answer));
        await withPage(
          tester,
          page,
          also: () => [
            RepositoryProvider<QuotesRepository>(
              create: (_) => ApiQuotesRepository(db, api),
            ),
            RepositoryProvider<PurchaseOrdersRepository>(
              create: (_) => ApiPurchaseOrdersRepository(db, api),
            ),
          ],
          () async {
            expect(find.text(none), findsNothing);
            expect(find.text(failed), findsOneWidget);
            answer = http.Response(
              '{"status":"success","data":[],"meta":{"page":1,"limit":100,'
              '"total":0,"totalPages":0}}',
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
            await tester.tap(find.byKey(_retry));
            await settle(tester);
            expect(find.text(failed), findsNothing);
            expect(find.text(none), findsOneWidget);
          },
        );
      });
    }
  });

  group('vehicle search', () {
    for (final typed in ['วีโก้', 'ไส้กรอง hilux', 'Toyota Hilux', 'vigo 2005']) {
      testWidgets('"$typed" finds a part for "Hilux Vigo 2005-2015"', (
        tester,
      ) async {
        await withPage(
          tester,
          const VehicleSearchScreen(),
          seed: () async {
            await addProduct('NK-1', compat: 'Hilux Vigo 2005-2015');
            await addProduct('OTHER', nameTH: 'หัวเทียน', name: 'Spark Plug');
          },
          () async {
            await tester.enterText(box(carHint), typed);
            await settle(tester);
            expect(find.text('NK-1'), findsOneWidget);
            expect(find.text('OTHER'), findsNothing);
          },
        );
      });
    }

    testWidgets('a part found by its car opens on the sell screen', (
      tester,
    ) async {
      await tester.runAsync(() async {
        size(tester);
        db = AppDatabase(NativeDatabase.memory());
        await db.delete(db.products).go();
        await addProduct('NK-1', compat: 'Hilux Vigo 2005-2015');
        await addProduct('OTHER');
        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: repositoryProviders(
              db,
              syncFacade: FakeSyncFacade(),
              useApi: false,
              useApiRepositories: false,
            ),
            child: MultiBlocProvider(
              providers: [
                BlocProvider(create: (_) => ThemeModeCubit()),
                BlocProvider(create: (_) => FontScaleCubit()),
                BlocProvider(create: (_) => UiZoomCubit()),
                BlocProvider(create: (_) => PendingQuoteCubit()),
                BlocProvider(create: (_) => CartCubit()),
              ],
              child: const SrisurartApp(requireLogin: false),
            ),
          ),
        );
        await settle(tester);
        void go(String path) =>
            GoRouter.of(tester.element(find.byType(AppShell))).go(path);
        go(AppRoutes.vehicleSearch);
        await settle(tester);
        await tester.enterText(box(carHint), 'วีโก้');
        await settle(tester);
        await tester.tap(find.text('เปิดในหน้าขาย'));
        await settle(tester);
        expect(tester.widget<TextField>(checkoutSearch).controller!.text, 'NK-1');
        expect(find.byType(CheckoutProductCard), findsOneWidget);
        // From the menu the sell screen is a fresh one again.
        go(AppRoutes.quotes);
        await settle(tester);
        go(AppRoutes.checkout);
        await settle(tester);
        expect(tester.widget<TextField>(checkoutSearch).controller!.text, '');
        await tester.pumpWidget(const SizedBox());
        await settle(tester);
        await db.close();
      });
    });
  });

  group('the Thai name first', () {
    Future<void> sell() async {
      await db
          .into(db.sales)
          .insert(
            SalesCompanion.insert(
              id: 's1',
              receiptNo: 'RC-1',
              subtotal: 370,
              total: 370,
              paymentMethod: 'เงินสด',
              date: DateTime.now(),
            ),
          );
      await db
          .into(db.saleItems)
          .insert(
            SaleItemsCompanion.insert(
              saleId: 's1',
              productId: 'p1',
              name: 'Oil Filter',
              nameTH: const Value('ไส้กรองน้ำมันเครื่อง'),
              partNo: const Value('NK-20415'),
              qty: 2,
              price: 185,
            ),
          );
    }

    for (final (name, page) in [
      ('bills', const BillsScreen() as Widget),
      ('returns', const ReturnsScreen()),
    ]) {
      testWidgets(name, (tester) async {
        await withPage(tester, page, seed: sell, () async {
          expect(
            find.textContaining('1 รายการ · ไส้กรองน้ำมันเครื่อง'),
            findsOneWidget,
          );
          await tester.tap(find.text('RC-1'));
          await settle(tester);
          Finder inPane(String text) => find.descendant(
            of: find.byType(SidePane),
            matching: find.text(text),
          );
          expect(inPane('ไส้กรองน้ำมันเครื่อง'), findsOneWidget);
          expect(inPane('Oil Filter · NK-20415'), findsOneWidget);
        });
      });
    }

    testWidgets('a bill to give back from is found by it, or by the part '
        'number', (tester) async {
      await withPage(tester, const ReturnsScreen(), seed: sell, () async {
        for (final typed in ['ไส้กรอง', 'nk-204', 'oil']) {
          await tester.enterText(find.byType(TextField).first, typed);
          await settle(tester);
          expect(find.text('RC-1'), findsOneWidget, reason: typed);
        }
        await tester.enterText(find.byType(TextField).first, 'หัวเทียน');
        await settle(tester);
        expect(find.text('RC-1'), findsNothing);
      });
    });
  });

  testWidgets('offline, the stock list says why its buttons are grey', (
    tester,
  ) async {
    const why = 'ระบบอยู่ในสถานะออฟไลน์ ไม่สามารถดำเนินการเกี่ยวกับสินค้าได้';
    await withPage(tester, const ProductsScreen(), () async {
      expect(find.text(why), findsNothing);
    });
    await withPage(
      tester,
      const ProductsScreen(),
      status: SyncStatus.degraded,
      () async => expect(find.text(why), findsOneWidget),
    );
  });

  testWidgets('a row of the stock list shows that it opens, not while picking', (
    tester,
  ) async {
    final opens = find.byIcon(Icons.chevron_right);
    await withPage(
      tester,
      const ProductsScreen(),
      seed: () => addProduct('NK-1'),
      () async {
        for (final size in [const Size(390, 844), const Size(1180, 820)]) {
          tester.view.physicalSize = size;
          await settle(tester);
          expect(opens, findsOneWidget);
        }
        await tapStockTask(tester, find.byKey(const Key('bulk-delete-toggle')));
        await settle(tester);
        expect(opens, findsNothing);
      },
    );
  });

  testWidgets('the credit note on the screen is in the font of the app', (
    tester,
  ) async {
    await tester.runAsync(loadRealFonts); // the test font is too wide for it
    await withPage(
      tester,
      const ReturnsScreen(),
      seed: () => db
          .into(db.returns)
          .insert(
            ReturnsCompanion.insert(
              id: 'r1',
              cnNo: 'CN-1',
              saleId: 's1',
              receiptNo: 'RC-1',
              refundSubtotal: 185,
              refundDiscount: 0,
              refundTotal: 185,
              refundMethod: 'เงินสด',
              date: DateTime.now(),
            ),
          ),
      () async {
        await tester.tap(find.textContaining('ประวัติการคืน').first);
        await settle(tester);
        await tester.tap(find.text('CN-1'));
        await settle(tester);
        final paper = find.descendant(
          of: find.byType(Dialog),
          matching: find.textContaining('CN-1'),
        );
        final style = DefaultTextStyle.of(tester.element(paper)).style;
        expect(style.fontFamily, isNotNull);
        expect(style.color, Colors.black);
      },
    );
  });

  testWidgets('what could not come off the tab is told until it is read', (
    tester,
  ) async {
    final sync = FakeSyncFacade();
    await tester.pumpWidget(
      RepositoryProvider<SyncFacade>.value(
        value: sync,
        child: const MaterialApp(
          home: Scaffold(body: CreditNotDeductedBanner()),
        ),
      ),
    );
    expect(find.byType(MaterialBanner), findsNothing);
    sync.creditNotDeducted.value = const [
      CreditNotDeducted(
        receiptNo: 'RC-1',
        mechanicName: 'สมชาย',
        amount: 800,
      ),
    ];
    await tester.pump();
    expect(
      find.text(
        'บิล RC-1: หักจากยอดค้างของช่าง สมชายไม่ได้ ฿800 '
        'เพราะค้างเหลือน้อยกว่ายอดคืน ร้านต้องคืนเงินส่วนนี้ให้ช่าง',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('รับทราบ'));
    await tester.pump();
    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWidgets('money in or out: the fields keep their names while typing', (
    tester,
  ) async {
    await withPage(
      tester,
      const CashDrawerScreen(),
      seed: () => ShiftsRepository(db).openShift(500),
      () async {
        for (final (label, text) in [
          ('จำนวนเงิน', '50'),
          ('หมายเหตุ', 'ค่าน้ำแข็ง'),
        ]) {
          final field = box(label);
          await tester.ensureVisible(field);
          await tester.enterText(field, text);
          await settle(tester);
          final name = find.descendant(of: field, matching: find.text(label));
          expect(name, findsOneWidget);
          // A hint is still there under the typed text, at opacity 0.
          final hidden = tester
              .widgetList<AnimatedOpacity>(
                find.ancestor(of: name, matching: find.byType(AnimatedOpacity)),
              )
              .any((o) => o.opacity == 0);
          expect(hidden, isFalse, reason: label);
        }
      },
    );
  });

  group('settings', () {
    const open = 'เครื่องนี้ยังไม่ได้ล็อกที่เก็บข้อมูล';
    const locked = 'ที่เก็บข้อมูลของเครื่องนี้ถูกล็อกไว้แล้ว';
    for (final (answer, says) in [(false, open), (true, locked), (null, null)]) {
      testWidgets('the browser keeps the data: $answer', (tester) async {
        await withPage(
          tester,
          SettingsScreen(storageLocked: () => answer),
          () async {
            for (final text in [open, locked]) {
              expect(
                find.text(text),
                text == says ? findsOneWidget : findsNothing,
              );
            }
          },
        );
      });
    }

    const onDevice = 'ข้อมูลทั้งหมดเก็บในเครื่อง หากล้างข้อมูลหรือเปลี่ยนเครื่อง '
        'ข้อมูลจะหาย แนะนำสำรองทุกสัปดาห์';
    for (final server in [false, true]) {
      testWidgets('backup says where the data is, server: $server', (
        tester,
      ) async {
        await withPage(
          tester,
          const SettingsScreen(),
          also: () => [
            if (server)
              RepositoryProvider<SnapshotRepository>(
                create: (_) => _ServerSnapshots(db),
              ),
          ],
          () async {
            await tester.tap(find.text('สำรอง/กู้คืน'));
            await settle(tester);
            expect(find.text(onDevice), server ? findsNothing : findsOneWidget);
            expect(
              find.textContaining('ข้อมูลร้านอยู่บนเซิร์ฟเวอร์'),
              server ? findsOneWidget : findsNothing,
            );
          },
        );
      });
    }
  });
}
