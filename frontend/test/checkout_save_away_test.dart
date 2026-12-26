// A bill that is being saved belongs to the cart, not to the screen: whoever
// leaves, comes back or signs out meanwhile, it is sold once and cleared once,
// and what is scanned or refused in between is not lost silently.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/customers_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/quotes_repository.dart';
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
  late ProductRow a, b;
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
    onSellScreen = ValueNotifier(true);
    await tester.runAsync(() async {
      final all = await ProductsRepository(db).getAll();
      [a, b] = all.where((p) => p.stock > 2).take(2).toList();
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: [
            ...repositoryProviders(db),
            RepositoryProvider<SalesRepository>.value(value: sales),
            RepositoryProvider<CustomersRepository>.value(value: customers),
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
    await tester.enterText(find.widgetWithText(TextField, '0'), '5');
    await settle(tester);
    await openPayment(tester, PaymentMethod.qr);
    final gate = sales.gate = Completer<void>();
    await tester.tap(paymentConfirm);
    await tester.pump();
    sales.gate = null; // only this bill is slow
    return gate;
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
      expect(find.byKey(const Key('customer-chip-clear')), findsNothing);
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
        expect(find.byKey(const Key('customer-chip-clear')), findsOneWidget);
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
      expect(find.byKey(const Key('customer-chip-clear')), findsNothing);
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

  // ── Sign-out during a slow save (app.dart clears the cart) ──

  testWidgets('sign-out during a slow save: the next person has a free, empty '
      'bill, and the late reply does not touch theirs', (tester) async {
    await run(tester, () async {
      final slow = await startSlowSave(tester);
      await leave(tester);
      cart.signedOut();
      await comeBack(tester);
      expect(find.byType(PaymentStep), findsNothing);
      expect(find.byKey(const Key('customer-chip-clear')), findsNothing);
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
}
