// The sell screen on the API build shows what is on the device while the server is
// still being asked, and takes over the answer in place.

import 'dart:async';
import 'dart:convert';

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
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/parked_repository.dart';
import 'package:srisurart_pos/data/repositories/products_repository.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/page_controls.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_bill_pane.dart';
import 'package:srisurart_pos/presentation/widgets/checkout_product_pane.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';
import 'package:srisurart_pos/presentation/widgets/payment_step.dart';
import 'package:srisurart_pos/presentation/widgets/receipt_view.dart';

import 'pull_sync_test.dart' show InMemoryTokenStorage;
import 'support/checkout_actions.dart';
import 'support/fake_sales_server.dart';
import 'support/real_fonts.dart';

const _t0 = '2026-09-20T10:00:00.000Z';
const perPage = 200;

Map<String, dynamic> _wire(
  int i, {
  int stock = 5,
  String price = '10.00',
  String cost = '5.00',
  bool deleted = false,
}) => {
  'id': 'p$i',
  'partNo': 'PN-$i',
  'name': 'part $i',
  'nameTH': 'อะไหล่ $i',
  'category': 'เบรก',
  'price': price,
  'cost': cost,
  'stock': stock,
  'minStock': 0,
  'updatedAt': _t0,
  'deletedAt': deleted ? _t0 : null,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadRealFonts(); // how many chips fit the row
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    lowStockShownThisSession = true;
  });

  late AppDatabase db;
  late CartCubit cart;
  late PendingQuoteCubit quotes;

  /// Every list waits for [answer], then gives what is in [server].
  late Completer<void> answer;
  late Map<String, List<Map<String, dynamic>>> server;
  late List<String> asked;

  late ValueNotifier<bool> onSellScreen;

  /// Set: the products are refused with this status from this page on.
  ({int page, int status})? refuseProducts;

  /// Set: the mechanics wait for this one as well.
  Completer<void>? mechanicsAnswer;

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() body, {
    int local = 40,
    Map<int, int> stock = const {},
    Duration timeout = ApiClient.defaultReadTimeout,
  }) async {
    tester.view.physicalSize = const Size(1210, 834);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    cart = CartCubit();
    addTearDown(cart.close);
    quotes = PendingQuoteCubit();
    addTearDown(quotes.close);
    answer = Completer();
    server = {};
    asked = [];
    mechanicsAnswer = null;
    refuseProducts = null;
    onSellScreen = ValueNotifier(true);
    final client = ApiClient(
      readTimeout: timeout,
      baseUrl: 'http://test',
      tokenStorage: InMemoryTokenStorage(),
      httpClient: MockClient((req) async {
        final list = req.url.pathSegments.last;
        asked.add(list);
        await answer.future;
        if (req.method == 'POST') return FakeSalesServer().handle(req);
        if (list == 'mechanics') await mechanicsAnswer?.future;
        final all = server[list] ?? const <Map<String, dynamic>>[];
        final after = req.url.queryParameters['afterId'];
        final from = all.indexWhere((r) => r['id'] == after) + 1;
        final refuse = refuseProducts;
        if (list == 'products' &&
            refuse != null &&
            from >= refuse.page * perPage) {
          return http.Response(
            '{}',
            refuse.status,
            headers: {'retry-after': '30'},
          );
        }
        final rows = all.skip(from).take(perPage).toList();
        return http.Response(
          jsonEncode({
            'status': 'success',
            'data': list == 'settings'
                ? {'shopName': 'ร้านจากเซิร์ฟเวอร์'}
                : rows,
            'meta': {
              'nextCursor': rows.isEmpty
                  ? null
                  : {'updatedSince': _t0, 'afterId': rows.last['id']},
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    await tester.runAsync(() async {
      await db.delete(db.products).go();
      await db.delete(db.customers).go();
      await db.delete(db.mechanics).go();
      for (var i = 0; i < local; i++) {
        await db
            .into(db.products)
            .insert(
              ProductsCompanion.insert(
                id: 'p$i',
                partNo: 'PN-$i',
                name: 'part $i',
                nameTH: 'อะไหล่ $i',
                category: 'เบรก',
                brand: '',
                price: 10,
                cost: 5,
                stock: stock[i] ?? 5,
                minStock: 0,
              ),
            );
      }
      await db
          .into(db.mechanics)
          .insert(
            MechanicsCompanion.insert(
              id: 'm1',
              code: 'M001',
              name: 'Chai',
              nameTH: const Value('ช่างชัย'),
              createdAt: '2026-09-01',
              creditLimit: const Value(1000),
              creditBalance: const Value(100),
            ),
          );
      await tester.pumpWidget(
        MultiRepositoryProvider(
          providers: repositoryProviders(
            db,
            apiClient: client,
            syncFacade: const NullSyncFacade(),
            useApi: true,
          ),
          child: MultiBlocProvider(
            providers: [
              BlocProvider<PendingQuoteCubit>.value(value: quotes),
              BlocProvider<CartCubit>.value(value: cart),
            ],
            child: MaterialApp(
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
      await body();
      if (!answer.isCompleted) answer.complete();
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
  }

  /// Not pumpAndSettle: a spinner may be the right thing to see.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> scan(WidgetTester tester, String code) async {
    await tester.enterText(checkoutSearch, code);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await wait(tester);
  }

  final notFound = find.textContaining('ไม่พบรหัส');

  testWidgets('the server hangs: products and categories are there', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      expect(asked, contains('products'));
      expect(find.text('PN-0'), findsOneWidget);
      expect(find.widgetWithText(PageChip, 'เบรก'), findsOneWidget);
    });
  });

  testWidgets('an empty device shows loading, not "no products"', (
    tester,
  ) async {
    await run(tester, local: 0, () async {
      await wait(tester);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('ไม่พบสินค้า'), findsNothing);
      server['products'] = [_wire(1)];
      answer.complete();
      await wait(tester);
      expect(find.text('PN-1'), findsOneWidget);
    });
  });

  testWidgets('the answer changes the cards; cart, search and scroll stay', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      expect(cart.state.single.partNo, 'PN-3');
      await tester.enterText(checkoutSearch, 'part');
      await wait(tester);
      await tester.drag(find.byType(GridView), const Offset(0, -700));
      await wait(tester);
      ScrollPosition at() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(GridView),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      final before = at().pixels;
      expect(before, greaterThan(0));

      server['products'] = [
        for (var i = 0; i < 41; i++) _wire(i, stock: 77, price: '12.00'),
      ];
      answer.complete();
      await wait(tester);
      expect(find.textContaining('77'), findsWidgets);
      expect(at().pixels, before);
      expect(tester.widget<TextField>(checkoutSearch).controller!.text, 'part');
      expect(cart.state.single.qty, 1);
      // Put on the bill before the answer: at the price of the server.
      expect(cart.state.single.price, 12);
    });
  });

  testWidgets('a scan of a part that is not here yet waits for the server', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-99');
      expect(notFound, findsNothing);
      expect(cart.state, isEmpty);

      // One that is here does not queue behind it, by scan or by tap.
      await scan(tester, 'PN-1');
      expect([for (final l in cart.state) l.partNo], ['PN-1']);
      await tester.tap(find.text('PN-0'));
      await wait(tester);
      expect([for (final l in cart.state) l.partNo], ['PN-1', 'PN-0']);

      server['products'] = [_wire(99)];
      answer.complete();
      await wait(tester);
      expect(notFound, findsNothing);
      expect([for (final l in cart.state) l.partNo], ['PN-1', 'PN-0', 'PN-99']);
    });
  });

  testWidgets('a part nobody has is said once the server has answered', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'NOPE');
      expect(notFound, findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      answer.complete();
      await wait(tester);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(notFound, findsOneWidget);
      await tester.tap(find.text('ตกลง'));
      await wait(tester);
    });
  });

  testWidgets('sold out here, stocked on the server: the scan waits, too', (
    tester,
  ) async {
    await run(tester, stock: {2: 0}, () async {
      await wait(tester);
      await scan(tester, 'PN-2');
      expect(find.textContaining('เหลือเพียง'), findsNothing);
      server['products'] = [_wire(2, stock: 8)];
      answer.complete();
      await wait(tester);
      expect(cart.state.single.partNo, 'PN-2');
    });
  });

  testWidgets('the mechanic picker lists who is here, then whoever is new; the '
      'one picked early gets the balance of the server', (tester) async {
    await run(tester, () async {
      await wait(tester);
      server['mechanics'] = [
        {
          'id': 'm1',
          'code': 'M001',
          'name': 'Chai',
          'nameTH': 'ช่างชัย',
          'createdAt': '2026-09-01',
          'creditLimit': '1000.00',
          'creditBalance': '950.00',
          'updatedAt': _t0,
        },
        {
          'id': 'm2',
          'code': 'M002',
          'name': 'New',
          'nameTH': 'ช่างใหม่',
          'createdAt': '2026-09-01',
          'updatedAt': _t0,
        },
      ];
      final pick = find.byKey(const Key('pick-mechanic'));
      final search = find.widgetWithText(
        TextField,
        'ค้นหาช่าง / ชื่อเล่น / เบอร์…',
      );
      await tester.tap(pick);
      await wait(tester);
      expect(find.widgetWithText(ListTile, 'ช่างชัย'), findsOneWidget);
      // Nobody by that name here: not "ไม่พบช่าง" while the server is asked.
      await tester.enterText(search, 'ช่างใหม่');
      await wait(tester);
      expect(find.textContaining('ไม่พบช่าง'), findsNothing);
      await tester.enterText(search, '');
      await wait(tester);
      await tester.tap(find.widgetWithText(ListTile, 'ช่างชัย'));
      await wait(tester);
      expect(find.textContaining('ช่างชัย'), findsOneWidget);

      answer.complete();
      await wait(tester);
      cart.add((await db.select(db.products).get()).first);
      await wait(tester);
      // What the credit limit is checked against.
      await openPayment(tester);
      await tester.tap(find.byKey(const ValueKey('pay-method-credit')));
      await wait(tester);
      expect(find.text('฿950'), findsOneWidget);
    });
  });

  group('the pull of the sell screen is over, and the device knows more', () {
    final pickMechanic = find.byKey(const Key('pick-mechanic'));
    final pickCustomer = find.byKey(const Key('pick-customer'));

    // What a reconnect brings into Drift while the screen stays open.
    Future<void> newCustomer() => db
        .into(db.customers)
        .insert(
          CustomersCompanion.insert(
            id: 'c9',
            code: 'CUS009',
            name: 'Late',
            nameTH: 'ลูกค้ามาใหม่',
            createdAt: '2026-09-01',
          ),
        );

    testWidgets('someone new stays in the picker, and on the bill', (
      tester,
    ) async {
      await run(tester, () async {
        answer.complete();
        await wait(tester);
        await newCustomer();
        await tester.tap(pickCustomer);
        await wait(tester);
        await tester.tap(find.widgetWithText(ListTile, 'ลูกค้ามาใหม่'));
        await wait(tester);
        expect(find.textContaining('ลูกค้ามาใหม่'), findsOneWidget);
      });
    });

    testWidgets('someone new stays on the bill when the mechanics come later', (
      tester,
    ) async {
      await run(tester, () async {
        mechanicsAnswer = Completer();
        answer.complete();
        await wait(tester);
        await newCustomer();
        await tester.tap(pickCustomer);
        await wait(tester);
        await tester.tap(find.widgetWithText(ListTile, 'ลูกค้ามาใหม่'));
        await wait(tester);
        mechanicsAnswer!.complete();
        await wait(tester);
        expect(find.textContaining('ลูกค้ามาใหม่'), findsOneWidget);
      });
    });

    testWidgets('a newer credit balance is kept', (tester) async {
      await run(tester, () async {
        answer.complete();
        await wait(tester);
        await (db.update(db.mechanics)..where((t) => t.id.equals('m1'))).write(
          const MechanicsCompanion(creditBalance: Value(700)),
        );
        await tester.tap(pickMechanic);
        await wait(tester);
        await tester.tap(find.widgetWithText(ListTile, 'ช่างชัย'));
        await wait(tester);
        cart.add((await db.select(db.products).get()).first);
        await wait(tester);
        await openPayment(tester);
        await tester.tap(find.byKey(const ValueKey('pay-method-credit')));
        await wait(tester);
        expect(find.text('฿700'), findsOneWidget);
      });
    });
  });

  testWidgets(
    'a mechanic picked early who is deleted on the server is taken off '
    'the bill',
    (tester) async {
      await run(tester, () async {
        await wait(tester);
        await tester.tap(find.byKey(const Key('pick-mechanic')));
        await wait(tester);
        await tester.tap(find.widgetWithText(ListTile, 'ช่างชัย'));
        await wait(tester);
        expect(find.textContaining('ช่างชัย'), findsOneWidget);
        server['mechanics'] = [
          {
            'id': 'm1',
            'code': 'M001',
            'name': 'Chai',
            'nameTH': 'ช่างชัย',
            'createdAt': '2026-09-01',
            'updatedAt': _t0,
            'deletedAt': _t0,
          },
        ];
        answer.complete();
        await wait(tester);
        expect(find.textContaining('ช่างชัย'), findsNothing);
      });
    },
  );

  testWidgets('a mechanic taken off, or changed, while the server is asked '
      'does not come back', (tester) async {
    await run(tester, () async {
      await db
          .into(db.mechanics)
          .insert(
            MechanicsCompanion.insert(
              id: 'm2',
              code: 'M002',
              name: 'Dam',
              nameTH: const Value('ช่างดำ'),
              createdAt: '2026-09-01',
            ),
          );
      await wait(tester);
      Future<void> choose(String name) async {
        await tester.tap(find.byKey(const Key('pick-mechanic')));
        await wait(tester);
        await tester.tap(find.widgetWithText(ListTile, name));
        await wait(tester);
      }

      Future<void> clear() async {
        await tester.tap(find.byKey(const Key('mechanic-change')));
      await wait(tester);
      await tester.tap(find.byKey(const Key('mechanic-chip-clear')));
        await wait(tester);
      }

      await choose('ช่างชัย');
      await clear();
      await choose('ช่างดำ');
      answer.complete();
      await wait(tester);
      expect(find.textContaining('ช่างดำ'), findsOneWidget);
      expect(find.textContaining('ช่างชัย'), findsNothing);
    });
  });

  testWidgets('a mechanic only taken off meanwhile stays off', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await tester.tap(find.byKey(const Key('pick-mechanic')));
      await wait(tester);
      await tester.tap(find.widgetWithText(ListTile, 'ช่างชัย'));
      await wait(tester);
      await tester.tap(find.byKey(const Key('mechanic-change')));
      await wait(tester);
      await tester.tap(find.byKey(const Key('mechanic-chip-clear')));
      await wait(tester);
      answer.complete();
      await wait(tester);
      expect(find.textContaining('ช่างชัย'), findsNothing);
    });
  });

  /// Two of p1 at 10.
  void stageQuote() {
    final now = DateTime.now();
    quotes.set(
      QuoteWithItems(
        QuoteRow(
          id: 'q1',
          quoteNo: 'QT-1',
          status: 'open',
          date: now,
          validUntil: now.add(const Duration(days: 3)),
          total: 20,
        ),
        const [
          QuoteItemRow(
            rowId: 1,
            quoteId: 'q1',
            productId: 'p1',
            name: 'part 1',
            qty: 2,
            price: 10,
          ),
        ],
      ),
    );
  }

  testWidgets('a staged quote still waits for the server', (tester) async {
    await run(tester, () async {
      stageQuote();
      await wait(tester);
      expect(cart.state, isEmpty);
      server['products'] = [_wire(1, stock: 1)];
      answer.complete();
      await wait(tester);
      expect(
        cart.state.single.qty,
        1,
        reason: 'cut to the stock of the server',
      );
    });
  });

  testWidgets('opening it asks for the settings and the QR accounts, and not '
      'for the bills', (tester) async {
    await run(tester, () async {
      answer.complete();
      await wait(tester);
      expect(asked, containsAll(['settings', 'payment-accounts']));
      expect(asked, isNot(contains('sales')));
      expect(asked, isNot(contains('returns')));
    });
  });

  // Whoever adds one here lets every customer wait for it.
  testWidgets('opening it, coming back to it and selling: how many requests', (
    tester,
  ) async {
    await run(tester, () async {
      await ShiftsRepository(db).openShift(500);
      answer.complete();
      await wait(tester);
      const lists = [
        'products', 'categories', 'customers', 'mechanics', 'settings',
        'payment-accounts',
      ];
      expect(asked, unorderedEquals(lists));
      asked.clear();
      onSellScreen.value = false;
      await wait(tester);
      onSellScreen.value = true;
      await wait(tester);
      expect(asked, unorderedEquals(lists));
      asked.clear();
      await scan(tester, 'PN-3');
      expect(asked, isEmpty, reason: 'a scan');
      await openPayment(tester, PaymentMethod.qr);
      await tester.tap(paymentConfirm);
      await wait(tester);
      expect(find.byType(ReceiptView), findsOneWidget);
      expect(
        asked,
        unorderedEquals([
          'payment-accounts', 'sales', // then what the sale has changed
          'products', 'customers', 'mechanics', 'settings',
        ]),
      );
    });
  });

  // ── A bill that is begun before the server has answered ──

  final paying = find.byType(PaymentStep);
  final notice = find.byKey(const Key('checkout-warning'));
  Finder said(String text) =>
      find.descendant(of: notice, matching: find.textContaining(text));

  Future<void> pay(WidgetTester tester) async {
    await tester.tap(checkoutPay, warnIfMissed: false);
    await wait(tester);
  }

  Future<void> answerWith(
    WidgetTester tester,
    List<Map<String, dynamic>> products,
  ) async {
    server['products'] = products;
    answer.complete();
    await wait(tester);
  }

  List<(String?, int, double)> bill() => [
    for (final l in cart.state) (l.partNo, l.qty, l.price),
  ];

  Future<void> closeDialog(WidgetTester tester) async {
    await tester.tap(find.text('ตกลง'));
    await wait(tester);
  }

  for (final (name, price, baht) in [
    ('up', 12.0, '฿12'),
    ('down', 8.5, '฿8.5'),
  ]) {
    testWidgets('price $name on the server: the bill takes it and says so, and '
        'payment waits for a second press', (tester) async {
      await run(tester, () async {
        await wait(tester);
        await scan(tester, 'PN-3');
        await pay(tester);
        expect(paying, findsNothing);
        await answerWith(tester, [
          _wire(3, price: price.toStringAsFixed(2), cost: '6.00'),
        ]);
        final line = cart.state.single;
        expect((line.price, line.originalPrice, line.cost), (price, price, 6));
        expect(line.overridden, isFalse);
        expect(said('อะไหล่ 3'), findsOneWidget);
        expect(said('฿10'), findsOneWidget);
        expect(said(baht), findsOneWidget);
        expect(paying, findsNothing);
        await pay(tester);
        expect(paying, findsOneWidget);
        expect(tester.widget<PaymentStep>(paying).total, price);
      });
    });
  }

  testWidgets('a price changed by hand stays; reset, it is the price of the '
      'server', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      cart.setPrice('p3', 11);
      await pay(tester);
      await answerWith(tester, [_wire(3, price: '12.00')]);
      expect(
        (cart.state.single.price, cart.state.single.originalPrice),
        (11, 10),
      );
      expect(notice, findsNothing);
      expect(paying, findsOneWidget);
      await tester.tap(find.text('กลับ'));
      await wait(tester);
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResetPrice(cart.state.single);
      await wait(tester);
      expect(
        (cart.state.single.price, cart.state.single.originalPrice),
        (12, 12),
      );
      expect(said('฿12'), findsOneWidget);
    });
  });

  testWidgets('the line of a quote keeps its price', (tester) async {
    await run(tester, () async {
      // Loaded earlier; the screen was left and opened again.
      cart.setLines(const [
        CartLine(
          productId: 'p3',
          partNo: 'PN-3',
          name: 'part 3',
          price: 10,
          originalPrice: 10,
          cost: 5,
          qty: 1,
        ),
      ], quoteId: 'q1');
      await wait(tester);
      await scan(tester, 'PN-3'); // one more, at the price of the quote
      await pay(tester);
      await answerWith(tester, [_wire(3, price: '12.00')]);
      expect(bill(), [('PN-3', 2, 10)]);
      expect(cart.quoteId, 'q1');
      expect(paying, findsOneWidget);
    });
  });

  testWidgets('a parked bill recalled meanwhile keeps its price', (
    tester,
  ) async {
    await run(tester, () async {
      await ParkedRepository(db).parkSale(
        const ParkedInput(
          items: [],
          extra: {
            'lines': [
              {
                'productId': 'p3',
                'partNo': 'PN-3',
                'name': 'part 3',
                'price': 10,
                'originalPrice': 10,
                'cost': 5,
                'qty': 1,
              },
            ],
          },
        ),
      );
      await wait(tester);
      final row = (await ParkedRepository(db).getParked()).single;
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResume(row);
      await wait(tester);
      await answerWith(tester, [_wire(3, price: '12.00')]);
      expect(bill(), [('PN-3', 1, 10)]);
      expect(notice, findsNothing);
    });
  });

  testWidgets('the same part scanned before and held until the answer: one '
      'line, one price', (tester) async {
    await run(tester, stock: {3: 1}, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-3');
      expect(bill(), [('PN-3', 1, 10)]);
      await answerWith(tester, [_wire(3, price: '12.00')]);
      expect(bill(), [('PN-3', 2, 12)]);
      expect(said('฿12'), findsOneWidget);
      await scan(tester, 'PN-3');
      expect(bill(), [('PN-3', 3, 12)]);
    });
  });

  testWidgets('a part deleted on the server leaves the bill, and it is said', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-4');
      await pay(tester);
      await answerWith(tester, [_wire(3, deleted: true)]);
      expect(bill(), [('PN-4', 1, 10)]);
      expect(said('อะไหล่ 3: ไม่พบในสต็อกแล้ว'), findsOneWidget);
      expect(paying, findsNothing);
    });
  });

  testWidgets('pay reacts at once, and opens by itself when nothing changed', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await tester.tap(checkoutPay);
      await tester.pump();
      expect(
        find.descendant(
          of: checkoutPay,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      await pay(tester); // nobody waits for a second one
      await pay(tester);
      expect(paying, findsNothing);
      await answerWith(tester, [_wire(3)]);
      expect(paying, findsOneWidget);
      expect(notice, findsNothing);
      await tester.tap(find.text('กลับ'));
      await wait(tester);
      expect(paying, findsNothing, reason: 'opened once');
    });
  });

  testWidgets('the server hangs: payment opens with what is on the device', (
    tester,
  ) async {
    await run(tester, timeout: const Duration(milliseconds: 1500), () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await pay(tester);
      expect(paying, findsNothing);
      for (var i = 0; i < 12 && paying.evaluate().isEmpty; i++) {
        await wait(tester);
      }
      expect(paying, findsOneWidget);
      expect(bill(), [('PN-3', 1, 10)]);
    });
  });

  testWidgets('a held scan that is found goes on this bill before payment', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      await answerWith(tester, [_wire(99, price: '20.00')]);
      expect(bill(), [('PN-3', 1, 10), ('PN-99', 1, 20)]);
      expect(paying, findsNothing);
      expect(said('อะไหล่ 99'), findsOneWidget);
      expect(said('฿30'), findsOneWidget);
      await pay(tester);
      expect(tester.widget<PaymentStep>(paying).total, 30);
    });
  });

  testWidgets('a new price and a held part are both said', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      await answerWith(tester, [_wire(3, price: '12.00'), _wire(99)]);
      expect(said('อะไหล่ 3'), findsOneWidget);
      expect(said('อะไหล่ 99'), findsOneWidget);
      expect(paying, findsNothing);
    });
  });

  testWidgets('a held scan that nobody has stops the payment', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'NOPE');
      await pay(tester);
      await answerWith(tester, const []);
      expect(notFound, findsOneWidget);
      expect(paying, findsNothing);
      await closeDialog(tester);
      await pay(tester);
      expect(paying, findsOneWidget);
    });
  });

  testWidgets('a held scan that is sold out stops the payment', (tester) async {
    await run(tester, stock: {2: 0}, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-2');
      await pay(tester);
      await answerWith(tester, [_wire(2, stock: 0)]);
      expect(bill(), [('PN-3', 1, 10)]);
      expect(said('เหลือเพียง 0'), findsOneWidget);
      expect(paying, findsNothing);
    });
  });

  testWidgets('the bill is changed while payment waits: pay again', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await pay(tester);
      await scan(tester, 'PN-4');
      await answerWith(tester, const []);
      expect(paying, findsNothing);
      await pay(tester);
      expect(tester.widget<PaymentStep>(paying).total, 20);
    });
  });

  testWidgets('parked meanwhile: the held scan is said and not on the next '
      'bill; recalled, the bill has the new price', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      await tester.tap(find.text('พักบิล'));
      await wait(tester);
      expect(cart.state, isEmpty);
      expect(find.textContaining('ยังไม่ได้เพิ่ม: PN-99'), findsOneWidget);
      await closeDialog(tester);
      await answerWith(tester, [_wire(3, price: '12.00'), _wire(99)]);
      expect(cart.state, isEmpty);
      expect(paying, findsNothing);
      final row = (await ParkedRepository(db).getParked()).single;
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResume(row);
      await wait(tester);
      expect(bill(), [('PN-3', 1, 12)]);
      expect(said('฿12'), findsOneWidget);
    });
  });

  testWidgets('cleared meanwhile: nothing of it is on the next bill', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      tester.widget<CheckoutBillPane>(find.byType(CheckoutBillPane)).onClear();
      await wait(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'ล้างรายการ'));
      await wait(tester);
      expect(cart.state, isEmpty);
      await answerWith(tester, [_wire(99)]);
      expect(cart.state, isEmpty);
      expect(paying, findsNothing);
    });
  });

  testWidgets('another bill is recalled meanwhile: the held scan is said, and '
      'not on that one', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await tester.tap(find.text('พักบิล'));
      await wait(tester);
      await scan(tester, 'PN-4');
      await scan(tester, 'PN-99');
      final row = (await ParkedRepository(db).getParked()).single;
      tester
          .widget<CheckoutBillPane>(find.byType(CheckoutBillPane))
          .onResume(row);
      await wait(tester);
      await answerWith(tester, [_wire(99)]);
      expect(bill(), [('PN-3', 1, 10)]);
      expect(find.textContaining('ยังไม่ได้เพิ่ม: PN-99'), findsOneWidget);
      await closeDialog(tester);
    });
  });

  testWidgets('a quote takes the place of the bill meanwhile: the held scan is '
      'said, and not on the quote', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      stageQuote();
      await answerWith(tester, [_wire(99)]);
      expect(bill(), [('PN-1', 2, 10)]);
      expect(find.textContaining('ยังไม่ได้เพิ่ม: PN-99'), findsOneWidget);
      await closeDialog(tester);
    });
  });

  testWidgets('left meanwhile: back on the same bill, with the price and the '
      'part of the server; payment is asked for again', (tester) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      onSellScreen.value = false;
      await wait(tester);
      await answerWith(tester, [_wire(3, price: '12.00'), _wire(99)]);
      expect(bill(), [('PN-3', 1, 10)]);
      onSellScreen.value = true;
      await wait(tester);
      expect(bill(), [('PN-3', 1, 12), ('PN-99', 1, 10)]);
      expect(said('฿12'), findsOneWidget);
      expect(paying, findsNothing);
    });
  });

  testWidgets('signed out meanwhile: nothing is left for the next person', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      await scan(tester, 'PN-99');
      await pay(tester);
      cart.signedOut();
      await wait(tester);
      await answerWith(tester, [_wire(3, price: '12.00'), _wire(99)]);
      expect(cart.state, isEmpty);
      expect(notice, findsNothing);
      expect(paying, findsNothing);
    });
  });

  group('the first load of the products failed', () {
    // As the next good probe does it (repository_providers.dart).
    Future<void> tryAgain(WidgetTester tester) async {
      final screen = tester.element(find.byType(CheckoutScreen));
      unawaited(screen.read<ProductsRepository>().getAll());
      await wait(tester);
    }

    testWidgets('a part put on the bill while it is tried again takes the price '
        'of the server, and that is said', (tester) async {
      await run(tester, () async {
        refuseProducts = (page: 0, status: 503);
        answer.complete();
        await wait(tester);
        await scan(tester, 'PN-3'); // before the second try
        answer = Completer(); // it is asked, and takes its time
        refuseProducts = null;
        await tryAgain(tester);
        await scan(tester, 'PN-4');
        expect(bill(), [('PN-3', 1, 10), ('PN-4', 1, 10)]);
        await answerWith(tester, [
          _wire(3, price: '12.00'),
          _wire(4, price: '15.00'),
        ]);
        expect(bill(), [('PN-3', 1, 12), ('PN-4', 1, 15)]);
        expect(said('฿12'), findsOneWidget);
        expect(said('฿15'), findsOneWidget);
        await scan(tester, 'PN-5');
        expect(cart.state.last.unchecked, isFalse);
      });
    });

    testWidgets('it stays failed: the bill can be paid, and keeps its mark', (
      tester,
    ) async {
      await run(tester, () async {
        refuseProducts = (page: 0, status: 503);
        answer.complete();
        await wait(tester);
        await scan(tester, 'PN-3');
        await pay(tester);
        expect(paying, findsOneWidget);
        expect(notice, findsNothing);
        expect(cart.state.single.unchecked, isTrue);
      });
    });

    testWidgets('a parked bill recalled without the server keeps its mark', (
      tester,
    ) async {
      await run(tester, () async {
        refuseProducts = (page: 0, status: 503);
        answer.complete();
        await wait(tester);
        await scan(tester, 'PN-3');
        final pane = find.byType(CheckoutBillPane);
        tester.widget<CheckoutBillPane>(pane).onPark();
        await wait(tester);
        expect(bill(), isEmpty);
        final row = (await ParkedRepository(db).getParked()).single;
        tester.widget<CheckoutBillPane>(pane).onResume(row);
        await wait(tester);
        expect(bill(), [('PN-3', 1, 10)]);
        refuseProducts = null;
        server['products'] = [_wire(3, price: '12.00')];
        await tryAgain(tester);
        expect(bill(), [('PN-3', 1, 12)]);
      });
    });

    testWidgets('it ended short and went on later: the open screen has the '
        'parts that came then', (tester) async {
      await run(tester, local: 0, () async {
        server['products'] = [for (var i = 0; i < 450; i++) _wire(i)];
        refuseProducts = (page: 1, status: 429);
        answer.complete();
        await wait(tester);
        await tester.enterText(checkoutSearch, 'PN-444');
        await wait(tester);
        expect(find.text('ไม่พบสินค้า'), findsNothing);
        expect(find.text('ไม่พบในรายการของเครื่องนี้'), findsOneWidget);
        await scan(tester, 'PN-444');
        expect(find.textContaining('ไม่พบรหัส: PN-444\n'), findsOneWidget);
        await tester.tap(find.text('ตกลง'));
        await wait(tester);
        await tester.enterText(checkoutSearch, 'PN-444');
        refuseProducts = null;
        await tryAgain(tester);
        expect(find.text('ไม่พบในรายการของเครื่องนี้'), findsNothing);
        expect(find.text('PN-444'), findsWidgets);
      });
    });

    testWidgets('an empty device: the list did not load, and the button asks '
        'again', (tester) async {
      await run(tester, local: 0, () async {
        server['products'] = [_wire(3)];
        refuseProducts = (page: 0, status: 502);
        answer.complete();
        await wait(tester);
        expect(find.text('ไม่พบสินค้า'), findsNothing);
        expect(find.text('โหลดรายการสินค้าไม่สำเร็จ'), findsOneWidget);
        refuseProducts = null;
        await tester.tap(find.byKey(const Key('not-loaded-retry')));
        await wait(tester);
        expect(find.text('โหลดรายการสินค้าไม่สำเร็จ'), findsNothing);
        expect(find.text('PN-3'), findsWidgets);
      });
    });
  });

  testWidgets('opening it asks once for the categories, however many', (
    tester,
  ) async {
    await run(tester, () async {
      server['categories'] = [
        for (var i = 0; i < 12; i++) {'id': 'k$i', 'name': 'หมวด $i'},
      ];
      answer.complete();
      await wait(tester);
      final pane = tester.widget<CheckoutProductPane>(
        find.byType(CheckoutProductPane),
      );
      expect(pane.categories, contains('หมวด 11'));
      expect(asked.where((a) => a == 'categories'), hasLength(1));
    });
  });

  testWidgets('no quote is made of prices that are not checked yet', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await scan(tester, 'PN-3');
      tester.widget<CheckoutBillPane>(find.byType(CheckoutBillPane)).onQuote();
      await wait(tester);
      expect(await db.select(db.quotes).get(), isEmpty);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(asked, isNot(contains('quotes')));
    });
  });

  testWidgets('a search that finds nothing yet is loading, not "no products"', (
    tester,
  ) async {
    await run(tester, () async {
      await wait(tester);
      await tester.enterText(checkoutSearch, 'ลูกปืน');
      await wait(tester);
      expect(find.text('ไม่พบสินค้า'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await answerWith(tester, const []);
      expect(find.text('ไม่พบสินค้า'), findsOneWidget);
    });
  });
}
