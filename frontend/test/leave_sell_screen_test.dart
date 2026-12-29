// The open bill when the cashier looks at another screen and comes back, through
// the real menu routes: lines, customer, mechanic, discount and payment method.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srisurart_pos/core/router/app_router.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/quotes_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/ui_zoom_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_bill_pane.dart';
import 'package:srisurart_pos/presentation/widgets/font_scale_controller.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/theme_controller.dart';

import 'support/checkout_actions.dart';
import 'support/pump_until.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    await initializeDateFormatting('th');
    lowStockShownThisSession = true;
  });

  late AppDatabase db;
  late CartCubit cart;
  late PendingQuoteCubit quotes;
  late GoRouter router;
  late CustomerRow customer;
  late MechanicRow mechanic;

  final pane = find.byType(CheckoutBillPane);
  CheckoutBillPane bill(WidgetTester tester) => tester.widget(pane);

  Future<void> go(WidgetTester tester, String route) async {
    router.go(route);
    await pumpQuiet(tester);
  }

  Future<void> open(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    cart = CartCubit();
    addTearDown(cart.close);
    quotes = PendingQuoteCubit();
    addTearDown(quotes.close);
    router = buildAppRouter();
    addTearDown(router.dispose);
    await tester.runAsync(() async {
      customer = (await db.select(db.customers).get()).first;
      mechanic = (await db.select(db.mechanics).get()).first;
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(db, useApi: false),
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: cart),
              BlocProvider.value(value: quotes),
              BlocProvider(create: (_) => ThemeModeCubit()),
              BlocProvider(create: (_) => FontScaleCubit()),
              BlocProvider(create: (_) => UiZoomCubit()),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await pumpUntil(tester, () => pane.evaluate().isNotEmpty);
      await body();
      await tester.pumpWidget(const SizedBox());
      await pumpQuiet(tester);
    });
  }

  /// A bill with everything on it: 10 % off, to be paid by transfer.
  Future<void> fillIn(WidgetTester tester) async {
    final p = (await db.select(db.products).get()).firstWhere(
      (p) => p.stock > 3,
    );
    cart.add(p);
    await pumpQuiet(tester);
    await tester.tap(find.byKey(const Key('pick-customer')));
    await pumpQuiet(tester);
    await tester.tap(find.widgetWithText(ListTile, customer.nameTH).first);
    await pumpQuiet(tester);
    await pickBillMechanic(tester, mechanic.nameTH!);
    await openBillDiscount(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('discountModeToggle')),
        matching: find.text('%'),
      ),
    );
    await pumpQuiet(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(CheckoutDiscountField),
        matching: find.byType(TextField),
      ),
      '10',
    );
    await openPayment(tester, PaymentMethod.qr);
    await tester.tap(find.text('กลับ'));
    await pumpQuiet(tester);
    expect(bill(tester).customer?.id, customer.id);
    expect(bill(tester).mechanic?.id, mechanic.id);
    expect(bill(tester).discount, greaterThan(0));
  }

  void nothingLeft(WidgetTester tester) {
    expect(bill(tester).lines, isEmpty);
    expect(bill(tester).customer, isNull);
    expect(bill(tester).mechanic, isNull);
    expect(bill(tester).discount, 0);
  }

  testWidgets('by the menu, and back: the whole bill is there', (tester) async {
    await open(tester, () async {
      await fillIn(tester);
      final before = bill(tester);
      // Another place, then one after the other without waiting at any of them.
      for (final trip in [
        [AppRoutes.products],
        [AppRoutes.reports, AppRoutes.customers],
      ]) {
        for (final route in trip) {
          router.go(route);
          await tester.pump();
        }
        if (trip.length == 1) await pumpQuiet(tester);
        await go(tester, AppRoutes.checkout);
        await pumpUntil(tester, () => pane.evaluate().isNotEmpty);
        final after = bill(tester);
        expect(after.lines, before.lines);
        expect(after.customer?.id, customer.id);
        expect(after.mechanic?.id, mechanic.id);
        expect(after.discount, before.discount);
        expect(after.total, before.total);
      }
      // Still ten percent, not the baht it came to.
      cart.setQty(before.lines.single.productId, 2, null);
      await pumpQuiet(tester);
      expect(bill(tester).discount, before.discount * 2);
      await openPayment(tester);
      expect(
        tester.widget<PaymentStep>(find.byType(PaymentStep)).method,
        PaymentMethod.qr,
      );
    });
  });

  testWidgets('nothing of a bill that was sold, parked or cleared comes back', (
    tester,
  ) async {
    await open(tester, () async {
      for (final end in ['sold', 'parked', 'cleared']) {
        await fillIn(tester);
        switch (end) {
          case 'sold':
            await openPayment(tester);
            await confirmPayment(tester);
            await pumpUntil(tester, () => cart.state.isEmpty);
            await pumpQuiet(tester);
            await tester.tap(find.text('บิลต่อไป').last);
          case 'parked':
            bill(tester).onPark();
          case 'cleared':
            bill(tester).onClear();
            await pumpQuiet(tester);
            await tester.tap(find.text('ล้างรายการ').last);
        }
        await pumpUntil(tester, () => cart.state.isEmpty, reason: end);
        await go(tester, AppRoutes.products);
        await go(tester, AppRoutes.checkout);
        nothingLeft(tester);
      }
    });
  });

  testWidgets('signed out on the sell screen: nothing for the next person', (
    tester,
  ) async {
    await open(tester, () async {
      await fillIn(tester);
      // As app.dart does it: the cart first, then the login page comes up.
      cart.signedOut();
      await go(tester, AppRoutes.products);
      await go(tester, AppRoutes.checkout);
      nothingLeft(tester);
    });
  });

  testWidgets('signed out on another screen: nothing for the next person', (
    tester,
  ) async {
    await open(tester, () async {
      await fillIn(tester);
      await go(tester, AppRoutes.products);
      cart.signedOut();
      await go(tester, AppRoutes.checkout);
      nothingLeft(tester);
    });
  });

  testWidgets('a quote takes its place: only what is on the quote', (
    tester,
  ) async {
    await open(tester, () async {
      await fillIn(tester);
      await go(tester, AppRoutes.quotes);
      final p = (await db.select(db.products).get()).last;
      final repo = QuotesRepository(db);
      await repo.saveQuote(
        QuoteInput(
          subtotal: 200,
          discount: 25,
          total: 175,
          customerName: '',
          customerPhone: '',
          items: [
            QuoteLineInput(productId: p.id, name: p.name, qty: 1, price: 200),
          ],
        ),
      );
      quotes.set((await repo.getQuotes()).first, forSale: true);
      await go(tester, AppRoutes.checkout);
      await pumpUntil(tester, () => quotes.state == null);
      await pumpQuiet(tester);
      expect(bill(tester).lines.single.productId, p.id);
      expect(bill(tester).customer, isNull);
      expect(bill(tester).mechanic, isNull);
      expect(bill(tester).discount, 25);
    });
  });
}
