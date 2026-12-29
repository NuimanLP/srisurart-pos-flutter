// The stock on the till is the server's, apart from what the till itself has not
// sent yet. A figure that was skipped or is out of date must not stay: nothing
// asks for that product again until it changes once more.

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_returns_repository.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/api_customers_repository.dart';
import 'package:srisurart_pos/data/repositories/api_mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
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
  late ApiSalesRepository sales;
  late ApiReturnsRepository returns;
  late List<http.Request> asked;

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
    );
    products = ApiProductsRepository(db, api);
    customers = ApiCustomersRepository(db, api, syncService: sync);
    mechanics = ApiMechanicsRepository(db, api, syncService: sync);
    sales = ApiSalesRepository(
      api: api, db: db, drift: SalesRepository(db), syncService: sync,
      docNumberService: numbers,
    );
    returns = ApiReturnsRepository(
      api: api, db: db, drift: ReturnsRepository(db), syncService: sync,
      docNumberService: numbers,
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
    sync.dispose();
    await db.close();
  });

  Future<int> stock() async => (await (db.select(
    db.products,
  )..where((t) => t.id.equals('p1'))).getSingle()).stock;

  SaleInput bill([int qty = 1]) => SaleInput(
    id: 'sale-1',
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

  group('a sale waits to be sent, and the shelf is counted elsewhere', () {
    late String op;

    /// Sold offline: 10 here become 7. Then the server's 10 become [counted].
    Future<void> sellOfflineThenCount(int counted) async {
      net = gone;
      await sales.saveSale(bill(3));
      net = null;
      op = (await db.select(db.outboxOps).getSingle()).opId;
      server.setStock('p1', counted);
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
          server.addProduct('p2', stock: 1); // the cursor goes past it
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
      server.setStock('p1', 4);
      server.sellElsewhere(customer: 'c1', mechanic: 'm1');
      await products.syncFromServer();
      await customers.syncFromServer();
      await mechanics.syncFromServer();
    }

    Future<List<Object>> figures() async {
      final c = await db.select(db.customers).getSingle();
      final m = await db.select(db.mechanics).getSingle();
      return [await stock(), c.points, c.totalSpend, m.creditBalance, m.totalSales];
    }

    List<Object> serverFigures() {
      final c = server.customers['c1']!, m = server.mechanics['m1']!;
      double baht(Object? wire) => double.parse('$wire');
      return [
        server.products['p1']!['stock'] as int, c['points'] as int,
        baht(c['totalSpend']), baht(m['creditBalance']), baht(m['totalSales']),
      ];
    }

    const back = ReturnInput(
      saleId: 'sale-1',
      refundMethod: 'หักจากเครดิต',
      items: [ReturnLineInput(productId: 'p1', name: 'p1', qty: 1, price: 100)],
    );

    test('a bill sent again is answered as the first time', () async {
      net = (req) async => req.url.path.endsWith('/settle')
          ? http.Response('', 503)
          : await commitThen504(req);
      await expectLater(sales.saveSale(bill()), throwsA(anything));
      net = null;
      await soldElsewhere();
      await sales.resendUnclearSale('sale-1');
      expect(await figures(), serverFigures());
      expect(await db.select(db.sales).get(), hasLength(1));
    });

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

    test('nothing in between: the answer is taken at once', () async {
      await sales.saveSale(bill(3));
      expect(await figures(), [7, 30, 300.0, 300.0, 300.0]);
      await returns.createReturn(back);
      expect(await figures(), [8, 20, 200.0, 200.0, 200.0]);
    });
  });
}
