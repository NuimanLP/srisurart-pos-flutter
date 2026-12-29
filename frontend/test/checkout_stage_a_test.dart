// UX plan 2026-12-25, stage A, sell screen: item 1 (short cash leads to the
// cash box, the pay button names the method), item 3 (no open shift is said up
// front, by each build's own rule), item 12 (a parked bill is not an error).

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:srisurart_pos/data/repositories/customers_repository.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/parked_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/quotes_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/page_controls.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';

import 'support/checkout_actions.dart';
import 'support/key_typing.dart';
import 'support/real_fonts.dart';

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
    Future<void> Function(AppDatabase db)? setup,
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
          builder: (context, _) => Scaffold(
            body: TextButton(
              onPressed: () => context.go('/'),
              child: const Text('DRAWER PAGE'),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.runAsync(() async {
      if (setup != null) await setup(db);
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

        await tapCash(tester, '1000');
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
      expect(find.text('ชำระเงิน $total'), findsOneWidget);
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
        await tapCash(tester, '1000');
        // Drift: the bill is saved. API: this mock server answers 500, which
        // does not say whether it was. Both reload the products.
        await confirmPayment(tester);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await settle(tester);
        await tester.tap(find.text(api ? 'ไว้ทีหลัง' : 'บิลต่อไป'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        // Put off, the unclear bill waits behind its banner, not in the cart.
        expect(find.byType(PaymentStep), findsNothing);
        expect(
          find.byKey(const Key('unclear-sale-banner')),
          api ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(Key('pos-card-${p.id}')), findsOneWidget);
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
        find.text('พักบิลแล้ว — กด "บิลที่พัก" เพื่อเรียกคืน'),
        findsOneWidget,
      );
      final box = tester.widget<Container>(
        find.byKey(const Key('checkout-warning')),
      );
      final border = (box.decoration! as BoxDecoration).border! as Border;
      expect(border.top.color, isNot(AppColors.error));
    });
  });

  String cash(WidgetTester tester) =>
      tester.widget<PaymentStep>(find.byType(PaymentStep)).cashText;

  // ── A scan while the cash is being entered ──
  for (final (name, code) in [
    ('digits only', '8851234567890'),
    ('letters and a dash', '04465-0K240'),
  ]) {
    for (final typed in ['', '60']) {
      testWidgets('scan at the cash amount ($name, "$typed" already typed): '
          'the item is added and the cash is unchanged', (tester) async {
        await run(
          tester,
          setup: (db) async {
            final other = (await ProductsRepository(db).getAll())[3];
            await (db.update(db.products)..where((t) => t.id.equals(other.id)))
                .write(ProductsCompanion(partNo: Value(code)));
          },
          (db, cart, products) async {
            cart.add(products.first);
            await settle(tester);
            await openPayment(tester);
            await typeKeys(tester, typed);
            await keyPause(tester, 1000); // reaching for the scanner
            await typeKeys(tester, '$code\n', gap: scannerGap);
            await settle(tester);

            expect(cart.state.map((l) => l.productId), [
              products.first.id,
              products.firstWhere((p) => p.partNo == code).id,
            ]);
            expect(cash(tester), typed);
            expect(find.byType(AlertDialog), findsNothing);
          },
        );
      });
    }
  }

  testWidgets('an amount typed by hand, then Enter, stays the cash', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await openPayment(tester);
      await typeKeys(tester, '1000\n', gap: 90);
      await settle(tester);
      expect(cash(tester), '1000');
      expect(cart.state.single.qty, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await SalesRepository(db).getSales(), isEmpty);
    });
  });

  testWidgets('an implausible cash amount asks before the sale is saved', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await openPayment(tester);
      await tapCash(tester, '90915');
      await confirmPayment(tester);
      expect(find.text('ตรวจจำนวนเงินที่รับ'), findsOneWidget);
      // A scanner's Enter must not confirm it.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await SalesRepository(db).getSales(), isEmpty);
      expect(cash(tester), '90915');

      await confirmPayment(tester);
      await tester.tap(find.text('ยืนยัน'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await settle(tester);
      expect(await SalesRepository(db).getSales(), hasLength(1));
    });
  });

  // ── A warning after a notice is a warning ──
  bool warningIsRed(WidgetTester tester) {
    final box = tester.widget<Container>(
      find.byKey(const Key('checkout-warning')),
    );
    final border = (box.decoration! as BoxDecoration).border! as Border;
    return border.top.color == AppColors.error;
  }

  Future<void> sellOut(AppDatabase db, String id) =>
      (db.update(db.products)..where((t) => t.id.equals(id))).write(
        const ProductsCompanion(stock: Value(0)),
      );

  testWidgets('park, the item sells out, resume: the warning is red', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      final p = products.first;
      cart.add(p);
      await settle(tester);
      await tester.tap(find.text('พักบิล'));
      await settle(tester);
      expect(warningIsRed(tester), isFalse);
      await sellOut(db, p.id);
      await tester.tap(find.widgetWithText(ListTile, p.nameTH).last);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await settle(tester);
      expect(find.textContaining('หมดสต็อก'), findsOneWidget);
      expect(warningIsRed(tester), isTrue);
    });
  });

  testWidgets('a quote whose item sold out, loaded after a park: the warning '
      'is red', (tester) async {
    await run(tester, (db, cart, products) async {
      final p = products.first;
      cart.add(p);
      await settle(tester);
      await tester.tap(find.text('พักบิล'));
      await settle(tester);
      await sellOut(db, p.id);
      final quotes = QuotesRepository(db);
      await quotes.saveQuote(
        QuoteInput(
          subtotal: p.price,
          total: p.price,
          items: [
            QuoteLineInput(
              productId: p.id,
              name: p.name,
              qty: 1,
              price: p.price,
            ),
          ],
        ),
      );
      final ctx = tester.element(find.byType(CheckoutScreen));
      ctx.read<PendingQuoteCubit>().set((await quotes.getQuotes()).first);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await settle(tester);
      expect(find.textContaining('หมดสต็อก'), findsOneWidget);
      expect(warningIsRed(tester), isTrue);
    });
  });

  // ── To the drawer and back in the middle of a bill ──
  Future<void> toDrawer(WidgetTester tester) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await settle(tester);
    await tester.tap(find.text('ไปหน้าลิ้นชัก'));
    await settle(tester);
    expect(find.byType(CheckoutScreen), findsNothing);
  }

  testWidgets('to the drawer and back keeps customer, mechanic, discount, '
      'method and cash', (tester) async {
    await run(tester, api: true, (db, cart, products) async {
      final customer = (await CustomersRepository(db).getCustomers()).first;
      final mechanic = (await MechanicsRepository(db).getMechanics()).first;
      cart.add(products.first);
      await settle(tester);
      await tester.tap(find.byKey(const Key('pick-customer')));
      await settle(tester);
      await tester.tap(find.widgetWithText(ListTile, customer.nameTH).first);
      await settle(tester);
      await pickBillMechanic(tester, mechanic.nameTH!);
      await openBillDiscount(tester);
      await tester.tap(find.text('%'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '0'), '10');
      await settle(tester);
      final total = tester
          .widget<Text>(find.byKey(const Key('checkout-grand-total')))
          .data;
      expect(total, baht(round2(cart.subtotal * 0.9)));
      await openPayment(tester);
      await tapCash(tester, '500');
      await tester.tap(find.byKey(const ValueKey('pay-method-qr')));
      await settle(tester);

      await toDrawer(tester);
      await tester.tap(find.text('DRAWER PAGE'));
      await settle(tester);

      expect(
        tester.widget<Text>(find.byKey(const Key('checkout-grand-total'))).data,
        total,
      );
      expect(find.textContaining(customer.nameTH), findsWidgets);
      expect(find.textContaining(mechanic.nameTH!), findsWidgets);
      await openPayment(tester);
      final step = tester.widget<PaymentStep>(find.byType(PaymentStep));
      expect(step.method, PaymentMethod.qr);
      expect(step.cashText, '500');
    });
  });

  testWidgets('a cleared cart (sign-out) takes the kept bill details with it', (
    tester,
  ) async {
    await run(tester, api: true, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await openPayment(tester);
      await tapCash(tester, '500');
      await toDrawer(tester);
      cart.clear();
      await tester.tap(find.text('DRAWER PAGE'));
      await settle(tester);
      cart.add(products.first);
      await settle(tester);
      await openPayment(tester);
      expect(cash(tester), isEmpty);
    });
  });

  // ── The opened stock list on the real screen ──
  for (final size in const [Size(390, 700), Size(390, 844), landscape]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()}: 40 sold-out '
        'items, list opened then collapsed, nothing overflows', (tester) async {
      lowStockShownThisSession = false;
      addTearDown(() => lowStockShownThisSession = true);
      await run(
        tester,
        size: size,
        setup: (db) async {
          final p = (await ProductsRepository(db).getAll()).first;
          for (var i = 0; i < 40; i++) {
            await db
                .into(db.products)
                .insert(p.copyWith(id: 'x$i', partNo: 'X-$i', stock: 0));
          }
        },
        (db, cart, products) async {
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('ดูรายการ'));
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('ไปหน้าสั่งซื้อ'), findsOneWidget);
          await tester.tap(find.widgetWithText(TextButton, 'ปิด').last);
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('ดูรายการ'), findsOneWidget);
          expect(lowStockShownThisSession, isFalse);
        },
      );
    });
  }

  // Owner 2026-12-29: a parked bill is a customer's goods.
  for (final size in const [landscape, Size(390, 844)]) {
    testWidgets('${size.width.toInt()} px: the number of parked bills is in '
        'sight with goods on the bill, and a tap lists them', (tester) async {
      await run(
        tester,
        size: size,
        setup: (db) async {
          await ParkedRepository(db).parkSale(const ParkedInput(items: []));
          await ParkedRepository(db).parkSale(const ParkedInput(items: []));
        },
        (db, cart, products) async {
          cart.add(products.firstWhere((p) => p.stock > 0));
          await settle(tester);
          if (size.width < 600) {
            expect(find.textContaining('พัก 2').hitTestable(), findsOneWidget);
          }
          await openBillTab(tester);
          expect(find.text('บิลที่พัก (2)').hitTestable(), findsOneWidget);
          await tester.tap(find.byKey(const Key('parked-open')));
          await settle(tester);
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    });

    testWidgets('${size.width.toInt()} px: ค้นหารุ่น stays in sight beside 12 '
        'categories, the last of which can be scrolled to', (tester) async {
      await tester.runAsync(loadRealFonts);
      await run(
        tester,
        size: size,
        setup: (db) => db.batch(
          (b) => b.insertAll(db.categories, [
            for (var i = 1; i <= 12; i++)
              CategoriesCompanion.insert(name: 'หมวด $i', position: 100 + i),
          ]),
        ),
        (db, cart, products) async {
          final vehicles = find.byKey(const Key('checkout-vehicle-search'));
          expect(vehicles.hitTestable(), findsOneWidget);
          final last = find.widgetWithText(PageChip, 'หมวด 12');
          await tester.ensureVisible(last);
          await settle(tester);
          expect(last.hitTestable(), findsOneWidget);
          expect(vehicles.hitTestable(), findsOneWidget);
        },
      );
    });
  }
}
