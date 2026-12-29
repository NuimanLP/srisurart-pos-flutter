// A bill that is being saved belongs to the cart, not to the screen: whoever
// leaves, comes back or signs out meanwhile, it is sold once and cleared once,
// and what is scanned or refused in between is not lost silently.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/customers_repository.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/parked_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/quotes_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_bill_pane.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_product_pane.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'support/checkout_actions.dart';
import 'support/key_typing.dart';

class _Sales extends SalesRepository {
  _Sales(super.db);
  Completer<void>? gate;
  Object? failure;
  final inputs = <SaleInput>[];

  @override
  Future<SaleRow> saveSale(SaleInput input) async {
    final (gate, failure) = (this.gate, this.failure);
    inputs.add(input);
    await gate?.future;
    if (failure != null) throw failure;
    return super.saveSale(input);
  }
}

class _Products extends ProductsRepository {
  _Products(super.db);
  Completer<void>? gate;

  /// Holds the list back once it has been read.
  Completer<void>? answerGate;

  @override
  Future<List<ProductRow>> getAll() async {
    final answerGate = this.answerGate;
    await gate?.future;
    final list = await super.getAll();
    await answerGate?.future;
    return list;
  }
}

class _Parked extends ParkedRepository {
  _Parked(super.db);
  Completer<void>? gate;

  @override
  Future<ParkedSaleRow> parkSale(ParkedInput input) async {
    await gate?.future;
    return super.parkSale(input);
  }
}

class _Customers extends CustomersRepository {
  _Customers(super.db);
  Completer<void>? gate;
  Object? failure;

