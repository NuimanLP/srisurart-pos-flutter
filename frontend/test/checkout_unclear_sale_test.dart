// The sell screen when the answer to a sale was lost: the cashier learns what
// became of that bill before the same goods can be sold again.

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/theme/app_theme.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/parked_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/settings_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_bill_pane.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'support/checkout_actions.dart';
import 'support/fake_sales_server.dart';

class _Settings extends SettingsRepository {
  _Settings(super.db);
  var broken = false;

  @override
  Future<SettingsRowData> getSettings() async =>
      broken ? throw Exception('settings') : super.getSettings();
}

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
  });

  late AppDatabase db;
  late CartCubit cart;
  late FakeSalesServer server;
  late DateTime clock;
  late ApiSalesRepository till;
  late _Settings settings;
  late ProductRow a, b;
  late ValueNotifier<bool> onSellScreen;

  final dialog = find.byKey(const Key('unclear-sale'));
  final banner = find.byKey(const Key('unclear-sale-banner'));

  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await wait(tester);
  }

  /// A page load: a new cart and a new repository on the same database.
  Future<void> load(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    cart = CartCubit();
    onSellScreen = ValueNotifier(true);
    settings = _Settings(db);
    till = ApiSalesRepository(
      api: ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient(server.handle),
      ),
      db: db,
      drift: SalesRepository(db),
      now: () => clock,
    );
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          ...repositoryProviders(db),
          RepositoryProvider<SalesRepository>.value(value: till),
          RepositoryProvider<SettingsRepository>.value(value: settings),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<PendingQuoteCubit>(create: (_) => PendingQuoteCubit()),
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
    await wait(tester);
  }

  Future<void> run(WidgetTester tester, Future<void> Function() body) async {
    tester.view.physicalSize = const Size(1124, 766);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    clock = DateTime(2026, 12, 26, 9);
    server = FakeSalesServer();
    await tester.runAsync(() async {
      db = AppDatabase(NativeDatabase.memory());
      final all = await ProductsRepository(db).getAll();
      [a, b] = all.where((p) => p.stock > 2).take(2).toList();
      await ShiftsRepository(db).openShift(500);
      await load(tester);
      await body();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await db.close();
    });
  }

  /// Sells [p] at the counter, paid by transfer.
  Future<void> sell(WidgetTester tester, ProductRow p) async {
    cart.add(p);
    await wait(tester);
    await openPayment(tester, PaymentMethod.qr);
    await confirmPayment(tester);
    await wait(tester);
  }

  Future<http.Response> lost(http.Request _) async => http.Response('', 504);

  List<String> bill() => [for (final l in cart.state) l.productId];

  testWidgets('recorded: found out at once, the bill is cleared and its '
      'receipt is shown', (tester) async {
    await run(tester, () async {
      server.nextPost = server.commitThen504;
      await sell(tester, a);
      expect(dialog, findsNothing);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(cart.state, isEmpty);
      expect(server.totals, [a.price.toStringAsFixed(2)]);
      expect(find.textContaining('RC-1'), findsWidgets);
    });
  });

  testWidgets('1a: the page is refreshed before the answer: asked on opening', (
    tester,
  ) async {
    await run(tester, () async {
      server.nextPost = (req) {
        server.post(req);
        return Completer<Never>().future;
      };
      await sell(tester, a);
      await load(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(banner, findsNothing);
      expect(server.posts, hasLength(1));
    });
  });

  testWidgets('not there yet: sent again as it was, one bill', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      expect(dialog, findsOneWidget);
      expect(find.textContaining('ระบบยังไม่พบบิลนี้'), findsOneWidget);
      expect(find.textContaining('6 นาที'), findsOneWidget);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(cart.state, isEmpty);
      expect(server.sentPairs, hasLength(1));
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  testWidgets('1b: put off, it is out of the cart, and nothing is sold before '
      'it is settled', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      expect(cart.state, isEmpty);
      expect(banner, findsOneWidget);

      cart.add(b);
      await wait(tester);
      await openPayment(tester);
      await wait(tester);
      expect(dialog, findsOneWidget);
      expect(find.byType(PaymentStep), findsNothing);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      await press(tester, 'ปิด');
      expect(bill(), [b.id]); // the other bill was not touched
      expect(find.textContaining('อย่าขายซ้ำ'), findsOneWidget);
      expect(banner, findsNothing);
      expect(server.totals, [a.price.toStringAsFixed(2)]);

      await openPayment(tester);
      expect(find.byType(PaymentStep), findsOneWidget);
    });
  });

  testWidgets('put off, and the next customer buys the same goods: the first '
      'bill does not take the second one with it', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      cart.add(a);
      await wait(tester);
      await openPayment(tester);
      await wait(tester);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      await press(tester, 'ปิด');
      expect(bill(), [a.id]);
      expect(find.textContaining('อย่าขายซ้ำ'), findsOneWidget);
      await openPayment(tester, PaymentMethod.qr);
      await confirmPayment(tester);
      await wait(tester);
      expect(server.totals, hasLength(2));
      expect(server.sentPairs, hasLength(2));
    });
  });

  // Bill A is put off; offline, a sale of other goods then fails before it is
  // sent. What is found out about A afterwards does not concern that cart.
  for (final (why, broken) in <(String, Future<void> Function())>[
    (
      'no open shift',
      () => db
          .update(db.shifts)
          .write(const ShiftsCompanion(isActive: Value(false))),
    ),
    (
      'out of stock',
      () => db
          .update(db.products)
          .write(const ProductsCompanion(stock: Value(0))),
    ),
    ('no offline numbers', () async {}),
    ('settings', () async => settings.broken = true),
  ]) {
    for (final recorded in [true, false]) {
      testWidgets('another cart failed ($why), then the first bill is found '
          '${recorded ? 'recorded' : 'not recorded'}: that cart is untouched', (
        tester,
      ) async {
        await run(tester, () async {
          late http.Request first;
          server.nextPost = (req) {
            first = req;
            return lost(req);
          };
          await sell(tester, a);
          await press(tester, 'ไว้ทีหลัง');
          till.isOffline = true;
          cart.add(b);
          await wait(tester);
          await openPayment(tester, PaymentMethod.qr);
          await broken();
          await confirmPayment(tester);
          await wait(tester);
          expect(dialog, findsNothing); // its own reason, not A's question
          await press(tester, 'ตกลง');
          final lines = [...cart.state];
          expect(bill(), [b.id]);
          expect(server.posts, hasLength(1));

          till.isOffline = false;
          settings.broken = false;
          clock = clock.add(ApiSalesRepository.notRunningAfter);
          if (recorded) server.post(first);
          await press(tester, 'ตรวจสอบบิล');
          if (recorded) {
            expect(find.byType(ReceiptView), findsOneWidget);
          } else {
            expect(
              find.textContaining('ไว้ใน "บิลที่พัก" แล้ว'),
              findsOneWidget,
            );
          }
          expect(cart.state, lines);
          expect(find.byType(PaymentStep), findsOneWidget);
        });
      });
    }
  }

  testWidgets('1c: a credit bill that was recorded: no second question, the '
      'balance is raised once', (tester) async {
    await run(tester, () async {
      final m = (await MechanicsRepository(db).getMechanics()).first;
      await (db.update(db.mechanics)..where((t) => t.id.equals(m.id))).write(
        MechanicsCompanion(
          creditBalance: const Value(0),
          creditLimit: Value(a.price),
        ),
      );
      await load(tester);
      server
        ..creditLimit = a.price
        ..nextPost = server.commitThen504;
      cart.add(a);
      await wait(tester);
      await pickBillMechanic(tester, m.nameTH ?? m.name);
      await openPayment(tester, PaymentMethod.credit);
      await confirmPayment(tester);
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(server.posts, hasLength(1));
      expect(server.creditBalance[m.id], a.price);
    });
  });

  testWidgets('surely not recorded, still in the cart: it stays there and is '
      'sold as a new bill', (tester) async {
    await run(tester, () async {
      server.nextPost = (_) async {
        clock = clock.add(ApiSalesRepository.notRunningAfter);
        return http.Response('', 504);
      };
      await sell(tester, a);
      expect(dialog, findsNothing);
      expect(
        find.textContaining('บิล ${baht(a.price)} ยังอยู่ในตะกร้า'),
        findsOneWidget,
      );
      await press(tester, 'ตกลง');
      expect(find.byType(PaymentStep), findsOneWidget);
      expect(bill(), [a.id]);
      await confirmPayment(tester);
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(server.totals, [a.price.toStringAsFixed(2)]);
      expect(server.sentPairs, hasLength(2));
    });
  });

  testWidgets('surely not recorded, after a refresh: given back as a parked '
      'bill', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      clock = clock.add(ApiSalesRepository.notRunningAfter);
      await load(tester);
      expect(find.textContaining('ไว้ใน "บิลที่พัก" แล้ว'), findsOneWidget);
      final row = (await ParkedRepository(db).getParked()).single;
      expect(row.payload, contains(a.id));
      expect(banner, findsNothing);

      await press(tester, 'ตกลง');
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResume(row);
      await wait(tester);
      expect(bill(), [a.id]);
      expect(cart.subtotal, a.price);
    });
  });

  testWidgets('recorded and voided since: said so, and it can be sold again', (
    tester,
  ) async {
    await run(tester, () async {
      server.nextPost = (req) {
        final answer = server.commitThen504(req);
        server.bills.values.single['voided'] = true;
        return answer;
      };
      await sell(tester, a);
      expect(find.textContaining('ถูกยกเลิกแล้ว'), findsOneWidget);
      expect(find.textContaining('ไม่ได้บันทึก'), findsNothing);
      expect(bill(), [a.id]);
    });
  });

  testWidgets('another tab ended it and nobody here can tell how: never '
      '"not recorded"', (tester) async {
    await run(tester, () async {
      final answer = Completer<void>();
      server
        ..nextPost = lost
        ..onGet = (_) async {
          await answer.future;
          return FakeSalesServer.error(401, 'UNAUTHORIZED');
        };
      await sell(tester, a);
      await db.delete(db.appMeta).go();
      answer.complete();
      await wait(tester);
      expect(dialog, findsOneWidget);
      await press(tester, 'ตรวจสอบอีกครั้ง');
      expect(find.textContaining('ในอีกแท็บหนึ่ง'), findsOneWidget);
      expect(find.textContaining('ขายใหม่ได้'), findsNothing);
      expect(await ParkedRepository(db).getParked(), isEmpty);
    });
  });

  testWidgets('the screen was left during the save: asked on coming back', (
    tester,
  ) async {
    await run(tester, () async {
      final answer = Completer<http.Response>();
      server.nextPost = (req) {
        server.post(req);
        return answer.future;
      };
      await sell(tester, a);
      onSellScreen.value = false;
      await wait(tester);
      answer.complete(http.Response('', 504));
      await wait(tester);
      onSellScreen.value = true;
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(cart.state, isEmpty);
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  testWidgets('the screen goes away while a put-off bill is asked about, and it '
      'was not recorded: it is given back, and said', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      clock = clock.add(ApiSalesRepository.notRunningAfter);
      final answer = Completer<void>();
      server.onGet = (_) async {
        await answer.future;
        return FakeSalesServer.error(404, 'SALE_NOT_FOUND');
      };
      await press(tester, 'ตรวจสอบบิล');
      onSellScreen.value = false;
      await wait(tester);
      answer.complete();
      await wait(tester);
      expect(await ParkedRepository(db).getParked(), hasLength(1));
      onSellScreen.value = true;
      await wait(tester);
      expect(find.textContaining('ไว้ใน "บิลที่พัก" แล้ว'), findsOneWidget);
    });
  });

  testWidgets('the screen goes away while it is asked, and the bill is found: '
      'it does not stay in the cart', (tester) async {
    await run(tester, () async {
      final answer = Completer<void>();
      server
        ..nextPost = server.commitThen504
        ..onGet = (req) async {
          await answer.future;
          server.onGet = null;
          return server.handle(req);
        };
      await sell(tester, a);
      expect(dialog, findsOneWidget);
      onSellScreen.value = false;
      await wait(tester);
      answer.complete();
      await wait(tester);
      expect(cart.state, isEmpty);
    });
  });
}
