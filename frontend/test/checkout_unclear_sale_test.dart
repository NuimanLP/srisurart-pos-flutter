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
  late ApiSalesRepository till;
  late _Settings settings;
  late ProductRow a, b;
  late ValueNotifier<bool> onSellScreen;
  late Widget thisTab;

  final dialog = find.byKey(const Key('unclear-sale'));
  final banner = find.byKey(const Key('unclear-sale-banner'));

  /// Until nothing has moved for three rounds. While a request is held something
  /// may turn for ever: then 20 rounds.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0, quiet = 0; i < 20 && quiet < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      quiet = tester.binding.hasScheduledFrame ? 0 : quiet + 1;
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await wait(tester);
  }

  /// A page: a repository of its own on the same database.
  Widget tab(CartCubit cart) {
    till = ApiSalesRepository(
      api: ApiClient(
        baseUrl: 'http://server.test',
        httpClient: MockClient(server.handle),
      ),
      db: db,
      drift: SalesRepository(db),
    );
    final shown = onSellScreen;
    return MultiRepositoryProvider(
      key: UniqueKey(),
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
              valueListenable: shown,
              builder: (_, on, _) =>
                  on ? const CheckoutScreen() : const Text('ANOTHER PAGE'),
            ),
          ),
        ),
      ),
    );
  }

  /// A page load: a new cart, too.
  Future<void> load(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    cart = CartCubit();
    onSellScreen = ValueNotifier(true);
    settings = _Settings(db);
    thisTab = tab(cart);
    await tester.pumpWidget(thisTab);
    await wait(tester);
  }

  Future<void> run(WidgetTester tester, Future<void> Function() body) async {
    tester.view.physicalSize = const Size(1124, 766);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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

  /// The server cannot say what became of a bill either.
  Future<http.Response> down(http.Request _) async =>
      FakeSalesServer.error(500, 'INTERNAL');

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

  testWidgets('not recorded: found out at once, nobody is asked, and it is sold '
      'again', (tester) async {
    await run(tester, () async {
      server.nextPost = lost;
      await sell(tester, a);
      expect(dialog, findsNothing);
      expect(find.textContaining('ขายไม่สำเร็จ'), findsOneWidget);
      await press(tester, 'ตกลง');
      expect(bill(), [a.id]);
      expect(banner, findsNothing);
      await confirmPayment(tester);
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(server.sentPairs, hasLength(2));
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  // No clock has a say in it: this one jumps by hours between two answers.
  testWidgets("the server's clock jumps while the lost request still runs: it "
      'cannot become a second bill', (tester) async {
    await run(tester, () async {
      late http.Request held;
      server.nextPost = (req) async {
        held = req;
        return http.Response('', 504, headers: {
          'date': 'Sat, 26 Dec 2026 02:00:00 GMT',
        });
      };
      server.onSettle = (_) async => http.Response('', 504, headers: {
        'date': 'Sat, 26 Dec 2026 09:00:00 GMT',
      });
      await sell(tester, a);
      await press(tester, 'ตรวจสอบอีกครั้ง');
      expect(dialog, findsOneWidget); // hours later by that clock: still unclear

      server.onSettle = null;
      await press(tester, 'ตรวจสอบอีกครั้ง');
      await press(tester, 'ตกลง');
      await confirmPayment(tester);
      await wait(tester);
      expect(server.post(held).statusCode, 409);
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  testWidgets('nobody can say: sent again as it was, one bill', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      expect(dialog, findsOneWidget);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(cart.state, isEmpty);
      expect(server.sentPairs, hasLength(1));
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  testWidgets('1b: put off, it is out of the cart; settled later, the next bill '
      'is not touched', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      expect(cart.state, isEmpty);
      expect(banner, findsOneWidget);

      cart.add(b);
      await wait(tester);
      await press(tester, 'ตรวจสอบบิล');
      expect(dialog, findsOneWidget);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      await press(tester, 'บิลต่อไป');
      expect(bill(), [b.id]); // the other bill was not touched
      expect(find.textContaining('อย่าขายซ้ำ'), findsOneWidget);
      expect(banner, findsNothing);
      expect(server.totals, [a.price.toStringAsFixed(2)]);

      await openPayment(tester);
      expect(find.byType(PaymentStep), findsOneWidget);
    });
  });

  for (final same in [true, false]) {
    testWidgets('put off, then not recorded, with ${same ? 'the same' : 'other'} '
        'goods in the cart: parked, ${same ? 'and warned' : 'no warning'}', (
      tester,
    ) async {
      await run(tester, () async {
        server
          ..nextPost = lost
          ..onSettle = down;
        await sell(tester, a);
        await press(tester, 'ไว้ทีหลัง');
        cart.add(same ? a : b);
        await wait(tester);
        server.onSettle = null;
        await press(tester, 'ตรวจสอบบิล');
        expect(find.textContaining('ไว้ใน "บิลที่พัก" แล้ว'), findsOneWidget);
        expect(
          find.textContaining('อย่าขายซ้ำ'),
          same ? findsOneWidget : findsNothing,
        );
        expect(await ParkedRepository(db).getParked(), hasLength(1));
        expect(bill(), [same ? a.id : b.id]);
      });
    });
  }

  testWidgets('what is stored of it is damaged: it can be asked about, not sent '
      'again, and other sales go on', (tester) async {
    await run(tester, () async {
      server.onSettle = down;
      await db.into(db.appMeta).insert(
        AppMetaCompanion.insert(
          key: 'unclear_sale:x',
          value: '{"key":"k1","body":null}',
        ),
      );
      await load(tester);
      expect(dialog, findsOneWidget);
      expect(find.text('ส่งบิลเดิมอีกครั้ง'), findsNothing);
      await press(tester, 'ไว้ทีหลัง');
      expect(banner, findsOneWidget);
      await sell(tester, a);
      await press(tester, 'บิลต่อไป');
      server.onSettle = null;
      await press(tester, 'ตรวจสอบบิล');
      expect(find.textContaining('ระบบไม่ได้บันทึกบิลนี้'), findsOneWidget);
      await press(tester, 'ตกลง');
      expect(banner, findsNothing);
    });
  });

  testWidgets('put off, and the next customer buys the same goods: the first '
      'bill does not take the second one with it', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      cart.add(a);
      await wait(tester);
      await openPayment(tester);
      await wait(tester);
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      await press(tester, 'บิลต่อไป');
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
          server.onSettle = down;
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
          server.onSettle = null;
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
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      server.onSettle = null;
      await press(tester, 'ตรวจสอบอีกครั้ง');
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
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      server.onSettle = null;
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
        ..onSettle = (_) async {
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

  // Another tab, same database: it found out first, and this page's cart is
  // still full. The entry is gone, so only the attempt itself still tells.
  for (final how in ['recorded', 'voided', 'not recorded']) {
    for (final left in ['during the save', 'with the question open']) {
      testWidgets('another tab found it $how; this screen was left $left: the '
          'cart is not sold again', (tester) async {
        await run(tester, () async {
          late http.Request sent;
          final answer = Completer<http.Response>();
          server.onSettle = down;
          server.nextPost = (req) {
            sent = req;
            return answer.future;
          };
          await sell(tester, a);
          if (left == 'with the question open') {
            answer.complete(http.Response('', 504));
            await wait(tester);
            expect(dialog, findsOneWidget);
          }
          onSellScreen.value = false;
          await wait(tester);
          if (left == 'during the save') {
            answer.complete(http.Response('', 504));
            await wait(tester);
          } else {
            // What the router does when the session ends.
            tester.state<NavigatorState>(find.byType(Navigator)).popUntil(
              (r) => r.isFirst,
            );
            await wait(tester);
          }
          if (how != 'not recorded') server.post(sent);
          if (how == 'voided') server.bills.values.single['voided'] = true;

          server.onSettle = null;
          final here = onSellScreen;
          onSellScreen = ValueNotifier(true);
          final other = tab(CartCubit());
          await tester.pumpWidget(other);
          await wait(tester);
          await press(tester, how == 'recorded' ? 'บิลต่อไป' : 'ตกลง');
          final parked = how == 'recorded' ? 0 : 1;
          expect(await ParkedRepository(db).getParked(), hasLength(parked));

          expect(bill(), [a.id]); // this page's cart, as it was left
          here.value = true;
          await tester.pumpWidget(thisTab);
          await wait(tester);
          expect(find.textContaining('ขายไม่สำเร็จ'), findsNothing);
          if (how == 'recorded') {
            expect(find.byType(ReceiptView), findsOneWidget);
          } else {
            expect(find.textContaining('ในอีกแท็บหนึ่ง'), findsOneWidget);
            await press(tester, 'ไว้ทีหลัง');
          }
          expect(cart.state, isEmpty);
          expect(await ParkedRepository(db).getParked(), hasLength(parked));
          expect(server.posts, hasLength(1));
        });
      });
    }
  }

  testWidgets('the server never says: other goods are sold, the same are not, '
      'and the notice stays', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = server.commitThen504
        ..onSettle = down;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      await sell(tester, b);
      expect(find.byType(ReceiptView), findsOneWidget);
      await press(tester, 'บิลต่อไป');
      expect(server.bills, hasLength(2));

      cart.add(a);
      await wait(tester);
      await openPayment(tester);
      await wait(tester);
      expect(dialog, findsOneWidget);
      expect(find.byType(PaymentStep), findsNothing);
      await press(tester, 'ไว้ทีหลัง');
      expect(banner, findsOneWidget);
      expect(server.bills, hasLength(2));
    });
  });

  testWidgets('two such bills: the notice counts them, and asks about each', (
    tester,
  ) async {
    await run(tester, () async {
      server
        ..nextPost = server.commitThen504
        ..onSettle = down;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      server.nextPost = server.commitThen504;
      await sell(tester, b);
      await press(tester, 'ไว้ทีหลัง');
      expect(find.textContaining('(และอีก 1 บิล)'), findsOneWidget);

      server.onSettle = null;
      await press(tester, 'ตรวจสอบบิล');
      expect(find.textContaining('RC-1'), findsWidgets);
      await press(tester, 'บิลต่อไป');
      expect(find.textContaining('RC-2'), findsWidgets);
      await press(tester, 'บิลต่อไป');
      expect(banner, findsNothing);
      expect(server.bills, hasLength(2));
    });
  });

  testWidgets('the screen was left during the save: asked on coming back', (
    tester,
  ) async {
    await run(tester, () async {
      final answer = Completer<http.Response>();
      server.onSettle = down;
      server.nextPost = (req) {
        server.post(req);
        return answer.future;
      };
      await sell(tester, a);
      onSellScreen.value = false;
      await wait(tester);
      answer.complete(http.Response('', 504));
      await wait(tester);
      server.onSettle = null;
      onSellScreen.value = true;
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(cart.state, isEmpty);
      expect(server.totals, [a.price.toStringAsFixed(2)]);
    });
  });

  for (final early in [true, false]) {
    testWidgets('signed out while the server is asked by itself, and it was not '
        'recorded; the next person is there ${early ? 'before' : 'after'} the '
        'answer: told so, and the bill is parked', (tester) async {
      await run(tester, () async {
        final answer = Completer<void>();
        server
          ..nextPost = lost
          ..onSettle = (req) async {
            await answer.future;
            return server.settle(req);
          };
        await sell(tester, a);
        onSellScreen.value = false;
        await wait(tester);
        cart.signedOut();
        if (early) {
          onSellScreen.value = true;
          await wait(tester);
          expect(dialog, findsNothing);
          expect(banner, findsNothing);
        }
        answer.complete();
        await wait(tester);
        if (!early) {
          onSellScreen.value = true;
          await wait(tester);
        }
        expect(
          find.textContaining('ขายไม่สำเร็จ (บิล ${baht(a.price)})'),
          findsOneWidget,
        );
        expect(find.textContaining('ไว้ใน "บิลที่พัก" แล้ว'), findsOneWidget);
        expect(find.textContaining('ในอีกแท็บหนึ่ง'), findsNothing);
        await press(tester, 'ตกลง');
        expect(find.textContaining('พัก (1)'), findsOneWidget);
        expect(cart.state, isEmpty);
        expect(await ParkedRepository(db).getParked(), hasLength(1));
        expect(server.settles, hasLength(1));
      });
    });
  }

  testWidgets('signed out while the server is asked by itself, and it cannot '
      'say: the next person is asked, and nothing is parked', (tester) async {
    await run(tester, () async {
      final answer = Completer<void>();
      server
        ..nextPost = server.commitThen504
        ..onSettle = (req) async {
          await answer.future;
          return down(req);
        };
      await sell(tester, a);
      onSellScreen.value = false;
      await wait(tester);
      cart.signedOut();
      onSellScreen.value = true;
      await wait(tester);
      answer.complete();
      await wait(tester);
      expect(dialog, findsOneWidget);
      await press(tester, 'ไว้ทีหลัง');
      expect(banner, findsOneWidget);
      expect(await ParkedRepository(db).getParked(), isEmpty);
    });
  });

  testWidgets('"not recorded" was lost, and the bill is sent again: said once, '
      'without a word about keys', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = lost
        ..onSettle = (req) async {
          server.settle(req);
          return http.Response('', 504);
        };
      await sell(tester, a);
      server.onSettle = null;
      await press(tester, 'ส่งบิลเดิมอีกครั้ง');
      expect(find.textContaining('ระบบไม่ได้บันทึกบิลนี้'), findsOneWidget);
      expect(find.textContaining('ขายใหม่ได้'), findsOneWidget);
      expect(find.textContaining('คีย์'), findsNothing);
      expect(bill(), [a.id]);
    });
  });

  testWidgets('the screen goes away while a put-off bill is asked about, and it '
      'was not recorded: it is given back, and said', (tester) async {
    await run(tester, () async {
      server
        ..nextPost = lost
        ..onSettle = down;
      await sell(tester, a);
      await press(tester, 'ไว้ทีหลัง');
      final answer = Completer<void>();
      server.onSettle = (req) async {
        await answer.future;
        return server.settle(req);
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
        ..onSettle = (req) async {
          server.onSettle = (req) async {
            await answer.future;
            return server.settle(req);
          };
          return down(req);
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
