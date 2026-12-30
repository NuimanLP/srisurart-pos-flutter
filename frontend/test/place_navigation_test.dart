// UX stage D: the menu is five places plus settings, and a switcher at the
// top of a place reaches the screens grouped in it. Every old route still
// opens the same screen.
//
// Harness as app_shell_rail_test.dart: the real SrisurartApp, Drift DB,
// requireLogin: false.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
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
import 'package:srisurart_pos/data/repositories/auth_repository.dart';
import 'package:srisurart_pos/data/repositories/review_items_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/data/storage/token_storage.dart';
import 'package:srisurart_pos/domain/models/auth_models.dart';
import 'package:srisurart_pos/presentation/blocs/auth_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/review_count_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/bills_screen.dart';
import 'package:srisurart_pos/presentation/screens/cash_drawer_screen.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/screens/customers_screen.dart';
import 'package:srisurart_pos/presentation/screens/devices_screen.dart';
import 'package:srisurart_pos/presentation/screens/mechanics_screen.dart';
import 'package:srisurart_pos/presentation/screens/owner_review_screen.dart';
import 'package:srisurart_pos/presentation/screens/products_screen.dart';
import 'package:srisurart_pos/presentation/screens/purchase_orders_screen.dart';
import 'package:srisurart_pos/presentation/screens/quotes_screen.dart';
import 'package:srisurart_pos/presentation/screens/reports_screen.dart';
import 'package:srisurart_pos/presentation/screens/returns_screen.dart';
import 'package:srisurart_pos/presentation/screens/settings_screen.dart';
import 'package:srisurart_pos/presentation/screens/vehicle_search_screen.dart';
import 'package:srisurart_pos/presentation/widgets/app_shell.dart';
import 'package:srisurart_pos/presentation/widgets/category_label.dart';
import 'package:srisurart_pos/presentation/widgets/font_scale_controller.dart';
import 'package:srisurart_pos/presentation/widgets/hue_icon.dart';
import 'package:srisurart_pos/presentation/widgets/page_controls.dart';
import 'package:srisurart_pos/presentation/widgets/place_nav.dart';
import 'package:srisurart_pos/presentation/widgets/theme_controller.dart';

import 'support/fake_sync_facade.dart';
import 'support/stock_tasks.dart';

class _NoStorage implements TokenStorage {
  @override
  Future<void> clearAll() async {}
  @override
  Future<void> clearAuthTokens() async {}
  @override
  Future<String?> getAccessToken() async => null;
  @override
  Future<String?> getDeviceToken() async => null;
  @override
  Future<String?> getRefreshToken() async => null;
  @override
  Future<AuthUser?> getUser() async => null;
  @override
  Future<void> setAccessToken(String? token) async {}
  @override
  Future<void> setDeviceToken(String? token) async {}
  @override
  Future<void> setRefreshToken(String? token) async {}
  @override
  Future<void> setUser(AuthUser? user) async {}
}

const _landscape = Size(1210, 834);
const _portrait = Size(834, 1210);

