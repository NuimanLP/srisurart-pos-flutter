// The two-step checkout (UX stage C): the bill beside the products, then the
// payment step over the products. What is new here: total and pay button always
// on screen, going back keeps everything, one box searches and scans, and a
// scan is never lost or counted as money.

import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'support/checkout_actions.dart';
import 'support/key_typing.dart';

/// Saves for real, once [gate] opens; [failure] refuses instead.
class _GatedSales extends SalesRepository {
  _GatedSales(super.db);

  Completer<void>? gate;
  Object? failure;
  final inputs = <SaleInput>[];

  @override
  Future<SaleRow> saveSale(SaleInput input) async {
    inputs.add(input);
    await gate?.future;
    if (failure != null) throw failure!;
    return super.saveSale(input);
  }
}

typedef _Env = ({
  AppDatabase db,
  CartCubit cart,
  List<ProductRow> products,
  _GatedSales sales,
});

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
  });

  // What the app shell leaves the screen on an iPad (rail 86, top bar 68).
  const landscape = Size(1124, 766), portrait = Size(748, 1142);

  Future<void> settle(WidgetTester tester) =>
      tester.pumpAndSettle(const Duration(milliseconds: 100));

  Future<void> run(
    WidgetTester tester,
    Future<void> Function(_Env env) body, {
    Size size = landscape,
    Future<void> Function(AppDatabase db)? setup,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final sales = _GatedSales(db);
    final cart = CartCubit();
    final pq = PendingQuoteCubit();
    addTearDown(cart.close);
    addTearDown(pq.close);
    await tester.runAsync(() async {
      await setup?.call(db);
      final products = await ProductsRepository(db).getAll();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db),
            RepositoryProvider<SalesRepository>.value(value: sales),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PendingQuoteCubit>.value(value: pq),
              BlocProvider<CartCubit>.value(value: cart),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: const Scaffold(body: CheckoutScreen()),
            ),
          ),
        ),
      );
      await settle(tester);
      await body((db: db, cart: cart, products: products, sales: sales));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  }

  Future<void> scan(WidgetTester tester, String code) async {
    await typeKeys(tester, '$code\n', gap: scannerGap);
    await settle(tester);
  }

  /// Pumps until the database has answered and [finder] is there.
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await settle(tester);
    }
    expect(finder, findsOneWidget);
  }

  List<ProductRow> inStock(_Env e) =>
      e.products.where((p) => p.stock > 2).toList();

  List<(String, int)> bill(_Env e) => [
    for (final l in e.cart.state) (l.productId, l.qty),
  ];

  PaymentStep step(WidgetTester tester) =>
      tester.widget<PaymentStep>(find.byType(PaymentStep));

  final searchText = find.descendant(
    of: checkoutSearch,
    matching: find.byType(EditableText),
  );
  String typed(WidgetTester tester) =>
      tester.widget<EditableText>(searchText).controller.text;

  // ── 1. Total and pay button always on screen ──

  for (final size in const [landscape, portrait, Size(390, 700)]) {
    for (final n in const [1, 5, 20]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}, $n lines: '
          'the total and the button that moves on are on screen', (
        tester,
      ) async {
        await run(tester, size: size, (e) async {
          await openBillTab(tester);
          e.cart.setLines([
            for (var i = 0; i < n; i++)
              CartLine(
                productId: 'x$i',
                partNo: 'PN-$i',
                name: 'Brake pad $i',
                nameTH: 'ผ้าเบรกหน้า รุ่นที่ $i',
                price: 100,
                originalPrice: 100,
                cost: 50,
                qty: 1,
              ),
          ]);
          await settle(tester);

          void onScreen(Finder f) {
            expect(f.hitTestable(), findsOneWidget);
            final r = tester.getRect(f);
            expect(r.top, greaterThanOrEqualTo(0));
            expect(r.bottom, lessThanOrEqualTo(size.height));
            expect(r.right, lessThanOrEqualTo(size.width));
          }

          final total = find.byKey(const Key('checkout-grand-total'));
          onScreen(total);
          onScreen(checkoutPay);
          expect(tester.widget<Text>(total).data, baht(100 * n));

          await openPayment(tester);
          onScreen(paymentConfirm);
          onScreen(find.byKey(const Key('payment-total')));
          if (size.width > 700) {
            // The bill stays beside the payment step, read-only.
            onScreen(total);
            expect(find.byKey(const Key('cart-qty-x0')), findsNothing);
          }
        });
      });
    }
  }

  // ── 2. Paying is a second step ──

  testWidgets('back from the payment step keeps the bill, the search and '
      'what was entered', (tester) async {
    await run(tester, (e) async {
      final p = inStock(e).first;
      e.cart.add(p);
      e.cart.add(p);
      await settle(tester);
      await tester.enterText(checkoutSearch, p.partNo);
      await openBillDiscount(tester);
      await tester.enterText(find.widgetWithText(TextField, '0'), '5');
      await settle(tester);
      final total = baht(p.price * 2 - 5);

      await openPayment(tester);
      await tapCash(tester, '500');
      await tester.tap(find.byKey(const Key('payment-back')));
      await settle(tester);

      expect(find.byType(PaymentStep), findsNothing);
      expect(bill(e), [(p.id, 2)]);
      expect(typed(tester), p.partNo);
      expect(find.text('ชำระเงิน $total'), findsOneWidget);
      expect(e.sales.inputs, isEmpty);

      await openPayment(tester);
      expect(step(tester).cashText, '500');
      expect(step(tester).method, PaymentMethod.cash);
    });
  });

  testWidgets('a cash sale: change on the receipt, the bill cleared, stock '
      'reduced', (tester) async {
    await run(tester, (e) async {
      final p = inStock(e).first;
      e.cart.add(p);
      await settle(tester);
      await openPayment(tester);
      await tapCash(tester, '${p.price.ceil() + 7}');
      await confirmPayment(tester);
      await waitFor(tester, find.byType(ReceiptView));

      final receipt = tester.widget<ReceiptView>(find.byType(ReceiptView)).data;
      expect(receipt.cashReceived, p.price.ceil() + 7);
      expect(receipt.change, round2(p.price.ceil() + 7 - p.price));
      expect(e.cart.state, isEmpty);
      await tester.tap(find.text('บิลต่อไป'));
      await settle(tester);
      expect(find.byType(PaymentStep), findsNothing);
      final after = await ProductsRepository(e.db).getAll();
      expect(after.firstWhere((x) => x.id == p.id).stock, p.stock - 1);
    });
  });

  testWidgets('exact cash pays a total such as 0.1 + 0.2', (tester) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      CartLine line(ProductRow p, double price) => CartLine(
        productId: p.id,
        partNo: p.partNo,
        name: p.name,
        nameTH: p.nameTH,
        price: price,
        originalPrice: price,
        cost: 0,
        qty: 1,
      );
      e.cart.setLines([line(a, 0.1), line(b, 0.2)]);
      await settle(tester);
      expect(e.cart.subtotal, greaterThan(0.3)); // 0.30000000000000004
      await openPayment(tester);
      await tapCash(tester, '0.3');
      await confirmPayment(tester);
      await waitFor(tester, find.byType(ReceiptView));
      expect(e.sales.inputs, hasLength(1));
      expect(
        tester.widget<ReceiptView>(find.byType(ReceiptView)).data.change,
        0,
      );
    });
  });

  testWidgets('leaving the screen while the bill is being saved: the sold '
      'bill does not stay in the cart', (tester) async {
    await run(tester, (e) async {
      e.cart.add(inStock(e).first);
      await settle(tester);
      await openPayment(tester, PaymentMethod.qr);
      e.sales.gate = Completer<void>();
      await tester.tap(paymentConfirm);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      e.sales.gate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await SalesRepository(e.db).getSales(), hasLength(1));
      expect(e.cart.state, isEmpty);
    });
  });

  // ── 3. One box to search and scan ──

  testWidgets('one box finds by Thai name, code, brand and vehicle model', (
    tester,
  ) async {
    late ProductRow first;
    await run(
      tester,
      setup: (db) async {
        first = (await ProductsRepository(db).getAll()).first;
        await (db.update(
          db.products,
        )..where((t) => t.id.equals(first.id))).write(
          const ProductsCompanion(
            nameTH: Value('กรองพิเศษ'),
            brand: Value('Zebrano'),
            compat: Value('Tiger D4D 2005'),
          ),
        );
      },
      (e) async {
        for (final q in [
          'กรองพิเศษ',
          first.partNo.toLowerCase(),
          'zebrano',
          'tiger',
        ]) {
          await tester.enterText(checkoutSearch, q);
          await settle(tester);
          expect(
            find.byKey(Key('pos-card-${first.id}')),
            findsOneWidget,
            reason: q,
          );
          expect(e.cart.state, isEmpty, reason: 'typing adds nothing');
        }
        // Enter on a search that found something keeps it.
        await tester.enterText(checkoutSearch, 'tiger');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle(tester);
        expect(typed(tester), 'tiger');
        expect(find.byType(AlertDialog), findsNothing);
        // Enter on an exact part number adds it.
        await tester.enterText(checkoutSearch, first.partNo.toLowerCase());
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle(tester);
        expect(bill(e), [(first.id, 1)]);
        expect(typed(tester), '');
        // Enter on something unknown says so.
        await tester.enterText(checkoutSearch, 'NOPE-1');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await settle(tester);
        expect(find.textContaining('ไม่พบรหัส: NOPE-1'), findsOneWidget);
      },
    );
  });

  // ── 4. A scan, wherever the focus is ──

  testWidgets('a scan with a search in the box adds the item and leaves the '
      'search as it was', (tester) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      await tester.enterText(checkoutSearch, a.partNo);
      await settle(tester);
      await scan(tester, b.partNo);
      expect(bill(e), [(b.id, 1)]);
      expect(typed(tester), a.partNo);
    });
  });

  testWidgets('a scan with nothing focused, or after a card tap', (
    tester,
  ) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      await tester.tap(find.byKey(Key('pos-card-${a.id}')));
      await settle(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(tester);
      await scan(tester, b.partNo);
      await scan(tester, b.partNo);
      expect(bill(e), [(a.id, 1), (b.id, 2)]);
    });
  });

  testWidgets('a scan right after Enter in an amount: added, the amount kept', (
    tester,
  ) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      // Enter in the discount box closes it: nothing has the focus.
      await openBillDiscount(tester);
      final discount = find.widgetWithText(TextField, '0');
      await tester.enterText(discount, '5');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>(),
        isNull,
      );
      await keyPause(tester, 1000);
      await scan(tester, b.partNo);
      expect(bill(e), [(a.id, 1), (b.id, 1)]);

      await openPayment(tester);
      await typeKeys(tester, '20\n');
      await keyPause(tester, 1000);
      await scan(tester, b.partNo);
      expect(bill(e), [(a.id, 1), (b.id, 2)]);
      expect(step(tester).cashText, '20');
      expect(step(tester).total, a.price + b.price * 2 - 5);
      expect(e.sales.inputs, isEmpty);
    });
  });

  testWidgets('a scan into the discount box is an item, not a discount', (
    tester,
  ) async {
    await run(
      tester,
      setup: (db) async {
        final p = (await ProductsRepository(db).getAll())[1];
        await (db.update(db.products)..where((t) => t.id.equals(p.id))).write(
          const ProductsCompanion(partNo: Value('8850001'), stock: Value(9)),
        );
      },
      (e) async {
        final a = inStock(e).firstWhere((p) => p.partNo != '8850001');
        e.cart.add(a);
        await settle(tester);
        await openBillDiscount(tester);
        final field = find.widgetWithText(TextField, '0');
        await tester.tap(field);
        await tester.enterText(field, '3');
        await settle(tester);
        await scan(tester, '8850001');
        final b = e.products.firstWhere((p) => p.partNo == '8850001');
        expect(bill(e), [(a.id, 1), (b.id, 1)]);
        expect(find.text('ส่วนลด'), findsOneWidget);
        expect(
          find.text('ชำระเงิน ${baht(a.price + b.price - 3)}'),
          findsOneWidget,
        );
      },
    );
  });

  for (final method in PaymentMethod.values) {
    testWidgets('a scan in the payment step (${method.name}): the item is '
        'added, the total follows, no money appears', (tester) async {
      await run(tester, (e) async {
        final [a, b, ...] = inStock(e);
        e.cart.add(a);
        await settle(tester);
        if (method == PaymentMethod.credit) {
          final m = (await e.db.select(e.db.mechanics).get()).first;
          await pickBillMechanic(tester, m.nameTH ?? m.name);
        }
        await openPayment(tester, method);
        final cash = method == PaymentMethod.cash ? '20' : '';
        if (cash.isNotEmpty) await tapCash(tester, cash);

        await scan(tester, b.partNo);
        expect(bill(e), [(a.id, 1), (b.id, 1)]);
        expect(step(tester).cashText, cash);
        expect(step(tester).method, method);
        expect(step(tester).total, a.price + b.price);
        // And the cashier is told that the amount changed.
        expect(
          find.textContaining('ยอดใหม่ ${baht(a.price + b.price)}'),
          findsOneWidget,
        );

        await scan(tester, 'NOPE-99');
        expect(find.textContaining('ไม่พบรหัส: NOPE-99'), findsOneWidget);
        expect(step(tester).cashText, cash);
        expect(e.sales.inputs, isEmpty);
      });
    });
  }

  testWidgets('a scan over a dialog presses none of its buttons and is added '
      'when it closes', (tester) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      // The quantity dialog: a number box that takes Enter for "ok".
      await tester.tap(find.byKey(Key('cart-qty-${a.id}')));
      await settle(tester);
      await scan(tester, b.partNo);
      expect(find.byKey(const Key('cart-qty-input')), findsOneWidget);
      expect(bill(e), [(a.id, 1)]);
      await tester.tap(find.text('ยกเลิก'));
      await settle(tester);
      expect(bill(e), [(a.id, 1), (b.id, 1)]);
    });
  });

  testWidgets('a scan into the customer search is added when it closes', (
    tester,
  ) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      await tester.tap(find.byKey(const Key('pick-customer')));
      await settle(tester);
      final search = find.widgetWithText(TextField, 'ค้นหาลูกค้า / เบอร์โทร…');
      await tester.tap(search);
      await settle(tester);
      await scan(tester, b.partNo);
      expect(search, findsOneWidget);
      final typedIn = find.descendant(
        of: search,
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(typedIn).controller.text, isEmpty);
      await tester.tap(find.byTooltip('ปิด').last);
      await settle(tester);
      expect(bill(e), [(a.id, 1), (b.id, 1)]);
    });
  });

  testWidgets('not listening under another page, or in the text field of a '
      'form that is not part of this screen', (tester) async {
    await run(tester, (e) async {
      final a = inStock(e).first;
      final ctx = tester.element(find.byType(CheckoutScreen));
      final text = TextEditingController();
      addTearDown(text.dispose);

      unawaited(
        Navigator.of(ctx).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('OTHER PAGE')),
          ),
        ),
      );
      await settle(tester);
      await scan(tester, a.partNo);
      Navigator.of(ctx).pop();
      await settle(tester);
      expect(bill(e), isEmpty);

      // Such as a long offline PIN in a number box.
      unawaited(
        showDialog<void>(
          context: ctx,
          builder: (_) => AlertDialog(
            content: TextField(
              controller: text,
              autofocus: true,
              keyboardType: TextInputType.number,
            ),
          ),
        ),
      );
      await settle(tester);
      text.text = '12345678';
      await scan(tester, a.partNo);
      expect(text.text, '12345678');
      expect(find.byType(AlertDialog), findsOneWidget);
      Navigator.of(ctx).pop();
      await settle(tester);
      expect(bill(e), isEmpty);

      await scan(tester, a.partNo); // listening again
      expect(bill(e), [(a.id, 1)]);
    });
  });

  testWidgets('฿1,000 tapped, then a scan: the bill is saved with the item', (
    tester,
  ) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e).where((p) => p.price < 400).toList();
      e.cart.add(a);
      await settle(tester);
      await openPayment(tester);
      await tester.tap(find.text('฿1,000'));
      await settle(tester);
      await scan(tester, b.partNo);
      expect(step(tester).cashText, '1000');
      await confirmPayment(tester);
      await waitFor(tester, find.byType(ReceiptView));
      final saved = e.sales.inputs.single;
      expect(saved.items.map((l) => l.productId), [a.id, b.id]);
      expect(saved.total, a.price + b.price);
      final receipt = tester.widget<ReceiptView>(find.byType(ReceiptView)).data;
      expect(receipt.cashReceived, 1000);
      expect(receipt.change, 1000 - a.price - b.price);
    });
  });

  testWidgets('a scan over the cash question cancels it and adds the item to '
      'this bill', (tester) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      await openPayment(tester);
      await tapCash(tester, '90915');
      await confirmPayment(tester);
      final question = find.text('ตรวจจำนวนเงินที่รับ');
      expect(question, findsOneWidget);
      await scan(tester, b.partNo);
      expect(question, findsNothing);
      expect(e.sales.inputs, isEmpty);
      expect(bill(e), [(a.id, 1), (b.id, 1)]);
      expect(step(tester).cashText, '90915');
      expect(
        find.textContaining('ยอดใหม่ ${baht(a.price + b.price)}'),
        findsOneWidget,
      );
    });
  });

  for (final credit in [false, true]) {
    testWidgets('F9 twice in one frame asks the '
        '${credit ? 'credit' : 'cash'} question once and saves once; cancel '
        'frees the button', (tester) async {
      await run(
        tester,
        setup: (db) async {
          await db
              .update(db.mechanics)
              .write(const MechanicsCompanion(creditLimit: Value(0)));
        },
        (e) async {
          e.cart.add(inStock(e).first);
          await settle(tester);
          if (credit) {
            final m = (await e.db.select(e.db.mechanics).get()).first;
            await pickBillMechanic(tester, m.nameTH ?? m.name);
            await openPayment(tester, PaymentMethod.credit);
          } else {
            await openPayment(tester);
            await tapCash(tester, '90915');
          }
          final question = find.byType(AlertDialog);

          Future<void> f9Twice() async {
            await tester.sendKeyEvent(LogicalKeyboardKey.f9);
            await tester.sendKeyEvent(LogicalKeyboardKey.f9);
            await waitFor(tester, question);
          }

          Finder button(bool yes) => find.descendant(
            of: question,
            matching: find.byWidgetPredicate(
              (w) => credit
                  ? w is Text && w.data == (yes ? 'ยืนยัน' : 'ยกเลิก')
                  : w is Text && w.data == (yes ? 'ยืนยัน' : 'แก้ไข'),
            ),
          );

          await f9Twice();
          await tester.tap(button(false));
          await settle(tester);
          expect(question, findsNothing);
          expect(e.sales.inputs, isEmpty);

          await f9Twice();
          await tester.tap(button(true));
          await waitFor(tester, find.byType(ReceiptView));
          expect(e.sales.inputs, hasLength(1));
        },
      );
    });
  }

  testWidgets('scans while a bill is being saved and over its receipt go to '
      'the next bill', (tester) async {
    await run(tester, (e) async {
      final [a, b, c, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      await openPayment(tester, PaymentMethod.qr);
      await scan(tester, a.partNo); // one more of this, on this bill
      expect(find.byKey(const Key('checkout-warning')), findsOneWidget);
      e.sales.gate = Completer<void>();
      await tester.tap(paymentConfirm);
      await tester.pump();
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      e.sales.gate!.complete();
      await waitFor(tester, find.byType(ReceiptView));
      expect(e.cart.state, isEmpty);
      // The notice belonged to the bill that is gone.
      expect(find.byKey(const Key('checkout-warning')), findsNothing);

      await scan(tester, c.partNo);
      expect(find.byType(ReceiptView), findsOneWidget); // still open
      await tester.tap(find.text('บิลต่อไป'));
      await settle(tester);
      expect(bill(e), [(b.id, 1), (c.id, 1)]);
      expect(e.sales.inputs.single.items.single.productId, a.id);
      expect(e.sales.inputs.single.items.single.qty, 2);
    });
  });

  testWidgets('a scan during a save that fails is not added (the same bill '
      'must be sent again), and the cashier is told', (tester) async {
    await run(tester, (e) async {
      final [a, b, ...] = inStock(e);
      e.cart.add(a);
      await settle(tester);
      await openPayment(tester, PaymentMethod.qr);
      e.sales
        ..gate = Completer<void>()
        ..failure = const PosException('INSUFFICIENT_STOCK', 'สต็อกไม่พอ');
      await tester.tap(paymentConfirm);
      await tester.pump();
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      e.sales.gate!.complete();
      await settle(tester);
      expect(
        find.textContaining('ยังไม่ได้เพิ่ม: ${b.partNo}'),
        findsOneWidget,
      );
      await tester.tap(find.text('ตกลง'));
      await settle(tester);
      expect(bill(e), [(a.id, 1)]);
    });
  });

  testWidgets('a scan over the credit-limit question cancels it and adds the '
      'item to this bill', (tester) async {
    await run(
      tester,
      setup: (db) => db
          .update(db.mechanics)
          .write(const MechanicsCompanion(creditLimit: Value(0))),
      (e) async {
        final [a, b, ...] = inStock(e);
        final mech = (await e.db.select(e.db.mechanics).get()).first;
        e.cart.add(a);
        await settle(tester);
        await pickBillMechanic(tester, mech.nameTH ?? mech.name);
        await openPayment(tester, PaymentMethod.credit);
        await confirmPayment(tester);
        expect(find.text('ยืนยัน'), findsOneWidget);
        // Two codes in a row: only the question closes.
        await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
        await scan(tester, b.partNo);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(PaymentStep), findsOneWidget);
        expect(e.sales.inputs, isEmpty);
        expect(bill(e), [(a.id, 1), (b.id, 2)]);

        await confirmPayment(tester);
        await tester.tap(find.text('ยืนยัน'));
        await waitFor(tester, find.byType(ReceiptView));
        final sold = e.sales.inputs.single;
        expect(sold.items.map((l) => l.productId), [a.id, b.id]);
        expect(sold.overrideCreditLimit, isTrue);
      },
    );
  });

  testWidgets('after a short-cash refusal, paying works', (tester) async {
    await run(tester, (e) async {
      e.cart.add(e.products.first);
      await settle(tester);
      await openPayment(tester);
      await pressKey(tester, LogicalKeyboardKey.f9);
      expect(e.sales.inputs, isEmpty);
      await tapCash(tester, '100');
      await pressKey(tester, LogicalKeyboardKey.f9);
      await waitFor(tester, find.byType(ReceiptView));
      expect(e.sales.inputs, hasLength(1));
    });
  });

  testWidgets('typing by hand is left alone', (tester) async {
    await run(tester, (e) async {
      await tester.tap(checkoutSearch);
      await settle(tester);
      await typeKeys(tester, 'brake pad', gap: cashierGap);
      await settle(tester);
      expect(e.cart.state, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  testWidgets('F9 held down stops at the payment step', (tester) async {
    await run(tester, (e) async {
      e.cart.add(inStock(e).first);
      await settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f9);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f9);
      await settle(tester);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.f9);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.f9);
      await settle(tester);
      expect(find.byType(PaymentStep), findsOneWidget);
      expect(e.sales.inputs, isEmpty);
    });
  });

  for (final left in [1, 3, 6, 9]) {
    testWidgets('a scan whose last $left characters come after the payment '
        'step has closed is added whole', (tester) async {
      await run(tester, (e) async {
        final [a, b, ...] = inStock(e);
        e.cart.add(a);
        await settle(tester);
        await openPayment(tester, PaymentMethod.qr);
        final slow = e.sales.gate = Completer<void>();
        await tester.tap(paymentConfirm);
        await tester.pump();
        final cut = b.partNo.length - left;
        await typeKeys(tester, b.partNo.substring(0, cut), gap: scannerGap);
        // Between two characters: the bill is saved and the step goes.
        slow.complete();
        for (
          var i = 0;
          i < 40 && find.byType(PaymentStep).evaluate().isNotEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await tester.pump();
        }
        expect(find.byType(PaymentStep), findsNothing);
        await typeKeys(tester, '${b.partNo.substring(cut)}\n', gap: scannerGap);
        await waitFor(tester, find.text('บิลต่อไป'));
        await tester.tap(find.text('บิลต่อไป'));
        await settle(tester);
        expect(bill(e), [(b.id, 1)]);
        expect(typed(tester), '');
      });
    });
  }

  // ── iPad: the on-screen keyboard opens only for a box that was tapped ──

  final ipad = TargetPlatformVariant.only(TargetPlatform.iOS);
  FocusNode searchFocus(WidgetTester tester) =>
      tester.widget<TextField>(checkoutSearch).focusNode!;

  testWidgets('iPad: no keyboard on opening, nor after a picker', (
    tester,
  ) async {
    await run(tester, (e) async {
      expect(searchFocus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.tap(checkoutSearch);
      await settle(tester);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tap(find.byKey(const Key('pick-customer')));
      await settle(tester);
      await tester.tap(find.byIcon(Icons.close).last);
      await settle(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(searchFocus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
    });
  }, variant: ipad);

  testWidgets(
    'a mouse and keyboard counter still starts in the search box',
    (tester) async {
      await run(tester, (e) async {
        expect(searchFocus(tester).hasFocus, isTrue);
      });
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('iPad: the price box has the keyboard when it opens, also with '
      'the search box in use', (tester) async {
    await run(tester, (e) async {
      final a = inStock(e).first;
      e.cart.add(a);
      await settle(tester);
      // Without a mechanic the price is fixed.
      final m = (await MechanicsRepository(e.db).getMechanics()).first;
      await pickBillMechanic(tester, m.nameTH!);
      searchFocus(tester).requestFocus();
      await settle(tester);
      // Not a tap, which would itself take the focus from the search box.
      tester
          .widget<OutlinedButton>(find.byKey(Key('cart-price-${a.id}')))
          .onPressed!();
      await settle(tester);
      expect(searchFocus(tester).hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isTrue);
      tester.testTextInput.enterText('${a.price + 1}');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(e.cart.state.single.price, a.price + 1);
    });
  }, variant: ipad);

  testWidgets('the below-cost warning goes with the next valid price', (
    tester,
  ) async {
    await run(tester, (e) async {
      final a = inStock(e).first;
      e.cart.add(a);
      await settle(tester);
      // Without a mechanic the price is fixed.
      final m = (await MechanicsRepository(e.db).getMechanics()).first;
      await pickBillMechanic(tester, m.nameTH!);
      Future<void> price(double v) async {
        await tester.tap(find.byKey(Key('cart-price-${a.id}')));
        await settle(tester);
        await tester.enterText(
          find.widgetWithText(TextField, '${e.cart.state.single.price}'),
          '$v',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
      }

      final warning = find.textContaining('ห้ามขายต่ำกว่าทุน');
      await price(a.cost - 1);
      expect(warning, findsOneWidget);
      await price(a.price + 1);
      expect(warning, findsNothing);

      await price(a.cost - 1);
      await tester.tap(find.byKey(Key('cart-price-reset-${a.id}')));
      await settle(tester);
      expect(warning, findsNothing);
    });
  });
}