  @override
  Future<List<CustomerRow>> getCustomers() async {
    await gate?.future;
    if (failure != null) throw failure!;
    return super.getCustomers();
  }
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
  });

  late AppDatabase db;
  late CartCubit cart;
  late PendingQuoteCubit quote;
  late _Sales sales;
  late _Customers customers;
  late _Products products;
  late _Parked parked;
  late ProductRow a, b, c;
  late ValueNotifier<bool> onSellScreen;

  Future<void> settle(WidgetTester tester) =>
      tester.pumpAndSettle(const Duration(milliseconds: 100));

  /// Lets the database and the repositories answer.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> run(WidgetTester tester, Future<void> Function() body) async {
    tester.view.physicalSize = const Size(1124, 766);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    cart = CartCubit();
    quote = PendingQuoteCubit();
    sales = _Sales(db);
    customers = _Customers(db);
    products = _Products(db);
    parked = _Parked(db);
    onSellScreen = ValueNotifier(true);
    await tester.runAsync(() async {
      final all = await ProductsRepository(db).getAll();
      [a, b, c] = all.where((p) => p.stock > 2).take(3).toList();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db),
            RepositoryProvider<SalesRepository>.value(value: sales),
            RepositoryProvider<CustomersRepository>.value(value: customers),
            RepositoryProvider<ProductsRepository>.value(value: products),
            RepositoryProvider<ParkedRepository>.value(value: parked),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PendingQuoteCubit>.value(value: quote),
              BlocProvider<CartCubit>.value(value: cart),
            ],
            child: MaterialApp(
              theme: AppTheme.light,
              home: Scaffold(
                body: ValueListenableBuilder(
                  valueListenable: onSellScreen,
                  builder: (_, on, _) =>
                      on ? const CheckoutScreen() : const Text('ANOTHER PAGE'),
                ),
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      await body();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  }

  Future<void> leave(WidgetTester tester) async {
    onSellScreen.value = false;
    await settle(tester);
  }

  Future<void> comeBack(WidgetTester tester) async {
    onSellScreen.value = true;
    await wait(tester);
  }

  Future<List<double>> soldTotals() async => [
    for (final s in await SalesRepository(db).getSales()) s.sale.total,
  ];

  List<String> bill() => [for (final l in cart.state) l.productId];

  Future<String> pickFirstCustomer(WidgetTester tester) async {
    final c = (await CustomersRepository(db).getCustomers()).first;
    await tester.tap(find.byKey(const Key('pick-customer')));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, c.nameTH).first);
    await settle(tester);
    return c.nameTH;
  }

  /// One [a] with 5 baht off, for the first customer, paid by transfer; the
  /// save hangs until the returned completer completes.
  Future<Completer<void>> startSlowSave(WidgetTester tester) async {
    cart.add(a);
    await settle(tester);
    await pickFirstCustomer(tester);
    await openBillDiscount(tester);
    await tester.enterText(find.widgetWithText(TextField, '0'), '5');
    await settle(tester);
    await openPayment(tester, PaymentMethod.qr);
    final gate = sales.gate = Completer<void>();
    await tester.tap(paymentConfirm);
    await tester.pump();
    sales.gate = null; // only this bill is slow
    return gate;
  }

  /// Exactly what a tap on the card runs.
  void tapCard(WidgetTester tester, ProductRow p) => tester
      .widget<CheckoutProductPane>(find.byType(CheckoutProductPane))
      .onAdd(p);

  void recall(WidgetTester tester, ParkedSaleRow row) => tester
      .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
      .onResume(row);

  Future<ParkedSaleRow> parkOne(WidgetTester tester, ProductRow p) async {
    cart.add(p);
    await settle(tester);
    await tester.tap(find.text('พักบิล'));
    await wait(tester);
    return (await parked.getParked()).single;
  }

  /// A quote for one [b] whose customer is looked up while it loads.
  Future<void> stageQuote({bool forSale = false}) async {
    final quotes = QuotesRepository(db);
    await quotes.saveQuote(
      QuoteInput(
        customerPhone: '0812345678',
        subtotal: b.price,
        total: b.price,
        items: [
          QuoteLineInput(productId: b.id, name: b.name, qty: 1, price: b.price),
        ],
      ),
    );
    quote.set((await quotes.getQuotes()).first, forSale: forSale);
  }

  // ── B1: nothing between "sold" and "cleared" ──

  testWidgets('leaving while the customer is read again after the save: the '
      'sold bill is gone', (tester) async {
    await run(tester, () async {
      cart.add(a);
      await settle(tester);
      await pickFirstCustomer(tester);
      await openPayment(tester, PaymentMethod.qr);
      final gate = customers.gate = Completer<void>();
      await tester.tap(paymentConfirm);
      await wait(tester);
      expect(await soldTotals(), [a.price]);
      expect(cart.state, isEmpty);

      await leave(tester);
      gate.complete();
      await comeBack(tester);
      expect(cart.state, isEmpty);
      expect(find.byType(PaymentStep), findsNothing);
      expect(await soldTotals(), [a.price]);
    });
  });

  testWidgets('a customer read that fails after the save: the receipt is '
      'shown, nothing says the sale failed', (tester) async {
    await run(tester, () async {
      cart.add(a);
      await settle(tester);
      final name = await pickFirstCustomer(tester);
      await openPayment(tester, PaymentMethod.qr);
      customers.failure = Exception('network');
      await tester.tap(paymentConfirm);
      await wait(tester);
      expect(find.textContaining('ขายไม่สำเร็จ'), findsNothing);
      final receipt = tester.widget<ReceiptView>(find.byType(ReceiptView)).data;
      expect(receipt.customerName, name);
      expect(receipt.customerPoints, isNotNull);
      expect(cart.state, isEmpty);
      expect(await soldTotals(), [a.price]);
    });
  });

  // ── B2: away and back during a slow save ──

  testWidgets('back during a slow save: the same bill, still locked, with its '
      'details; it is sold once', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      // Twice: the details must survive a second look too.
      for (var i = 0; i < 2; i++) {
        await leave(tester);
        await comeBack(tester);
      }
      final step = tester.widget<PaymentStep>(find.byType(PaymentStep));
      expect(step.submitting, isTrue);
      expect(step.total, a.price - 5);
      expect(step.method, PaymentMethod.qr);
      await tester.tap(paymentConfirm, warnIfMissed: false);
      await wait(tester);
      expect(sales.inputs, hasLength(1));

      slow.complete();
      await wait(tester);
      expect(await soldTotals(), [a.price - 5]);
      expect(cart.state, isEmpty);
      expect(find.byType(PaymentStep), findsNothing);
      expect(find.byKey(const Key('customer-change')), findsNothing);
      expect(find.text('ขายสำเร็จ ${baht(a.price - 5)}'), findsOneWidget);
    });
  });

  testWidgets('scanned on the screen come back to during a slow save: goes on '
      'the next bill', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await leave(tester);
      await comeBack(tester);
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      await settle(tester);
      expect(bill(), [a.id]);
      slow.complete();
      await wait(tester);
      expect(bill(), [b.id]);
      expect(sales.inputs.single.items.single.productId, a.id);
    });
  });

  testWidgets('scanned during a save, then left: on the next bill when back', (
    tester,
  ) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      await leave(tester);
      slow.complete();
      await wait(tester);
      expect(cart.state, isEmpty);
      await comeBack(tester);
      expect(bill(), [b.id]);
    });
  });

  for (final backBefore in [false, true]) {
    testWidgets('a save that fails after leaving is said on the sell screen, '
        'with the bill and its details (back ${backBefore ? 'before' : 'after'}'
        ' it failed)', (tester) async {
      await run(tester, () async {
        sales.failure = Exception('network');
        final slow = await startSlowSave(tester);
        await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
        await leave(tester);
        if (backBefore) await comeBack(tester);
        slow.complete();
        await wait(tester);
        if (!backBefore) await comeBack(tester);

        expect(find.textContaining('ขายไม่สำเร็จ'), findsOneWidget);
        expect(
          find.textContaining('ยังไม่ได้เพิ่ม: ${b.partNo}'),
          findsOneWidget,
        );
        await tester.tap(find.text('ตกลง'));
        await settle(tester);
        expect(bill(), [a.id]);
        expect(find.byKey(const Key('customer-change')), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('checkout-grand-total')))
              .data,
          baht(a.price - 5),
        );

        // And it can be sent again, once.
        sales.failure = null;
        if (find.byType(PaymentStep).evaluate().isEmpty) {
          await openPayment(tester);
        }
        await confirmPayment(tester);
        await wait(tester);
        expect(await soldTotals(), [a.price - 5]);
        expect(cart.state, isEmpty);
      });
    });
  }

  testWidgets('the cash question is answered after the screen was left: the '
      'bill is sold', (tester) async {
    await run(tester, () async {
      cart.add(a);
      await settle(tester);
      await openPayment(tester, PaymentMethod.cash);
      await typeKeys(tester, '9999999');
      await settle(tester);
      await tester.tap(paymentConfirm);
      await wait(tester);
      await leave(tester);
      await tester.tap(find.text('ยืนยัน'));
      await wait(tester);
      expect(await soldTotals(), [a.price]);
      expect(cart.state, isEmpty);
      await comeBack(tester);
      expect(find.text('ขายสำเร็จ ${baht(a.price)}'), findsOneWidget);
    });
  });

  testWidgets('a quote opened during a slow save waits for it', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await leave(tester);
      final quotes = QuotesRepository(db);
      await quotes.saveQuote(
        QuoteInput(
          subtotal: b.price,
          total: b.price,
          items: [
            QuoteLineInput(
              productId: b.id,
              name: b.name,
              qty: 1,
              price: b.price,
            ),
          ],
        ),
      );
      quote.set((await quotes.getQuotes()).first);
      await comeBack(tester);
      expect(bill(), [a.id]);
      slow.complete();
      await wait(tester);
      expect(await soldTotals(), [a.price - 5]);
      expect(bill(), [b.id]);
      expect(find.byKey(const Key('customer-change')), findsNothing);
    });
  });

  testWidgets('the old bill cannot be paid while a quote is loading over it', (
    tester,
  ) async {
    await run(tester, () async {
      cart.add(a);
      await leave(tester);
      final quotes = QuotesRepository(db);
      await quotes.saveQuote(
        QuoteInput(
          customerPhone: '0812345678',
          subtotal: b.price,
          total: b.price,
          items: [
            QuoteLineInput(
              productId: b.id,
              name: b.name,
              qty: 1,
              price: b.price,
            ),
          ],
        ),
      );
      quote.set((await quotes.getQuotes()).first);
      final gate = customers.gate = Completer<void>();
      await comeBack(tester);
      await tester.tap(checkoutPay);
      await settle(tester);
      expect(find.byType(PaymentStep), findsNothing);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id]);
      await openPayment(tester);
      expect(find.byType(PaymentStep), findsOneWidget);
    });
  });

  // ── While another bill is loading into the cart ──

  testWidgets('scanned while a quote is loading: added to the quote', (
    tester,
  ) async {
    await run(tester, () async {
      await leave(tester);
      await stageQuote();
      final gate = customers.gate = Completer<void>();
      await comeBack(tester);
      await typeKeys(tester, '${a.partNo}\n', gap: scannerGap);
      await wait(tester);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id, a.id]);
    });
  });

  testWidgets('scanned while a parked bill is recalled: added to that bill, '
      'with the current one parked', (tester) async {
    await run(tester, () async {
      cart.add(b);
      await settle(tester);
      await tester.tap(find.text('พักบิล'));
      await wait(tester);
      final recalled = (await parked.getParked()).single;
      cart.add(a);
      await settle(tester);

      final gate = products.gate = Completer<void>();
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResume(recalled);
      await tester.pump();
      await typeKeys(tester, '${c.partNo}\n', gap: scannerGap);
      await settle(tester);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id, c.id]);
      final left = (await parked.getParked()).single;
      expect(left.id, isNot(recalled.id));
    });
  });

  testWidgets('a product card tapped while a quote is loading: added to the '
      'quote', (tester) async {
    await run(tester, () async {
      await leave(tester);
      await stageQuote();
      final gate = customers.gate = Completer<void>();
      await comeBack(tester);
      tapCard(tester, a);
      await wait(tester);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id, a.id]);
    });
  });

  testWidgets('a product card tapped while a parked bill is recalled: added to '
      'that bill', (tester) async {
    await run(tester, () async {
      final recalled = await parkOne(tester, b);
      final gate = products.gate = Completer<void>();
      recall(tester, recalled);
      await tester.pump();
      tapCard(tester, c);
      await wait(tester);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id, c.id]);
      expect(await parked.getParked(), isEmpty);
    });
  });

  // ── Leaving while a parked bill is recalled: every bill is in one place ──

  for (final (name, hold) in [
    ('the products are read', () => products.gate = Completer<void>()),
    ('the current bill is parked', () => parked.gate = Completer<void>()),
    ('the customer is read', () => customers.gate = Completer<void>()),
  ]) {
    testWidgets('left while $name for a recall: no bill is in the cart and '
        'parked, and none is lost', (tester) async {
      await run(tester, () async {
        cart.add(b);
        await settle(tester);
        await pickFirstCustomer(tester);
        await tester.tap(find.text('พักบิล'));
        await wait(tester);
        final recalled = (await parked.getParked()).single;
        cart.add(a);
        await settle(tester);

        final gate = hold();
        recall(tester, recalled);
        await wait(tester);
        await leave(tester);
        gate.complete();
        await wait(tester);

        final inList = [
          for (final p in await parked.getParked())
            ((jsonDecode(p.payload) as Map)['items'] as List)
                .map((i) => i['productId'])
                .single,
        ];
        expect([...bill(), ...inList], unorderedEquals([a.id, b.id]));
      });
    });
  }

  testWidgets('left while the bill is being parked: it is only in the list', (
    tester,
  ) async {
    await run(tester, () async {
      cart.add(a);
      await settle(tester);
      final gate = parked.gate = Completer<void>();
      await tester.tap(find.text('พักบิล'));
      await tester.pump();
      await leave(tester);
      gate.complete();
      await wait(tester);
      expect(await parked.getParked(), hasLength(1));
      expect(cart.state, isEmpty);
    });
  });

  testWidgets('scanned while the bill is being parked: on the next bill', (
    tester,
  ) async {
    await run(tester, () async {
      cart.add(a);
      await settle(tester);
      final gate = parked.gate = Completer<void>();
      await tester.tap(find.text('พักบิล'));
      await tester.pump();
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      await settle(tester);
      gate.complete();
      await wait(tester);
      expect(bill(), [b.id]);
      expect(await parked.getParked(), hasLength(1));
    });
  });

  for (final forSale in [false, true]) {
    testWidgets('left while a quote is loading: it is loaded on coming back '
        '(${forSale ? '→ ขาย' : 'แก้ไข'})', (tester) async {
      await run(tester, () async {
        await leave(tester);
        await stageQuote(forSale: forSale);
        final gate = customers.gate = Completer<void>();
        await comeBack(tester);
        await leave(tester);
        gate.complete();
        await wait(tester);
        expect(tester.takeException(), isNull);
        await comeBack(tester);
        expect(bill(), [b.id]);
        expect(cart.quoteId, forSale ? isNotNull : isNull);
        expect(quote.state, isNull);
      });
    });
  }

  testWidgets('sign-out while a quote is loading: not on the next person\'s '
      'bill', (tester) async {
    await run(tester, () async {
      await leave(tester);
      await stageQuote();
      final gate = customers.gate = Completer<void>();
      await comeBack(tester);
      await leave(tester);
      cart.signedOut();
      quote.clear();
      await comeBack(tester);
      gate.complete();
      await wait(tester);
      expect(cart.state, isEmpty);
    });
  });

  // ── "ขายไม่สำเร็จ": what is scanned is said, not added ──

  testWidgets('scanned during a save that the server refuses for the device '
      'role: said after that dialog', (tester) async {
    await run(tester, () async {
      sales.failure = const PosException('DEVICE_ROLE_FORBIDDEN', 'no');
      final slow = await startSlowSave(tester);
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      slow.complete();
      await wait(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.byType(TextButton).last);
      await wait(tester);
      expect(
        find.textContaining('ยังไม่ได้เพิ่ม: ${b.partNo}'),
        findsOneWidget,
      );
      expect(bill(), [a.id]);
    });
  });

  for (final away in [false, true]) {
    testWidgets('scanned over the failure message${away ? ' on return' : ''}: '
        'said, and the same bill is sent again', (tester) async {
      await run(tester, () async {
        sales.failure = Exception('lost');
        final slow = await startSlowSave(tester);
        if (away) await leave(tester);
        slow.complete();
        await wait(tester);
        if (away) await comeBack(tester);
        expect(find.textContaining('ขายไม่สำเร็จ'), findsOneWidget);
        await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
        await wait(tester);
        await tester.tap(find.text('ตกลง'));
        await wait(tester);
        expect(
          find.textContaining('ยังไม่ได้เพิ่ม: ${b.partNo}'),
          findsOneWidget,
        );
        await tester.tap(find.text('ตกลง'));
        await wait(tester);
        expect(bill(), [a.id]);

        // Scanning works again after that.
        await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
        await settle(tester);
        expect(bill(), [a.id, b.id]);
      });
    });
  }

  // ── Sign-out during a slow save (app.dart clears the cart) ──

  testWidgets('sign-out during a slow save: the next person has a free, empty '
      'bill, and the late reply does not touch theirs', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await leave(tester);
      cart.signedOut();
      await comeBack(tester);
      expect(find.byType(PaymentStep), findsNothing);
      expect(find.byKey(const Key('customer-change')), findsNothing);
      await typeKeys(tester, '${b.partNo}\n', gap: scannerGap);
      await settle(tester);
      expect(bill(), [b.id]);

      slow.complete();
      await wait(tester);
      expect(bill(), [b.id]);
      await openPayment(tester, PaymentMethod.qr);
      await confirmPayment(tester);
      await wait(tester);
      expect(await soldTotals(), unorderedEquals([a.price - 5, b.price]));
    });
  });

  testWidgets('sold after leaving, then sign-out: the next person is not told '
      'of it', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await leave(tester);
      slow.complete();
      await wait(tester);
      cart.signedOut();
      await comeBack(tester);
      expect(find.textContaining('ขายสำเร็จ'), findsNothing);
    });
  });

  testWidgets('sign-out during a save that then fails: the next person is '
      'told, with the amount', (tester) async {
    await run(tester, () async {
      sales.failure = Exception('network');
      final slow = await startSlowSave(tester);
      await leave(tester);
      cart.signedOut();
      slow.complete();
      await wait(tester);
      await comeBack(tester);
      expect(
        find.textContaining('ขายไม่สำเร็จ (บิล ${baht(a.price - 5)})'),
        findsOneWidget,
      );
      expect(cart.state, isEmpty);
    });
  });

  testWidgets('a parked bill that another tab has recalled is not recalled '
      'again', (tester) async {
    await run(tester, () async {
      final row = await parkOne(tester, a);
      await parked.deleteParked(row.id); // the other tab has it
      cart.add(b);
      await settle(tester);
      recall(tester, row);
      await wait(tester);
      expect(bill(), [b.id]);
      expect(await parked.getParked(), isEmpty);
      expect(find.textContaining('เรียกคืนไปแล้ว'), findsOneWidget);
    });
  });

  // ── What is sold is the bill that was made ──

  testWidgets('a quote sold after it was parked: its customer, its mechanic, '
      'what he got off, and the quote', (tester) async {
    await run(tester, () async {
      await leave(tester);
      await stageQuote(forSale: true);
      final quoteId = quote.state!.quote.id;
      await comeBack(tester);
      final customer = (await CustomersRepository(db).getCustomers()).first;
      final mechanic = (await MechanicsRepository(db).getMechanics()).first;
      await pickFirstCustomer(tester);
      await pickBillMechanic(tester, mechanic.nameTH ?? mechanic.name);
      expect(cart.setPrice(b.id, b.price - 1), isNull);
      await settle(tester);

      await tester.tap(find.text('พักบิล'));
      await wait(tester);
      expect(cart.state, isEmpty);
      recall(tester, (await parked.getParked()).single);
      await wait(tester);
      await openPayment(tester, PaymentMethod.qr);
      await tester.tap(paymentConfirm);
      await wait(tester);

      final sold = sales.inputs.single;
      expect(sold.quoteId, quoteId);
      expect(sold.customerId, customer.id);
      expect(sold.mechanicId, mechanic.id);
      expect(sold.mechanicDelta, -1);
    });
  });

  testWidgets('the mechanic\'s debt grew while the counter was elsewhere: the '
      'limit is asked about', (tester) async {
    await run(tester, () async {
      final repo = MechanicsRepository(db);
      final mechanic = (await repo.getMechanics()).first;
      Future<void> owes(double debt) => repo.updateMechanic(
        mechanic.id,
        MechanicsCompanion(
          creditBalance: Value(debt),
          creditLimit: const Value(100000),
        ),
      );
      await owes(0);
      await leave(tester);
      await comeBack(tester);
      cart.add(a);
      await settle(tester);
      await pickBillMechanic(tester, mechanic.nameTH ?? mechanic.name);
      await leave(tester);
      await owes(100000);
      await comeBack(tester);
      await openPayment(tester, PaymentMethod.credit);
      await tester.tap(paymentConfirm);
      await wait(tester);
      expect(find.textContaining('ยืนยันขายเครดิต?'), findsOneWidget);
      expect(sales.inputs, isEmpty);
    });
  });

  testWidgets('an older product list that comes late does not bring back the '
      'old stock', (tester) async {
    await run(tester, () async {
      Future<void> sellOne() async {
        cart.add(a);
        await settle(tester);
        await openPayment(tester, PaymentMethod.qr);
        await tester.tap(paymentConfirm);
        await wait(tester);
        await tester.tap(find.byKey(const Key('receipt-next-sale')));
        await settle(tester);
      }

      int shown() => tester
          .widget<CheckoutProductPane>(find.byType(CheckoutProductPane))
          .products
          .singleWhere((p) => p.id == a.id)
          .stock;

      final late = products.answerGate = Completer<void>();
      await sellOne();
      products.answerGate = null;
      await sellOne();
      expect(shown(), a.stock - 2);
      late.complete();
      await wait(tester);
      expect(shown(), a.stock - 2);
    });
  });
}