/// Every route the old 12-item menu had, with the place it moved to.
const _screens = <(String, Type, String)>[
  (AppRoutes.checkout, CheckoutScreen, 'ขาย'),
  (AppRoutes.products, ProductsScreen, 'สินค้า'),
  (AppRoutes.purchaseOrders, PurchaseOrdersScreen, 'สินค้า'),
  (AppRoutes.vehicleSearch, VehicleSearchScreen, 'ขาย'),
  (AppRoutes.customers, CustomersScreen, 'ลูกค้า·ช่าง'),
  (AppRoutes.mechanics, MechanicsScreen, 'ลูกค้า·ช่าง'),
  (AppRoutes.bills, BillsScreen, 'บิล'),
  (AppRoutes.returns, ReturnsScreen, 'บิล'),
  (AppRoutes.quotes, QuotesScreen, 'บิล'),
  (AppRoutes.reports, ReportsScreen, 'ร้านวันนี้'),
  (AppRoutes.salesTax, SalesTaxScreen, 'ร้านวันนี้'),
  (AppRoutes.settings, SettingsScreen, 'ตั้งค่า'),
  (AppRoutes.cashDrawer, CashDrawerScreen, 'ร้านวันนี้'),
  (AppRoutes.ownerReview, OwnerReviewScreen, 'ร้านวันนี้'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('th', null);
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  late AppDatabase db;
  late FakeSyncFacade facade;
  late CartCubit cart;
  late FontScaleCubit fontScale;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void goTo(WidgetTester tester, String path, {Object? extra}) =>
      GoRouter.of(tester.element(find.byType(AppShell))).go(path, extra: extra);

  /// Runs [body] on the whole app at [size], then puts the shared router back
  /// on the home route.
  Future<void> withApp(
    WidgetTester tester,
    Size size,
    Future<void> Function() body, {
    double zoom = 1.0,
    Future<void> Function()? seed,
    ReviewItemsRepository? reviews,
    bool signedIn = false,
  }) => tester.runAsync(() async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    facade = FakeSyncFacade();
    await seed?.call();
    final zoomCubit = UiZoomCubit();
    final authRepo = AuthRepository(
      apiClient: ApiClient(tokenStorage: _NoStorage()),
      tokenStorage: _NoStorage(),
    );
    final auth = AuthCubit(authRepository: authRepo);
    if (signedIn) {
      auth.emit(
        Authenticated(
          user: const AuthUser(id: 'u1', username: 'owner', role: 'owner'),
          sessionDeviceRole: 'pos',
          passwordChangedAt: DateTime.now(),
        ),
      );
    }
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: repositoryProviders(
          db,
          authRepository: authRepo,
          syncFacade: facade,
          reviewItemsRepository: reviews,
          useApi: false,
          useApiRepositories: false,
        ),
        child: MultiBlocProvider(
          providers: [
            BlocProvider(create: (_) => auth),
            BlocProvider(create: (_) => ThemeModeCubit()),
            BlocProvider(create: (_) => fontScale = FontScaleCubit()),
            BlocProvider(create: (_) => zoomCubit),
            BlocProvider(create: (_) => PendingQuoteCubit()),
            BlocProvider(create: (_) => cart = CartCubit()),
            if (reviews != null)
              BlocProvider(create: (_) => ReviewCountCubit(reviews)),
          ],
          child: const SrisurartApp(requireLogin: false),
        ),
      ),
    );
    await settle(tester);
    if (zoom != 1.0) {
      zoomCubit.emit(zoom);
      await settle(tester);
    }
    await body();
    goTo(tester, AppRoutes.checkout);
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    await db.close();
  });

  group('every route, inside the shell, renders without exception', () {
    for (final (label, size, zoom) in const [
      ('iPad landscape', _landscape, 1.0),
      ('iPad portrait', _portrait, 1.0),
      ('phone', Size(400, 800), 1.0),
      ('zoom3x-fullhd', Size(1920, 1080), 3.0),
      ('zoom2x-laptop', Size(1366, 768), 2.0),
      ('zoom3x-laptop', Size(1366, 768), 3.0),
    ]) {
      testWidgets(label, (tester) async {
        final errors = <String>[];
        await withApp(tester, size, zoom: zoom, () async {
          for (final (path, screen, _) in [
            ..._screens,
            (AppRoutes.devices, DevicesScreen, ''),
          ]) {
            goTo(tester, path);
            await settle(tester);
            expect(find.byType(screen), findsOneWidget, reason: path);
            final e = tester.takeException();
            if (e != null) errors.add('$path: ${'$e'.split('\n').first}');
          }
        });
        expect(errors, isEmpty);
      });
    }
  });

  final rail = find.byKey(const Key('app-shell-rail'));
  Finder menuItem(String label) =>
      find.descendant(of: rail, matching: find.text(label));
  OutboxOpView refused(String id) => OutboxOpView(
    opId: id,
    type: 'sale.create',
    status: OutboxOpStatus.rejected,
    attempts: 1,
    payload: const {},
    createdAt: DateTime(2026, 12, 26),
  );
  Finder segment(String path) => find.byKey(Key('place-switch-$path'));

  Future<void> tapAndSettle(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await settle(tester);
  }

  for (final (label, size) in const [
    ('landscape', _landscape),
    ('portrait', _portrait),
  ]) {
    testWidgets(
      '$label: five places + ตั้งค่า apart, no scrolling, big enough',
      (tester) async {
        await withApp(tester, size, () async {
          final labels = tester
              .widgetList<Text>(
                find.descendant(of: rail, matching: find.byType(Text)),
              )
              .map((t) => t.data)
              .toList();
          expect(labels, [
            'ขาย', 'บิล', 'สินค้า', 'ลูกค้า·ช่าง', 'ร้านวันนี้', //
            'ออนไลน์', 'ตั้งค่า',
          ]);

          final scroll = tester.state<ScrollableState>(
            find.descendant(of: rail, matching: find.byType(Scrollable)),
          );
          expect(scroll.position.maxScrollExtent, 0);

          for (final label in labels) {
            final item = menuItem(label!);
            final ink = tester.getSize(
              find
                  .ancestor(
                    of: item,
                    matching: find.byWidgetPredicate((w) => w is InkResponse),
                  )
                  .first,
            );
            expect(ink.height, greaterThanOrEqualTo(48), reason: label);
            expect(ink.width, greaterThanOrEqualTo(48), reason: label);
            final style = tester.widget<RichText>(
              find.descendant(of: item, matching: find.byType(RichText)),
            );
            expect(
              style.text.style!.fontSize,
              greaterThanOrEqualTo(13),
              reason: label,
            );
          }
          // Kept apart: a clear gap above ตั้งค่า, which sits at the bottom.
          final settings = tester.getRect(menuItem('ตั้งค่า'));
          final today = tester.getRect(menuItem('ร้านวันนี้'));
          expect(settings.top - today.bottom, greaterThan(100));
          expect(settings.bottom, greaterThan(size.height - 40));
        });
      },
    );
  }

  testWidgets('every old destination: one tap, or two through its place', (
    tester,
  ) async {
    await withApp(tester, _portrait, () async {
      for (final (path, screen, place) in _screens) {
        // From a different place, as a user would arrive.
        goTo(
          tester,
          place == 'ตั้งค่า' ? AppRoutes.checkout : AppRoutes.settings,
        );
        await settle(tester);
        await tapAndSettle(tester, menuItem(place));
        if (path == AppRoutes.purchaseOrders) {
          await tapStockTask(
            tester,
            find.byKey(const Key('products-purchase-orders')),
          );
          await settle(tester);
        } else if (find.byType(screen).evaluate().isEmpty) {
          final button = path == AppRoutes.vehicleSearch
              ? find.byKey(const Key('checkout-vehicle-search'))
              : segment(path);
          expect(
            tester.getSize(button).height,
            greaterThanOrEqualTo(48),
            reason: path,
          );
          expect(
            tester.getSize(button).width,
            greaterThanOrEqualTo(48),
            reason: path,
          );
          await tester.ensureVisible(button); // the test font is wide
          await tapAndSettle(tester, button);
        }
        expect(find.byType(screen), findsOneWidget, reason: path);
        // The menu still says which place this is.
        final selected = find.descendant(
          of: rail,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && (w.properties.selected ?? false),
          ),
        );
        expect(selected, findsOneWidget, reason: path);
        expect(
          find.descendant(of: selected, matching: find.text(place)),
          findsOneWidget,
          reason: path,
        );
      }
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a place has one colour: in the menu and on all its pages', (
    tester,
  ) async {
    await withApp(tester, _landscape, () async {
      for (final (path, _, placeName) in _screens) {
        goTo(tester, path);
        await settle(tester);
        final rail = find.byKey(const Key('app-shell-rail'));
        for (final p in [...navPlaces, navSettings]) {
          final icon = tester.widget<Icon>(
            find.descendant(of: rail, matching: find.byIcon(p.icon)),
          );
          expect(
            icon.color,
            p.label == placeName ? p.hue.deep : p.hue.bright,
            reason: '$path: ${p.label}',
          );
        }
        // The switcher's own button, or the way back to the place.
        final place = navPlaces.where((p) => p.label == placeName).firstOrNull;
        if (place == null || (!place.switcher && place.home == path)) continue;
        final head = tester.widget<HueIcon>(
          find.descendant(
            of: find.byType(PageChip),
            matching: find.byType(HueIcon),
          ),
        );
        expect((head.icon, head.hue), (place.icon, place.hue), reason: path);
      }
    });
  });

  testWidgets('a category has the same colour on สินค้า and on ขาย', (
    tester,
  ) async {
    await withApp(tester, _landscape, () async {
      Set<Color?> marks() => {
        for (final e in find.widgetWithText(CategoryLabel, 'ไฟฟ้า').evaluate())
          (tester
                      .widget<Container>(
                        find.descendant(
                          of: find.byWidget(e.widget),
                          matching: find.byType(Container),
                        ),
                      )
                      .decoration!
                  as BoxDecoration)
              .color,
      };
      final onSell = marks();
      expect(onSell, hasLength(1));
      goTo(tester, AppRoutes.products);
      await settle(tester);
      expect(marks(), onSell);
    });
  });

  testWidgets('the menu and the switcher are there for a screen reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await withApp(tester, _landscape, () async {
      for (final label in ['ร้านวันนี้', 'ตั้งค่า', 'ค้นหารุ่น']) {
        expect(
          find.semantics.byLabel(RegExp('^$label')),
          findsOne,
          reason: label,
        );
      }
    });
    semantics.dispose();
  });

  testWidgets('an object sent through go_router `extra` still arrives', (
    tester,
  ) async {
    await withApp(tester, _landscape, () async {
      goTo(
        tester,
        AppRoutes.purchaseOrders,
        extra: const PoPrefill(supplier: 'ร้านทดสอบ'),
      );
      await settle(tester);
      expect(
        tester
            .widget<PurchaseOrdersScreen>(find.byType(PurchaseOrdersScreen))
            .prefill
            ?.supplier,
        'ร้านทดสอบ',
      );
    });
  });

  // The page is on its way out when its first data comes, and only then builds
  // its controls. GoRouterState.of never returned there: the app froze.
  testWidgets('any screen can be left before it has loaded', (tester) async {
    await withApp(tester, _landscape, () async {
      for (final (path, _, _) in _screens) {
        goTo(tester, path);
        await tester.pump();
        goTo(tester, AppRoutes.checkout);
        await settle(tester);
        expect(find.byType(CheckoutScreen), findsOneWidget, reason: path);
      }
    });
  });

  testWidgets(
    'tapping the place you are in keeps the screen and what is typed',
    (tester) async {
      await withApp(tester, _landscape, () async {
        goTo(tester, AppRoutes.customers);
        await settle(tester);
        await tester.enterText(find.byType(TextField).first, 'สมชาย');
        await tapAndSettle(tester, menuItem('ลูกค้า·ช่าง'));
        expect(find.byType(CustomersScreen), findsOneWidget);
        expect(find.text('สมชาย'), findsOneWidget);
      });
    },
  );

  testWidgets('a cart survives a trip through the other places', (
    tester,
  ) async {
    await withApp(tester, _landscape, () async {
      final product = (await db.select(db.products).get()).firstWhere(
        (p) => p.stock > 0,
      );
      cart.add(product);
      await settle(tester);
      final before = cart.state;
      for (final place in [
        'บิล',
        'สินค้า',
        'ลูกค้า·ช่าง',
        'ร้านวันนี้',
        'ขาย',
      ]) {
        await tapAndSettle(tester, menuItem(place));
      }
      expect(find.byType(CheckoutScreen), findsOneWidget);
      expect(cart.state, same(before));
    });
  });

  testWidgets('ร้านวันนี้ says whether the shift is open, and the same button '
      'leads to the drawer', (tester) async {
    await withApp(tester, _portrait, () async {
      await tapAndSettle(tester, menuItem('ร้านวันนี้'));
      expect(find.byType(CashDrawerScreen), findsOneWidget);
      expect(find.text(' · ยังไม่เปิดกะ'), findsOneWidget);

      await tapAndSettle(tester, segment(AppRoutes.reports));
      expect(find.text(' · ยังไม่เปิดกะ'), findsOneWidget);
      final shifts = ShiftsRepository(db);
      await shifts.openShift(500);
      await settle(tester);
      expect(find.text(' · เปิดกะอยู่'), findsOneWidget);

      await tapAndSettle(tester, segment(AppRoutes.cashDrawer));
      expect(find.byType(CashDrawerScreen), findsOneWidget);
      await shifts.closeShift(500);
      await settle(tester);
      expect(find.text(' · ยังไม่เปิดกะ'), findsOneWidget);
    });
  });

  testWidgets(
    'the owner count shows on ร้านวันนี้ in the menu, and on its button',
    (tester) async {
      await withApp(tester, _landscape, () async {
        Finder badgeIn(Finder parent) => find.descendant(
          of: parent,
          matching: find.descendant(
            of: find.byType(Badge),
            matching: find.text('2'),
          ),
        );
        expect(badgeIn(rail), findsNothing);
        facade.emitNeedsOwner([
          for (final id in ['op_1', 'op_2']) refused(id),
        ]);
        await settle(tester);
        expect(badgeIn(rail), findsOneWidget);

        await tapAndSettle(tester, menuItem('ร้านวันนี้'));
        expect(badgeIn(segment(AppRoutes.ownerReview)), findsOneWidget);
        // Beside the word, not on its last letter.
        expect(
          tester.getRect(badgeIn(segment(AppRoutes.ownerReview))).left,
          greaterThanOrEqualTo(
            tester
                .getRect(
                  find.descendant(
                    of: segment(AppRoutes.ownerReview),
                    matching: find.text('รอเจ้าของ'),
                  ),
                )
                .right,
          ),
        );
      });
    },
  );

  testWidgets(
    'the owner count includes the รอตรวจ tab, asked on sign-in and on '
    'entering ร้านวันนี้ only',
    (tester) async {
      var waiting = 3;
      var asked = 0;
      final reviews = ReviewItemsRepository(
        ApiClient(
          tokenStorage: _NoStorage(),
          httpClient: MockClient((req) async {
            if (req.method == 'GET') asked++;
            return http.Response(
              jsonEncode({
                'status': 'success',
                'data': req.method == 'GET' ? const [] : const {},
                'meta': {'total': waiting, 'page': 1, 'limit': 1},
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        ),
      );
      Finder count(Finder parent, String n) => find.descendant(
        of: parent,
        matching: find.descendant(
          of: find.byType(Badge),
          matching: find.text(n),
        ),
      );
      await withApp(
        tester,
        _landscape,
        signedIn: true,
        reviews: reviews,
        () async {
          expect(count(rail, '3'), findsOneWidget);
          expect(asked, 1);

          waiting = 5;
          await tapAndSettle(tester, menuItem('บิล'));
          expect(asked, 1);
          await tapAndSettle(tester, menuItem('ร้านวันนี้'));
          expect(asked, 2);
          expect(count(rail, '5'), findsOneWidget);
          expect(count(segment(AppRoutes.ownerReview), '5'), findsOneWidget);
          await tapAndSettle(tester, segment(AppRoutes.reports));
          expect(asked, 2);

          rail.evaluate().first.read<ReviewCountCubit>().reviewedOne();
          facade.emitNeedsOwner([refused('op_1')]);
          await settle(tester);
          expect(count(rail, '5'), findsOneWidget); // 4 to review + 1 refused
        },
      );
    },
  );

  testWidgets('ค้นหารุ่น has no switcher over it but a way back', (
    tester,
  ) async {
    await withApp(tester, const Size(390, 844), () async {
      goTo(tester, AppRoutes.vehicleSearch);
      await settle(tester);
      expect(segment(AppRoutes.checkout), findsNothing);
      await tapAndSettle(tester, find.byKey(const Key('place-back')));
      expect(find.byType(CheckoutScreen), findsOneWidget);
      expect(find.byKey(const Key('place-back')), findsNothing);
    });
  });

  // The iPad's on-screen keyboard, the largest text and both banners.
  testWidgets(
    'keyboard open on an iPad: the switcher stays, the page fits and keeps '
    'what is typed',
    (tester) async {
      final reviews = ReviewItemsRepository(
        ApiClient(
          tokenStorage: _NoStorage(),
          httpClient: MockClient((_) async => http.Response('{}', 500)),
        ),
      );
      await withApp(
        tester,
        _landscape,
        signedIn: true,
        reviews: reviews,
        () async {
          fontScale.emit(1.25);
          facade.emitNeedsOwner([refused('op_1')]);
          for (final (path, keyboard) in const [
            (AppRoutes.mechanics, 380.0),
            (AppRoutes.returns, 325.0),
          ]) {
            goTo(tester, path);
            await settle(tester);
            expect(tester.takeException(), isNull, reason: path);
            await tester.enterText(find.byType(TextField).first, 'กข');
            tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
            await settle(tester);
            expect(tester.takeException(), isNull, reason: path);
            expect(segment(path).hitTestable(), findsOneWidget, reason: path);
            expect(find.text('กข'), findsOneWidget, reason: path);

            tester.view.viewInsets = FakeViewPadding.zero;
            await settle(tester);
            expect(find.text('กข'), findsOneWidget, reason: path);
          }
        },
      );
    },
  );

  testWidgets(
    'a switcher button pressed while the keyboard closes still works, '
    'and the row keeps its scroll position',
    (tester) async {
      await withApp(tester, const Size(390, 844), () async {
        goTo(tester, AppRoutes.cashDrawer);
        await settle(tester);
        tester.view.viewInsets = const FakeViewPadding(bottom: 336);
        await settle(tester);
        ScrollPosition row() => tester
            .state<ScrollableState>(
              find
                  .ancestor(
                    of: segment(AppRoutes.reports),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        await tester.drag(segment(AppRoutes.cashDrawer), const Offset(-180, 0));
        await settle(tester);
        final put = row().pixels;
        expect(put, greaterThan(100));

        // The press takes the focus, so the keyboard closes under the finger.
        final press = await tester.startGesture(
          tester.getCenter(segment(AppRoutes.reports)),
        );
        await tester.pump(const Duration(milliseconds: 200));
        tester.view.viewInsets = FakeViewPadding.zero;
        await settle(tester);
        expect(
          find.descendant(
            of: find.byKey(const Key('app-shell-top-bar')),
            matching: segment(AppRoutes.reports),
          ),
          findsNothing,
        );
        expect(row().pixels, put);
        await press.up();
        await settle(tester);
        expect(find.byType(ReportsScreen), findsOneWidget);
      });
    },
  );

  testWidgets(
    'a hand-scrolled switcher stays put when the owner count changes',
    (tester) async {
      await withApp(tester, const Size(390, 844), () async {
        goTo(tester, AppRoutes.cashDrawer);
        await settle(tester);
        final row = tester
            .state<ScrollableState>(
              find
                  .ancestor(
                    of: segment(AppRoutes.cashDrawer),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        await tester.drag(segment(AppRoutes.cashDrawer), const Offset(-150, 0));
        await settle(tester);
        final put = row.pixels;
        expect(put, greaterThan(50));
        facade.emitNeedsOwner([refused('op_1')]);
        await settle(tester);
        expect(row.pixels, put);

        // The next screen brings its own button into view again.
        goTo(tester, AppRoutes.ownerReview);
        await settle(tester);
        expect(
          tester.getRect(segment(AppRoutes.ownerReview)).right,
          lessThanOrEqualTo(390),
        );
      });
    },
  );

  testWidgets('phone: the drawer has the same places, and an off-screen '
      'button scrolls into view', (tester) async {
    await withApp(tester, const Size(390, 844), () async {
      await tapAndSettle(tester, find.byIcon(Icons.menu));
      final tiles = find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(ListTile),
      );
      expect(tiles, findsNWidgets(6));
      for (var i = 0; i < 6; i++) {
        expect(tester.getSize(tiles.at(i)).height, greaterThanOrEqualTo(48));
      }
      await tapAndSettle(
        tester,
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text('ร้านวันนี้'),
        ),
      );
      expect(find.byType(CashDrawerScreen), findsOneWidget);

      // From a button beside it, and straight from another place (the banner).
      for (final from in [AppRoutes.cashDrawer, AppRoutes.checkout]) {
        goTo(tester, from);
        await settle(tester);
        goTo(tester, AppRoutes.ownerReview);
        await settle(tester);
        final button = tester.getRect(segment(AppRoutes.ownerReview));
        expect(button.right, lessThanOrEqualTo(390), reason: from);
      }
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('ช่าง opens on who owes, largest balance on top; a search looks '
      'through everyone', (tester) async {
    await withApp(
      tester,
      _landscape,
      seed: () async {
        final rows = await db.select(db.mechanics).get();
        for (final (i, balance) in [(0, 0.0), (1, 100.0), (2, 900.0)]) {
          await (db.update(db.mechanics)..where((t) => t.id.equals(rows[i].id)))
              .write(MechanicsCompanion(creditBalance: Value(balance)));
        }
      },
      () async {
        final rows = await db.select(db.mechanics).get();
        await tapAndSettle(tester, menuItem('ลูกค้า·ช่าง'));
        Finder row(int i) => find.textContaining(rows[i].code);
        double y(int i) => tester.getTopLeft(row(i).first).dy;
        expect(find.byType(MechanicsScreen), findsOneWidget);
        expect(y(2), lessThan(y(1)));
        expect(row(0), findsNothing, reason: 'owes nothing');

        final search = find.descendant(
          of: find.byType(MechanicsScreen),
          matching: find.byType(TextField),
        );
        await tapAndSettle(tester, find.text('มียอดค้าง 2'));
        await tester.enterText(search, rows[0].code);
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: find.byType(DataTable), matching: row(0)),
          findsOneWidget,
        );
        await tester.enterText(search, '');
        await tester.pumpAndSettle();

        await tapAndSettle(tester, find.text('ทั้งหมด ${rows.length}'));
        expect(y(1), lessThan(y(0)));
      },
    );
  });
}
