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
    testWidgets(
      '${size.width.toInt()} px, 3 lines, cash short: the cash box is '
      'brought on screen and focused, and the change stays in view',
      (tester) async {
        await run(tester, size: size, (db, cart, products) async {
          if (size.width < 1000 && find.text('ตะกร้า').evaluate().isNotEmpty) {
            await tester.tap(find.text('ตะกร้า'));
            await settle(tester);
          }
          products.where((p) => p.stock > 0).take(3).forEach(cart.add);
          await settle(tester);

          final pay = find.textContaining('ชำระเงิน  ฿');
          await tester.tap(pay);
          await settle(tester);

          final field = find.widgetWithText(TextField, 'รับเงิน ฿…');
          final paneBottom = tester
              .getRect(find.widgetWithText(OutlinedButton, 'พักบิล'))
              .top;
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.text('รับเงินไม่ครบ'), findsOneWidget);
          expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
          expect(tester.getRect(field).top, greaterThan(0));
          expect(tester.getRect(field).bottom, lessThan(paneBottom));

          await tester.enterText(field, '1000');
          await settle(tester);
          expect(find.text('รับเงินไม่ครบ'), findsNothing);
          final change = find.byKey(const Key('cash-change'));
          expect(tester.getRect(change).bottom, lessThanOrEqualTo(paneBottom));
          // Nothing was rung by the refused press.
          expect(await SalesRepository(db).getSales(), isEmpty);
        });
      },
    );
  }

  testWidgets('the pay button names the chosen method', (tester) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.firstWhere((p) => p.stock > 0));
      await settle(tester);
      final total = baht(cart.subtotal);
      expect(find.text('ชำระเงิน  $total · เงินสด'), findsOneWidget);
      await tester.ensureVisible(find.text('โอน/QR'));
      await settle(tester);
      await tester.tap(find.text('โอน/QR'));
      await settle(tester);
      expect(find.text('ชำระเงิน  $total · โอน/QR'), findsOneWidget);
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
        await tester.enterText(
          find.widgetWithText(TextField, 'รับเงิน ฿…'),
          '1000',
        );
        await settle(tester);
        // Drift: the bill is saved. API: this mock server refuses it. Both
        // reload the products, which takes the whole body down and back.
        await tester.tap(find.textContaining('ชำระเงิน  ฿'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await settle(tester);
        await tester.tap(find.text(api ? 'ตกลง' : 'ปิด'));
        await settle(tester);
        expect(tester.takeException(), isNull);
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

  // ── A scan while the cash box is focused ──
  final cashBox = find.widgetWithText(TextField, 'รับเงิน ฿…');
  TextField cashField(WidgetTester tester) => tester.widget<TextField>(cashBox);

  /// Types [text] and Enter as the platform delivers them: the key event (with
  /// a real timestamp, which `sendKeyEvent` does not give) up the focus tree,
  /// then the character, or the field's Enter action, into the text box.
  var clock = 0;
  Future<void> keys(
    WidgetTester tester,
    String text,
    int gap, {
    bool intoField = true,
  }) async {
    bool handled(LogicalKeyboardKey key, String? char) {
      clock += gap;
      final event = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyA,
        logicalKey: key,
        character: char,
        timeStamp: Duration(milliseconds: clock),
      );
      final focus = FocusManager.instance.primaryFocus!;
      return [
        focus,
        ...focus.ancestors,
      ].any((n) => n.onKeyEvent?.call(n, event) == KeyEventResult.handled);
    }

    clock += 1000; // reaching for the scanner / the keyboard
    for (final c in text.split('')) {
      if (handled(LogicalKeyboardKey(c.codeUnitAt(0)), c)) continue;
      if (!intoField) continue;
      final v = FocusManager.instance.primaryFocus!.context!
          .findAncestorStateOfType<EditableTextState>()!
          .textEditingValue
          .text;
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: '$v$c',
          selection: TextSelection.collapsed(offset: v.length + 1),
        ),
      );
      await tester.pump();
    }
    if (!handled(LogicalKeyboardKey.enter, null) && intoField) {
      await tester.testTextInput.receiveAction(TextInputAction.done);
    }
    await settle(tester);
  }

  for (final (name, code) in [
    ('digits only', '8851234567890'),
    ('letters and a dash', '04465-0K240'),
  ]) {
    for (final typed in ['', '60']) {
      testWidgets('scan in the cash box ($name, "$typed" already typed): the '
          'item is added and the cash is unchanged', (tester) async {
        await run(tester, (db, cart, products) async {
          final other = products[3];
          await (db.update(db.products)..where((t) => t.id.equals(other.id)))
              .write(ProductsCompanion(partNo: Value(code)));
          // Remount so the screen reads the new part number.
          final ctx = tester.element(find.byType(CheckoutScreen));
          GoRouter.of(ctx).go('/cash-drawer');
          await settle(tester);
          await tester.tap(find.text('DRAWER PAGE'));
          await settle(tester);

          cart.add(products.first);
          await settle(tester);
          await tester.tap(find.textContaining('ชำระเงิน  ฿'));
          await settle(tester);
          expect(cashField(tester).focusNode!.hasFocus, isTrue);
          if (typed.isNotEmpty) {
            await tester.enterText(cashBox, typed);
            await settle(tester);
          }

          await keys(tester, code, 10);

          expect(cart.state.map((l) => l.productId), [
            products.first.id,
            other.id,
          ]);
          expect(cashField(tester).controller!.text, typed);
          expect(find.byType(AlertDialog), findsNothing);
        });
      });
    }
  }

  testWidgets('an amount typed by hand, then Enter, stays the cash', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await tester.tap(find.textContaining('ชำระเงิน  ฿'));
      await settle(tester);
      await keys(tester, '1000', 90);
      expect(cashField(tester).controller!.text, '1000');
      expect(cart.state.single.qty, 1);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  testWidgets('an implausible cash amount asks before the sale is saved', (
    tester,
  ) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await tester.enterText(cashBox, '8851234567890');
      await settle(tester);
      final pay = find.textContaining('ชำระเงิน  ฿');
      await tester.tap(pay);
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      // A scanner's Enter must not confirm it.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await SalesRepository(db).getSales(), isEmpty);

      await tester.enterText(find.byType(EditableText).last, '5000');
      await settle(tester);
      await tester.tap(pay);
      await settle(tester);
      await tester.tap(find.text('ยืนยัน'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await settle(tester);
      expect(await SalesRepository(db).getSales(), hasLength(1));
    });
  });

  testWidgets('a scan while the cash question is open cancels it and adds the '
      'item', (tester) async {
    await run(tester, (db, cart, products) async {
      final other = products[3];
      cart.add(products.first);
      await settle(tester);
      await tester.enterText(cashBox, '5000');
      await settle(tester);
      await tester.tap(find.textContaining('ชำระเงิน  ฿'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await keys(tester, other.partNo, 10, intoField: false);
      expect(find.byType(AlertDialog), findsNothing);
      expect(cart.state.map((l) => l.productId), [products.first.id, other.id]);
      expect(cashField(tester).controller!.text, '5000');
      expect(await SalesRepository(db).getSales(), isEmpty);
    });
  });

  // ── Two presses before the screen redraws: one question, one sale ──
  Future<void> pressF9Twice(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await settle(tester);
  }

  Future<void> oneQuestionOneSale(
    WidgetTester tester,
    AppDatabase db, {
    required String no,
  }) async {
    final sales = SalesRepository(db);
    await pressF9Twice(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text(no));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(await sales.getSales(), isEmpty);

    // Cancelled: paying again works, and still saves the bill once.
    await pressF9Twice(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('ยืนยัน'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await settle(tester);
    expect(find.text('ยืนยัน'), findsNothing);
    expect(await sales.getSales(), hasLength(1));
  }

  testWidgets('F9 twice in one frame, cash question', (tester) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await tester.enterText(cashBox, '5000');
      await settle(tester);
      await oneQuestionOneSale(tester, db, no: 'แก้ไข');
    });
  });

  testWidgets('F9 twice in one frame, credit-limit question', (tester) async {
    await run(
      tester,
      setup: (db) => db
          .update(db.mechanics)
          .write(const MechanicsCompanion(creditLimit: Value(1))),
      (db, cart, products) async {
        final mechanic = (await MechanicsRepository(db).getMechanics()).first;
        cart.add(products.first);
        await settle(tester);
        await tester.enterText(
          find.widgetWithText(TextField, 'ค้นหาช่าง / ชื่อเล่น / เบอร์…'),
          mechanic.nameTH!,
        );
        await settle(tester);
        await tester.tap(find.text(mechanic.nameTH!).last);
        await settle(tester);
        final credit = find.text('เครดิตช่าง ⚠', skipOffstage: false);
        await tester.ensureVisible(credit);
        await settle(tester);
        await tester.tap(credit);
        await settle(tester);
        await oneQuestionOneSale(tester, db, no: 'ยกเลิก');
      },
    );
  });

  // Every early return must free the pay button again.
  testWidgets('after a short-cash refusal, paying works', (tester) async {
    await run(tester, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await pressF9Twice(tester);
      expect(await SalesRepository(db).getSales(), isEmpty);
      await tester.enterText(cashBox, '100');
      await settle(tester);
      await pressF9Twice(tester);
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

  Future<void> sellOut(WidgetTester tester, AppDatabase db, String id) =>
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
      await sellOut(tester, db, p.id);
      await tester.tap(find.textContaining('Oil Filter').last);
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
      await sellOut(tester, db, p.id);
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
      await tester.enterText(
        find.widgetWithText(TextField, 'ค้นหาลูกค้า / เบอร์โทร…'),
        customer.nameTH,
      );
      await settle(tester);
      await tester.tap(find.text(customer.nameTH).last);
      await settle(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'ค้นหาช่าง / ชื่อเล่น / เบอร์…'),
        mechanic.nameTH!,
      );
      await settle(tester);
      await tester.tap(find.text(mechanic.nameTH!).last);
      await settle(tester);
      await tester.ensureVisible(find.text('%'));
      await settle(tester);
      await tester.tap(find.text('%'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '0'), '10');
      await tester.enterText(cashBox, '500');
      await settle(tester);
      await tester.ensureVisible(find.text('โอน/QR'));
      await settle(tester);
      await tester.tap(find.text('โอน/QR'));
      await settle(tester);
      final payLabel = tester
          .widget<Text>(find.textContaining('ชำระเงิน  ฿'))
          .data;

      await toDrawer(tester);
      await tester.tap(find.text('DRAWER PAGE'));
      await settle(tester);

      expect(find.text(payLabel!), findsOneWidget); // discounted total, method
      expect(payLabel, contains('โอน/QR'));
      expect(find.textContaining(customer.nameTH), findsWidgets);
      expect(find.textContaining(mechanic.nameTH!), findsWidgets);
      await tester.ensureVisible(find.text('เงินสด', skipOffstage: false));
      await settle(tester);
      await tester.tap(find.text('เงินสด'));
      await settle(tester);
      expect(
        find.byWidgetPredicate(
          (w) => w is TextField && w.controller?.text == '500',
        ),
        findsOneWidget,
      );
    });
  });

  testWidgets('a cleared cart (sign-out) or a new quote takes the kept bill '
      'details with it', (tester) async {
    await run(tester, api: true, (db, cart, products) async {
      cart.add(products.first);
      await settle(tester);
      await tester.enterText(cashBox, '500');
      await settle(tester);
      await toDrawer(tester);
      cart.clear();
      await tester.tap(find.text('DRAWER PAGE'));
      await settle(tester);
      expect(cashField(tester).controller!.text, isEmpty);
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
          expect(find.text('🛒 ไปหน้าสั่งซื้อ'), findsOneWidget);
          await tester.tap(find.text('ย่อ'));
          await settle(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('ดูรายการ'), findsOneWidget);
          expect(lowStockShownThisSession, isFalse);
        },
      );
    });
  }
}
