// The stock on the till is the server's, apart from what the till itself has not
// sent yet. A figure that was skipped or is out of date must not stay: nothing
// asks for that product again until it changes once more.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/repositories/mechanics_repository.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_returns_repository.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/api/api_wire.dart';
import 'package:srisurart_pos/data/repositories/api_customers_repository.dart';
import 'package:srisurart_pos/data/repositories/api_mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/repositories/api_purchase_orders_repository.dart';
import 'package:srisurart_pos/data/repositories/returns_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/services/doc_number_service.dart';
import 'package:srisurart_pos/data/sync/sync_service.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';

import '../pull_sync_test.dart' show InMemoryTokenStorage;
import '../support/till_server.dart';

void main() {
  late AppDatabase db;
  late TillServer server;
  late SyncService sync;
  late ApiProductsRepository products;
  late ApiCustomersRepository customers;
  late ApiMechanicsRepository mechanics;
  late ApiSalesRepository Function(AppDatabase) salesOf;
  late ApiSalesRepository sales;
  late ApiReturnsRepository returns;
  late ApiPurchaseOrdersRepository orders;
  late List<http.Request> asked;

  Future<void> pullAll() => Future.wait([
    products.syncFromServer(),
    customers.syncFromServer(),
    mechanics.syncFromServer(),
  ]);

  /// What the network does with a request, instead of letting it through.
  Future<http.Response> Function(http.Request)? net;

  setUp(() async {
    final period = DocNumberService.formatPeriod(DateTime.now());
    db = AppDatabase(NativeDatabase.memory());
    server = TillServer(period: period)
      ..addProduct('p1', stock: 10)
      ..addCustomer('c1')
      ..addMechanic('m1');
    asked = [];
    net = null;
    final wire = MockClient((req) async {
      asked.add(req);
      return net == null ? server.handle(req) : net!(req);
    });
    final storage = InMemoryTokenStorage();
    final api = ApiClient(
      baseUrl: 'http://server.test',
      tokenStorage: storage,
      httpClient: wire,
    );
    final numbers = DocNumberService(db: db);
    sync = SyncService(
      db: db,
      apiClient: api,
      tokenStorage: storage,
      httpClient: wire,
      autoStartHealthProbe: false,
      docNumberService: numbers,
      onPull: pullAll, // as repository_providers
    );
    products = ApiProductsRepository(db, api);
    customers = ApiCustomersRepository(db, api, syncService: sync);
    mechanics = ApiMechanicsRepository(db, api, syncService: sync);
    salesOf = (db) => ApiSalesRepository(
      api: api, db: db, drift: SalesRepository(db), syncService: sync,
      docNumberService: numbers,
    );
    sales = salesOf(db);
    returns = ApiReturnsRepository(
      api: api, db: db, drift: ReturnsRepository(db), syncService: sync,
      docNumberService: numbers,
    );
    orders = ApiPurchaseOrdersRepository(db, api);
    await db.into(db.purchaseOrders).insert(
      PurchaseOrdersCompanion.insert(
        id: 'po-1', poNo: 'PO-1', supplier: 's', createdAt: DateTime(2026, 9),
      ),
    );
    await db.into(db.poItems).insert(
      PoItemsCompanion.insert(
        poId: 'po-1', partNo: 'PN-p1', name: 'p1', qty: 5, cost: 80,
      ),
    );
    await db.delete(db.products).go();
    await db.delete(db.customers).go();
    await db.delete(db.mechanics).go();
    await db.into(db.shifts).insert(
      ShiftsCompanion.insert(
        id: 'shift-1', dateStr: '2026-12-26', startingCash: 500,
        openedAt: DateTime(2026, 12, 26, 8), isActive: const Value(true),
      ),
    );
    await numbers.recordSeedMarker(deviceId: 'd', period: period);
    for (final type in ['receipt', 'cn']) {
      await db.into(db.docCounters).insert(
        DocCountersCompanion.insert(
          deviceId: 'd', deviceNo: 1, docType: type, period: period, lastNo: 0,
        ),
      );
    }
    await products.syncFromServer();
    await customers.syncFromServer();
    await mechanics.syncFromServer();
  });
  tearDown(() async {
    PendingWrites.now = DateTime.now;
    sync.dispose();
    await db.close();
  });

  Future<int> stock() async => (await (db.select(
    db.products,
  )..where((t) => t.id.equals('p1'))).getSingle()).stock;

  SaleInput bill([int qty = 1, String id = 'sale-1']) => SaleInput(
    id: id,
    items: [SaleLineInput(productId: 'p1', name: 'p1', qty: qty, price: 100)],
    subtotal: 100.0 * qty,
    discount: 0,
    total: 100.0 * qty,
    paymentMethod: 'เครดิตช่าง',
    customerId: 'c1',
    mechanicId: 'm1',
    overrideCreditLimit: true,
  );

  Future<http.Response> gone(http.Request _) async =>
      throw http.ClientException('gone');
  Future<http.Response> commitThen504(http.Request req) async {
    server.handle(req);
    return http.Response('<html>504</html>', 504);
  }

  void later(Duration by) {
    final then = DateTime.now().add(by);
    PendingWrites.now = () => then;
  }

  // Recorded, the answer lost, and the page left open with its ลองอีกครั้ง.
  group('sent again after eleven minutes', () {
    Future<Object?> count([Object? action]) => products.adjustStock(
      'p1', 6, 'adjustment-in', 'Manual adjustment', action: action,
    );
    Future<Object?> pay([Object? action]) => mechanics.addCreditPayment(
      mechanicId: 'm1', amount: 50, paymentMethod: 'เงินสด', action: action,
    );
    Future<void> lose(Future<Object?> Function() press) async {
      net = commitThen504;
      await expectLater(press(), throwsA(anything));
      net = null;
      later(const Duration(minutes: 11));
    }

    Object? owed() => server.mechanics['m1']!['creditBalance'];

    setUp(() => server.sellElsewhere(customer: 'c1', mechanic: 'm1'));

    test('by the same page, an adjustment is made once', () async {
      server.setStock('p1', 4);
      final page = Object();
      await lose(() => count(page));
      await count(page);
      expect(server.products['p1']!['stock'], 10);
      expect(await stock(), 10);
    });

    test('by the same dialog, a payment is taken once', () async {
      await pullAll();
      final dialog = Object();
      await lose(() => pay(dialog));
      await pay(dialog);
      expect(owed(), '50.00');
    });

    test('a refund is made once', () async {
      await sales.saveSale(bill(3));
      Future<Object?> back() => returns.createReturn(
        const ReturnInput(
          saleId: 'sale-1',
          refundMethod: 'หักจากเครดิต',
          items: [
            ReturnLineInput(productId: 'p1', name: 'p1', qty: 1, price: 100),
          ],
        ),
      );
      await lose(back);
      await back();
      expect(server.notes, hasLength(1));
    });

    test('by another dialog it is another adjustment, and payment', () async {
      await pullAll();
      await lose(() => count(Object()));
      await count(Object());
      expect(server.products['p1']!['stock'], 22);
      PendingWrites.now = DateTime.now;
      await lose(() => pay(Object()));
      await pay(Object());
      expect(owed(), '0.00');
    });

    test('a day later nothing is sent: the server has forgotten the key', () async {
      final page = Object();
      await lose(() => count(page));
      later(const Duration(hours: 24));
      asked.clear();
      await expectLater(
        count(page),
        throwsA(isA<PosException>().having((e) => e.code, 'code', 'RETRY_TOO_LATE')),
      );
      expect(asked, isEmpty);
    });
  });

  test('a queued payment the server had long ago: its answer is old', () async {
    server.sellElsewhere(customer: 'c1', mechanic: 'm1');
    await pullAll();
    net = (req) async {
      net = null;
      server.handle(req);
      // The till hears of the next sale before it gives the answer up.
      server
        ..sellElsewhere(customer: 'c1', mechanic: 'm1')
        ..addMechanic('m2'); // the cursor goes past m1
      await pullAll();
      return gone(req);
    };
    await expectLater(
      mechanics.addCreditPayment(
        mechanicId: 'm1', amount: 50, paymentMethod: 'เงินสด',
      ),
      throwsA(isA<CreditPaymentQueued>()),
    );
    await sync.push();
    await pullAll();
    expect(await db.select(db.outboxOps).get(), isEmpty);
    expect(server.mechanics['m1']!['creditBalance'], '150.00');
    final m = await (db.select(
      db.mechanics,
    )..where((t) => t.id.equals('m1'))).getSingle();
    expect(m.creditBalance, 150);
  });

  group('a sale waits to be sent, and the shelf is counted elsewhere', () {
    late String op;

    /// Sold offline: 10 here become 7. Then the server's 10 become [counted].
    Future<void> sellOfflineThenCount(int counted) async {
      net = gone;
      await sales.saveSale(bill(3));
      net = null;
      op = (await db.select(db.outboxOps).getSingle()).opId;
      server
        ..setStock('p1', counted)
        ..addProduct('p2', stock: 1); // the cursor goes past p1
    }

    test('the sale goes through: the new count less the sale', () async {
      await sellOfflineThenCount(6);
      await products.syncFromServer();
      expect(await stock(), 7, reason: 'its own figure while it waits');
      await sync.push();
      await products.syncFromServer();
      expect(await stock(), 3);
    });

    test('the sale goes through while the page is on its way', () async {
      await sellOfflineThenCount(6);
      net = (req) async {
        if (req.method == 'GET' && req.url.queryParameters['afterId'] == null) {
          net = null;
          await sync.push(); // answered with 3
          server.setStock('p1', 20); // and counted again
          server.addProduct('p3', stock: 1); // the cursor goes past it
        }
        return server.handle(req);
      };
      await products.syncFromServer();
      await products.syncFromServer();
      expect(await stock(), 20);
    });

    test('it is sold while the page is on its way: the sale is not undone', () async {
      server.setStock('p1', 9);
      net = (req) async {
        if (req.method != 'GET') throw http.ClientException('gone');
        final page = server.handle(req);
        if (await db.select(db.outboxOps).get() case []) {
          await sales.saveSale(bill(3));
        }
        return page;
      };
      await products.syncFromServer();
      expect(await stock(), 7);
      net = null;
      await sync.push();
      await products.syncFromServer();
      expect(await stock(), 6);
    });

    for (final (what, end) in [
      ('dropped by the owner', () => sync.discard(op, 'n')),
      (
        'sent again after the shelf was filled',
        () async {
          server.setStock('p1', 2 + 5);
          await sync.resend(op);
          await sync.push();
        },
      ),
    ]) {
      test('the sale is refused, then $what', () async {
        await sellOfflineThenCount(2);
        await sync.push();
        expect((await db.select(db.outboxOps).getSingle()).status, 'rejected');
        // It still waits, for the owner: the goods are off this shelf.
        await products.syncFromServer();
        expect(await stock(), 7);

        await end();
        await products.syncFromServer();
        expect(await db.select(db.outboxOps).get(), isEmpty);
        expect(await stock(), server.products['p1']!['stock']);
      });
    }

    test('its price is changed, then the sale is dropped', () async {
      await sellOfflineThenCount(2);
      await products.update('p1', const ProductsCompanion(price: Value(120)));
      expect(await stock(), 7, reason: 'its own figure while the sale waits');
      await sync.push();
      await sync.discard(op, 'n');
      await products.syncFromServer();
      expect(await stock(), 2);
    });

    test("the mechanic's phone number is changed meanwhile", () async {
      await sellOfflineThenCount(2);
      await mechanics.updateMechanic(
        'm1',
        const MechanicsCompanion(phone: Value('08')),
      );
      final m = await db.select(db.mechanics).getSingle();
      expect((m.phone, m.creditBalance, m.totalSales), ('08', 300, 300));
    });

    test('nothing was skipped: the next pull starts where this one ended', () async {
      // Many products from one import; the one that waits did not change.
      for (var i = 2; i < 30; i++) {
        server.addProduct('p$i', stock: 1);
      }
      net = gone;
      await sales.saveSale(bill(3));
      net = null;
      await products.syncFromServer(forceFull: true);
      expect(asked.where((r) => r.method == 'GET').length, greaterThan(9));
      asked.clear();
      await products.syncFromServer();
      expect(asked.length, lessThan(3));
    });
  });

  group('an answer is older than what is here', () {
    /// Another device sells, and this one hears of it.
    Future<void> soldElsewhere() async {
      server
        ..setStock('p1', 4)
        ..addProduct('p2', stock: 1) // the cursor goes past p1
        ..sellElsewhere(customer: 'c1', mechanic: 'm1');
      await products.syncFromServer();
      await customers.syncFromServer();
      await mechanics.syncFromServer();
    }

    Future<List<Object>> figures() async {
      final c = await (db.select(
        db.customers,
      )..where((t) => t.id.equals('c1'))).getSingle();
      final m = await (db.select(
        db.mechanics,
      )..where((t) => t.id.equals('m1'))).getSingle();
      final p = await (db.select(
        db.products,
      )..where((t) => t.id.equals('p1'))).getSingle();
      return [
        p.stock, p.cost, p.price, c.points, c.totalSpend, m.creditBalance,
        m.totalSales, '${c.phone} ${m.phone}',
      ];
    }

    List<Object> serverFigures() {
      final c = server.customers['c1']!, m = server.mechanics['m1']!;
      double baht(Object? wire) => double.parse('$wire');
      return [
        server.products['p1']!['stock'] as int,
        baht(server.products['p1']!['cost']),
        baht(server.products['p1']!['price']), c['points'] as int,
        baht(c['totalSpend']), baht(m['creditBalance']), baht(m['totalSales']),
        '${c['phone']} ${m['phone']}',
      ];
    }

    const back = ReturnInput(
      saleId: 'sale-1',
      refundMethod: 'หักจากเครดิต',
      items: [ReturnLineInput(productId: 'p1', name: 'p1', qty: 1, price: 100)],
    );

    for (final page in ['the same page', 'the page after a refresh']) {
      test('a bill sent again by $page is answered as the first time', () async {
        net = (req) async => req.url.path.endsWith('/settle')
            ? http.Response('', 503)
            : await commitThen504(req);
        await expectLater(sales.saveSale(bill()), throwsA(anything));
        net = null;
        await soldElsewhere();
        if (page != 'the same page') sales = salesOf(db);
        await sales.resendUnclearSale('sale-1');
        expect(await figures(), serverFigures());
        expect(await db.select(db.sales).get(), hasLength(1));
      });
    }

    test('a refund sent again is answered as the first time', () async {
      await sales.saveSale(bill(3));
      net = commitThen504;
      await expectLater(returns.createReturn(back), throwsA(anything));
      net = null;
      await soldElsewhere();
      await returns.createReturn(back);
      expect(await figures(), serverFigures());
      expect(server.notes, hasLength(1));
    });

    for (final (what, run) in [
      ('bill', () => sales.saveSale(bill())),
      ('refund', () => returns.createReturn(back)),
    ]) {
      test('a pull overtakes the answer to a $what', () async {
        if (what == 'refund') await sales.saveSale(bill(3));
        net = (req) async {
          net = null;
          final answer = server.handle(req);
          await soldElsewhere();
          return answer;
        };
        await run();
        expect(await figures(), serverFigures());
      });
    }

    final others = <String, Future<Object?> Function()>{
      'a stock adjustment': () =>
          products.adjustStock('p1', 2, 'adjustment-in', null),
      'a delivery': () => orders.receivePO('po-1'),
      'a payment': () => mechanics.addCreditPayment(
        mechanicId: 'm1', amount: 50, paymentMethod: 'เงินสด',
      ),
      "a customer's new phone number": () => customers.updateCustomer(
        'c1',
        const CustomersCompanion(phone: Value('08')),
      ),
    };
    for (final MapEntry(key: what, value: run) in others.entries) {
      test('$what sent again is answered as the first time', () async {
        await sales.saveSale(bill(3));
        net = commitThen504;
        await expectLater(run(), throwsA(anything));
        net = null;
        await soldElsewhere();
        await run();
        expect(await figures(), serverFigures());
      });
    }
    // The clerk reads the figure after ลองอีกครั้ง: an old one is counted again.
    final retries = {
      ...others,
      'a bill': () => sales.resendUnclearSale('sale-2'),
      'a refund': () => returns.createReturn(back),
    };
    for (final MapEntry(key: what, value: run) in retries.entries) {
      /// The first press: [post] is what the network does with it.
      Future<void> firstPress(
        Future<http.Response> Function(http.Request) post,
      ) async {
        await sales.saveSale(bill(3));
        net = (req) async => req.url.path.endsWith('/settle')
            ? http.Response('', 503)
            : await post(req);
        await expectLater(
          what == 'a bill' ? sales.saveSale(bill(1, 'sale-2')) : run(),
          throwsA(anything),
        );
      }

      test('$what sent again, and no pull gets through', () async {
        await firstPress(commitThen504);
        net = (req) async =>
            req.method == 'GET' ? await gone(req) : server.handle(req);
        await run();
        expect(await figures(), serverFigures());
      });

      test('the first press of $what was lost, and a pull came since', () async {
        await firstPress((_) async => http.Response('', 504));
        net = null;
        await soldElsewhere();
        await run();
        await pumpEventQueue(); // bill, refund: the pull is not waited for
        if (what == 'a delivery') await products.getAll(); // the screen does
        expect(await figures(), serverFigures());
      });

      test('$what is saved although the pull after it fails', () async {
        await firstPress((_) async => http.Response('', 504));
        net = null;
        await soldElsewhere();
        net = (req) async =>
            req.method == 'GET' ? await gone(req) : server.handle(req);
        await run();
        net = null;
        await sync.pull(); // the next one
        expect(await figures(), serverFigures());
      });
    }

    others.addAll({
      'a new price': () =>
          products.update('p1', const ProductsCompanion(price: Value(120))),
      "a mechanic's new phone number": () => mechanics.updateMechanic(
        'm1',
        const MechanicsCompanion(phone: Value('08')),
      ),
    });
    for (final MapEntry(key: what, value: run) in others.entries) {
      test('a pull overtakes the answer to $what', () async {
        await sales.saveSale(bill(3));
        net = (req) async {
          net = null;
          final answer = server.handle(req);
          await soldElsewhere();
          return answer;
        };
        await run();
        expect(await figures(), serverFigures());
      });
    }

    final adds = <String, Future<Object?> Function()>{
      'product': () => products.add(
        ProductsCompanion.insert(
          id: '', partNo: 'NEW', name: 'n', nameTH: 'n', category: 'c',
          brand: '', price: 1, cost: 1, stock: 9, minStock: 0,
        ),
      ),
      'customer': () => customers.addCustomer(
        CustomersCompanion.insert(
          id: '', code: '', name: 'n', nameTH: 'n', createdAt: '',
        ),
      ),
      'mechanic': () => mechanics.addMechanic(
        MechanicsCompanion.insert(id: '', code: '', name: 'n', createdAt: ''),
      ),
    };
    for (final MapEntry(key: what, value: add) in adds.entries) {
      test('a new $what, sent again after a sale', () async {
        net = commitThen504;
        await expectLater(add(), throwsA(anything));
        net = null;
        server
          ..setStock(server.products.keys.last, 4)
          ..sellElsewhere(
            customer: server.customers.keys.last,
            mechanic: server.mechanics.keys.last,
          );
        await products.syncFromServer();
        await customers.syncFromServer();
        await mechanics.syncFromServer();
        await add();
        expect((await db.select(db.products).get()).last.stock, 4);
        expect((await db.select(db.customers).get()).last.points, 10);
        expect((await db.select(db.mechanics).get()).last.creditBalance, 100);
      });
    }

    /// Every answer to a note or a void, as from a server that took it all but
    /// [missing] off the tab.
    Future<http.Response> Function(http.Request) missing(String missing) =>
        (req) async {
          final answer = server.handle(req);
          final body = jsonDecode(answer.body) as Map<String, dynamic>;
          final data = body['data'];
          if (data is! Map) return answer;
          for (final r in [data, ...?(data['results'] as List?)?.map((r) => r['response'])]) {
            if (r is Map && (r['cnNo'] != null || r['status'] == 'voided')) {
              r['creditNotDeducted'] = missing;
            }
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode(body)),
            answer.statusCode,
            headers: answer.headers,
          );
        };
    List<(String, double)> told() => [
      for (final c in sync.creditNotDeducted.value) (c.receiptNo, c.amount),
    ];

    test('what a note could not take off the tab is told, until read', () async {
      final receiptNo = (await sales.saveSale(bill(3))).receiptNo;
      await returns.createReturn(back); // a server that does not know the field
      net = missing('0.00');
      await returns.createReturn(back);
      expect(told(), isEmpty);
      net = missing('80.00');
      await returns.createReturn(back);
      expect(told(), [(receiptNo, 80.0)]);
      sync.creditNotDeductedRead();
      expect(told(), isEmpty);
    });

    test('… also when the note, or the void, was sent later', () async {
      net = gone;
      await sales.saveSale(bill(3));
      await returns.createReturn(back);
      await sales.saveSale(bill(1, 'sale-2'));
      await sales.voidSaleOffline('sale-2', 'x');
      net = missing('80.00');
      await sync.push();
      expect(await db.select(db.outboxOps).get(), isEmpty);
      final bills = await db.select(db.sales).get();
      expect(told(), [for (final b in bills) (b.receiptNo, 80.0)]);
    });

    test('a void that is sent again', () async {
      // Sold and voided without the server, which has both; only the answer to
      // the void is lost.
      net = gone;
      await sales.saveSale(bill(3));
      await sales.voidSaleOffline('sale-1', 'x');
      net = (req) async {
        final answer = server.handle(req);
        return server.bills['sale-1']?['voided'] == true
            ? http.Response('<html>504</html>', 504)
            : answer;
      };
      await sync.push();
      net = null;
      expect(server.bills['sale-1']!['voided'], true);
      await soldElsewhere();
      await sync.push();
      expect(await db.select(db.outboxOps).get(), isEmpty);
      await products.syncFromServer();
      await customers.syncFromServer();
      await mechanics.syncFromServer();
      expect(await figures(), serverFigures());
    });

    // It is recorded, a pull brings that, and only then the line goes: the till
    // counts it once more, as an offline one. The answer to the push would put
    // that right, but another bill of the same part waits.
    for (final (what, run, late) in [
      ('bill', () => sales.saveSale(bill(2)), false),
      ('refund', () => returns.createReturn(back), false),
      ('bill', () => sales.saveSale(bill(2)), true),
      ('bill of before a refresh', () => sales.resendUnclearSale('sale-1'), false),
    ]) {
      test('a $what is counted twice until the next bill is dropped'
          '${late ? ', and one more pull was on its way' : ''}', () async {
        server.addProduct('p2', stock: 1);
        await products.syncFromServer();
        if (what == 'refund') await sales.saveSale(bill(3));
        if (what == 'bill of before a refresh') {
          net = (_) async => http.Response('', 504);
          await expectLater(sales.saveSale(bill(2)), throwsA(anything));
          sales = salesOf(db);
        }
        final arrives = Completer<void>();
        Future<void>? onItsWay;
        net = (req) async {
          net = null;
          server.handle(req);
          server
            ..addProduct('p3', stock: 1) // the cursors go past these rows
            ..addCustomer('c2')
            ..addMechanic('m2');
          await pullAll();
          if (late) {
            net = (req) async {
              final answer = server.handle(req);
              await arrives.future;
              return answer;
            };
            onItsWay = pullAll();
            await pumpEventQueue();
          }
          throw http.ClientException('gone');
        };
        await run();
        arrives.complete();
        await onItsWay;
        net = gone;
        await sales.saveSale(
          const SaleInput(
            id: 'sale-2',
            items: [
              SaleLineInput(productId: 'p1', name: 'p1', qty: 1, price: 100),
              SaleLineInput(productId: 'p2', name: 'p2', qty: 1, price: 100),
            ],
            subtotal: 200, discount: 0, total: 200, paymentMethod: 'เงินสด',
            customerId: 'c1', mechanicId: 'm1',
          ),
        );
        net = null;
        server.setStock('p2', 0); // the next bill will be refused
        await sync.push();
        await pullAll();
        final next = await db.select(db.outboxOps).getSingle();
        expect(next.payload, contains('sale-2'));
        await sync.discard(next.opId, 'n');
        await pullAll();
        expect(await figures(), serverFigures());
      });
    }

    test('nothing in between: the answer is taken at once', () async {
      await sales.saveSale(bill(3));
      expect(await figures(), [7, 60.0, 100.0, 30, 300.0, 300.0, 300.0, 'null null']);
      await returns.createReturn(back);
      expect(await figures(), [8, 60.0, 100.0, 20, 200.0, 200.0, 200.0, 'null null']);
      await products.adjustStock('p1', 2, 'adjustment-in', null);
      await orders.receivePO('po-1');
      await products.update('p1', const ProductsCompanion(price: Value(120)));
      await mechanics.addCreditPayment(
        mechanicId: 'm1', amount: 50, paymentMethod: 'เงินสด',
      );
      expect(await figures(), [15, 80.0, 120.0, 20, 200.0, 150.0, 200.0, 'null null']);
    });
  });
}
