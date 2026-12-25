// UX plan 2026-12-25, stage A, sell screen: item 1 (short cash leads to the
// cash box, the pay button names the method), item 3 (no open shift is said up
// front, by each build's own rule), item 12 (a parked bill is not an error).

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/theme/app_colors.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';

import 'support/checkout_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
  });

  const landscape = Size(1210, 834);
  final banner = find.byKey(const Key('no-shift-banner'));

  Future<void> settle(WidgetTester tester) =>
      tester.pumpAndSettle(const Duration(milliseconds: 100));

  Future<void> run(
    WidgetTester tester,
    Future<void> Function(AppDatabase db, CartCubit cart, List<ProductRow> p)
    body, {
    Size size = landscape,
    bool api = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final cart = CartCubit();
    final pq = PendingQuoteCubit();
    addTearDown(cart.close);
    addTearDown(pq.close);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: CheckoutScreen()),
        ),
        GoRoute(
          path: '/cash-drawer',
          builder: (_, _) => const Scaffold(body: Text('DRAWER PAGE')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.runAsync(() async {
      final products = await ProductsRepository(db).getAll();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db),
            if (api)
              RepositoryProvider<SalesRepository>.value(
                value: ApiSalesRepository(
                  api: ApiClient(
                    baseUrl: 'http://example.com',
                    httpClient: MockClient((_) async => http.Response('', 500)),
                  ),
                  db: db,
                  drift: SalesRepository(db),
                ),
              ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PendingQuoteCubit>.value(value: pq),
              BlocProvider<CartCubit>.value(value: cart),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await settle(tester);
      await body(db, cart, products);
    });
  }

  for (final size in const [landscape, Size(834, 1210)]) {
    testWidgets('${size.width.toInt()} px, 3 lines, cash short: said on the '
        'confirm button, which does nothing, and the change stays in view', (
      tester,
    ) async {
      await run(tester, size: size, (db, cart, products) async {
        await openBillTab(tester);
        products.where((p) => p.stock > 0).take(3).forEach(cart.add);
        await settle(tester);

        await openPayment(tester);
        final confirmTop = tester.getRect(paymentConfirm).top;
        Finder onConfirm(String text) => find.descendant(
          of: paymentConfirm,
          matching: find.textContaining(text),
        );
        expect(onConfirm('ยังขาด ${baht(cart.subtotal)}'), findsOneWidget);
        await tester.tap(paymentConfirm);
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        // Nothing was rung by the refused press.
        expect(await SalesRepository(db).getSales(), isEmpty);

        final received = tester.getRect(
          find.byKey(const ValueKey('cash-received')),
        );
        expect(received.top, greaterThan(0));
        expect(received.bottom, lessThan(confirmTop));

        await tapCash(tester, '100000');
        expect(onConfirm('ยังขาด'), findsNothing);
        final change = find.byKey(const ValueKey('cash-change'));
        expect(tester.getRect(change).bottom, lessThanOrEqualTo(confirmTop));
      });
    });
  }

  testWidgets('the confirm button names the chosen method', (tester) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.firstWhere((p) => p.stock > 0));
      await settle(tester);
      final total = baht(cart.subtotal);
      expect(find.text('ชำระเงิน  $total'), findsOneWidget);
      await openPayment(tester);
      await tester.tap(find.byKey(const ValueKey('cash-exact')));
      await settle(tester);
      expect(find.text('รับเงินสด $total'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pay-method-qr')));
      await settle(tester);
      expect(find.text('ได้รับเงินโอนแล้ว $total'), findsOneWidget);
    });
  });

  testWidgets('API build: no open shift is said up front, with a way to the '
      'drawer; the banner follows the shift', (tester) async {
    await run(tester, api: true, (db, cart, products) async {
      Future<void> refresh() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await settle(tester);
      }

      await refresh();
      expect(banner, findsOneWidget);
      expect(find.text('กรุณาเปิดกะก่อนขาย'), findsOneWidget);

      final shifts = ShiftsRepository(db);
      await shifts.openShift(500);
      await refresh();
      expect(banner, findsNothing);

      await shifts.closeShift(500);
      await refresh();
      expect(banner, findsOneWidget);

      await tester.tap(find.text('ไปหน้าลิ้นชัก'));
      await settle(tester);
      expect(find.text('DRAWER PAGE'), findsOneWidget);
    });
  });

  testWidgets('Drift build sells without a shift, so it shows no banner', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      expect(await ShiftsRepository(db).getCashDrawer(), isNull);
      expect(banner, findsNothing);
    });
  });

  for (final api in [false, true]) {
    testWidgets('${api ? 'API' : 'Drift'} build: the sell screen comes back '
        'after its products reload', (tester) async {
      await run(tester, api: api, (db, cart, products) async {
        final p = products.firstWhere((p) => p.stock > 0);
        cart.add(p);
        await settle(tester);
        if (api) await ShiftsRepository(db).openShift(500);
        await openPayment(tester);
        await tapCash(tester, '100000');
        // Drift: the bill is saved. API: this mock server refuses it. Both
        // reload the products.
        await confirmPayment(tester);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await settle(tester);
        await tester.tap(find.text(api ? 'ตกลง' : 'ปิด'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        // A refused bill stays in the payment step, ready to send again.
        expect(find.byType(PaymentStep), api ? findsOneWidget : findsNothing);
        if (api) {
          await tester.tap(find.byKey(const Key('payment-back')));
          await settle(tester);
        }
        expect(find.byKey(Key('pos-card-image-${p.id}')), findsOneWidget);
      });
    });
  }

  testWidgets('a parked bill is a neutral notice, not a red warning', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.firstWhere((p) => p.stock > 0));
      await settle(tester);
      await tester.tap(find.text('พักบิล'));
      await settle(tester);
      expect(
        find.text('⏸ พักบิลแล้ว — กดที่แถบด้านบนเพื่อเรียกคืน'),
        findsOneWidget,
      );
      final box = tester.widget<Container>(
        find.byKey(const Key('checkout-warning')),
      );
      final border = (box.decoration! as BoxDecoration).border! as Border;
      expect(border.top.color, isNot(AppColors.error));
    });
  });
}
