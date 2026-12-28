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
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/presentation/blocs/cart_cubit.dart';
import 'package:srisurart_pos/presentation/blocs/pending_quote_cubit.dart';
import 'package:srisurart_pos/presentation/repositories/repository_providers.dart';
import 'package:srisurart_pos/presentation/screens/checkout_screen.dart';
import 'package:srisurart_pos/presentation/widgets/low_stock_alert.dart';

import 'pull_sync_test.dart' show InMemoryTokenStorage;
import 'support/checkout_actions.dart';

const _t0 = '2026-09-20T10:00:00.000Z';

Map<String, dynamic> _wire(int i, {int stock = 5, String price = '10.00'}) => {
  'id': 'p$i',
  'partNo': 'PN-$i',
  'name': 'part $i',
  'nameTH': 'อะไหล่ $i',
  'category': 'เบรก',
  'price': price,
  'cost': '5.00',
  'stock': stock,
  'minStock': 0,
  'updatedAt': _t0,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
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

  /// Set: the mechanics wait for this one as well.
  Completer<void>? mechanicsAnswer;

  Future<void> run(
    WidgetTester tester,
    Future<void> Function() body, {
    int local = 40,
    Map<int, int> stock = const {},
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
    final client = ApiClient(
      baseUrl: 'http://test',
      tokenStorage: InMemoryTokenStorage(),
      httpClient: MockClient((req) async {
        final list = req.url.pathSegments.last;
        asked.add(list);
        await answer.future;
        if (list == 'mechanics') await mechanicsAnswer?.future;
        final rows = req.url.queryParameters['afterId'] == null
            ? server[list] ?? const []
            : const <Map<String, dynamic>>[];
        return http.Response(
          jsonEncode({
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
            child: const MaterialApp(home: Scaffold(body: CheckoutScreen())),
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
      expect(find.widgetWithText(ChoiceChip, 'เบรก'), findsOneWidget);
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
      expect(cart.state.single.price, 10);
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
      await tester.tap(find.byKey(const Key('mechanic-chip-clear')));
      await wait(tester);
      answer.complete();
      await wait(tester);
      expect(find.textContaining('ช่างชัย'), findsNothing);
    });
  });

  testWidgets('a staged quote still waits for the server', (tester) async {
    await run(tester, () async {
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
}
