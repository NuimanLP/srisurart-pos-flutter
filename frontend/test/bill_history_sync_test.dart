// BillHistorySync: a device that did not sell the shop's bills ends up with them,
// and with nothing else changed.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/unclear_sale_store.dart';
import 'package:srisurart_pos/data/repositories/returns_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/repositories/shifts_repository.dart';
import 'package:srisurart_pos/data/services/tenant_cache_guard.dart';
import 'package:srisurart_pos/data/sync/bill_history_sync.dart';
import 'package:srisurart_pos/domain/reports/net_sales.dart';
import 'package:srisurart_pos/domain/reports/sales_tax_report.dart';

import 'support/fake_history_server.dart';

void main() {
  late AppDatabase db;
  late FakeHistoryServer server;
  late BillHistorySync history;
  final today = DateTime.now();
  DateTime ago(int days, [int minutes = 0]) =>
      today.subtract(Duration(days: days, minutes: minutes));

  setUp(() {
    db = AppDatabase(NativeDatabase.memory(), seedDemoData: false);
    server = FakeHistoryServer();
    history = BillHistorySync(
      db,
      server.api,
      pace: Duration.zero,
      goodFor: Duration.zero, // every run goes out
    );
  });
  tearDown(() => db.close());

  Future<SaleRow> bill(String id) =>
      (db.select(db.sales)..where((t) => t.id.equals(id))).getSingle();
  Future<List<String>> ids() async => [
    for (final s in await db.select(db.sales).get()) s.id,
  ]..sort();
  Future<String?> cursor(String entity) async => (await (db.select(
    db.syncCursors,
  )..where((t) => t.entity.equals(entity))).getSingleOrNull())?.cursor;

  /// A bill rung up here, as the cache holds it.
  Future<void> local(
    String id,
    DateTime date, {
    bool voided = false,
    String? shiftId,
  }) async {
    await db
        .into(db.sales)
        .insert(
          SalesCompanion.insert(
            id: id,
            receiptNo: 'LOCAL-$id',
            subtotal: 107,
            total: 107,
            paymentMethod: 'เงินสด',
            date: date,
            voided: Value(voided),
            voidReason: Value(voided ? 'ยกเลิกที่เครื่องนี้' : null),
            soldOffline: const Value(true),
            shiftId: Value(shiftId),
          ),
        );
    await db
        .into(db.saleItems)
        .insert(
          SaleItemsCompanion.insert(
            saleId: id,
            productId: 'p1',
            name: 'Pad',
            qty: 1,
            price: 107,
          ),
        );
  }

  Future<void> queue(String type, List<String> aggregates) => db
      .into(db.outboxOps)
      .insert(
        OutboxOpsCompanion.insert(
          opId: 'op-$type',
          idempotencyKey: 'key-$type',
          type: type,
          payload: '{}',
          aggregates: jsonEncode(aggregates),
          createdAt: today,
          status: 'pending',
        ),
      );

  test('a new device ends with the figures of the server\'s list', () async {
    // 450 bills over 90 days (three pages), a part return, a full one, a void.
    for (var i = 0; i < 450; i++) {
      server.sell('s${1000 + i}', ago(i ~/ 5, i % 5), qty: 2);
    }
    server.giveBack('part', 's1003', ago(0));
    server.giveBack('full', 's1300', ago(1), qty: 2);
    server.voidBill('s1007', ago(1), 'คีย์ผิด');

    expect(history.upToDate, isFalse);
    expect(await history.run(), isTrue);
    expect(history.upToDate, isTrue);

    final sales = await SalesRepository(db).getSales();
    final returns = await ReturnsRepository(db).getReturns();
    expect(sales, hasLength(450));
    expect(sales.every((s) => s.items.single.costAtSale == 60), isTrue);
    expect(returns.map((r) => r.items.single.qty), unorderedEquals([1, 2]));

    // 450 × 214, less the manual void's 214 and refunds of 107 and 214.
    final lites = toReportLites(
      sales: sales,
      returns: returns,
      products: const [],
    );
    final net = NetSales.of(lites.sales, lites.returns, 7);
    expect(net.billCount, 449);
    expect(net.netRevenue, 449 * 214 - 107 - 214);

    // The VAT report of every month it touches: the same money, 7/107 of it.
    var satang = 0;
    final months = {
      for (final s in sales) (s.sale.date.year, s.sale.date.month),
      for (final r in returns) (r.ret.date.year, r.ret.date.month),
    };
    for (final (y, m) in months) {
      bool inMonth(DateTime d) => d.year == y && d.month == m;
      satang += buildSalesTaxReport(
        year: y,
        month: m,
        taxRate: 7,
        sales: [for (final s in sales) if (inMonth(s.sale.date)) s.sale],
        returns: [for (final r in returns) if (inMonth(r.ret.date)) r.ret],
        returnedSaleIds: {for (final r in returns) r.ret.saleId},
      ).lines.fold(0, (n, l) => n + l.vatSatang);
    }
    expect(satang, (net.netRevenue * 100 * 7 / 107).round());

    expect(await SalesRepository(db).getRefundedQty('s1003'), {'p1': 1});
    expect((await bill('s1300')).voided, isTrue);
    expect((await bill('s1007')).voidReason, 'คีย์ผิด');
  });

  test('a second run reads only the recent window and adds nothing', () async {
    for (var i = 0; i < 450; i++) {
      server.sell('s${1000 + i}', ago(i ~/ 5, i % 5));
    }
    await history.run();
    final revision = history.revision;
    server.requests.clear();

    expect(await history.run(), isTrue);
    // The window, and the number of all rows with the newest page.
    expect(server.asked('sales'), hasLength(2));
    expect(server.asked('returns'), hasLength(2));
    expect(history.revision, revision);
    expect(await db.select(db.sales).get(), hasLength(450));
    expect(await db.select(db.saleItems).get(), hasLength(450));

    server.sell('new', today);
    await history.run();
    expect(history.revision, revision + 1);
    expect(await ids(), contains('new'));
  });

  test('a shop with no bill yet is up to date', () async {
    expect(await history.run(), isTrue);
    server.sell('first', today);
    expect(await history.run(), isTrue);
    expect(await ids(), ['first']);
  });

  group('unsent local work', () {
    test('a bill sold offline is one bill, before and after it is sent', () async {
      await local('off', ago(0, 5));
      await queue('sale.create', ['sale:off']);
      server.sell('other', ago(0, 9));
      await history.run();
      expect(await ids(), ['off', 'other']);

      // Recorded, and the answer lost: the server gave it another number.
      server.sell('off', ago(0, 5), soldOffline: true);
      await history.run();
      expect(await ids(), ['off', 'other']);
      expect(await db.select(db.saleItems).get(), hasLength(2));
      // The push writes the number, together with everything that carries it.
      expect((await bill('off')).receiptNo, 'LOCAL-off');
    });

    test('a queued void and a queued return survive', () async {
      await local('voided', ago(1), voided: true);
      await local('returned', ago(1), voided: true);
      await db
          .into(db.returns)
          .insert(
            ReturnsCompanion.insert(
              id: 'cn-local',
              cnNo: 'LOCAL-CN',
              saleId: 'returned',
              receiptNo: 'LOCAL-returned',
              refundSubtotal: 107,
              refundDiscount: 0,
              refundTotal: 107,
              refundMethod: 'เงินสด',
              date: today,
            ),
          );
      await queue('sale.void_offline', ['sale:voided']);
      await queue('return.create', ['return:cn-local', 'sale:returned']);
      server.sell('voided', ago(1));
      server.sell('returned', ago(1));

      expect(await history.run(), isTrue);
      expect((await bill('voided')).voidReason, 'ยกเลิกที่เครื่องนี้');
      expect((await bill('returned')).voided, isTrue);
      expect(await db.select(db.returns).get(), hasLength(1));
      expect(await db.select(db.outboxOps).get(), hasLength(2));
    });

    test('a bill the outbox names is left alone; the others take the void', () async {
      await local('named', ago(1));
      await local('sent', ago(1));
      await queue('return.create', ['return:x', 'sale:named']);
      for (final id in ['named', 'sent']) {
        server.sell(id, ago(1));
        server.voidBill(id, today, 'ยกเลิกที่เครื่องอื่น');
      }
      await history.run();
      expect((await bill('named')).voided, isFalse);
      final sent = await bill('sent');
      expect(sent.voided, isTrue);
      expect(sent.voidReason, 'ยกเลิกที่เครื่องอื่น');
      expect(sent.receiptNo, 'LOCAL-sent');
    });

    test('an unclear bill is not written until it is settled', () async {
      final unclear = UnclearSaleStore(db);
      await unclear.write(
        const UnclearSaleEntry(id: 'lost', key: 'k', body: {}),
      );
      server.sell('lost', ago(0, 1));
      await history.run();
      expect(await ids(), isEmpty);
      await (db.delete(db.appMeta)..where(
            (t) => t.key.equals('${UnclearSaleStore.keyPrefix}lost'),
          ))
          .go();
      await history.run();
      expect(await ids(), ['lost']);
    });
  });

  test('stock, people, drawer entries and counters stay as they are', () async {
    await db.into(db.products).insert(
      ProductsCompanion.insert(
        id: 'p1',
        partNo: 'P-1',
        name: 'Pad',
        nameTH: 'ผ้าเบรก',
        category: 'เบรก',
        brand: 'X',
        price: 107,
        cost: 60,
        stock: 5,
        minStock: 1,
      ),
    );
    await db.into(db.customers).insert(
      CustomersCompanion.insert(
        id: 'c1',
        code: 'C-1',
        name: 'Somchai',
        nameTH: 'สมชาย',
        createdAt: '2026-01-01',
        points: const Value(50),
        totalSpend: const Value(500),
      ),
    );
    await db.into(db.mechanics).insert(
      MechanicsCompanion.insert(
        id: 'm1',
        code: 'M-1',
        name: 'Chang',
        createdAt: '2026-01-01',
        creditBalance: const Value(500),
      ),
    );
    await db.into(db.shifts).insert(
      ShiftsCompanion.insert(
        id: 'now',
        dateStr: '2026-12-26',
        startingCash: 1000,
        openedAt: ago(0, 60),
        isActive: const Value(true),
      ),
    );
    await local('mine', ago(0, 30), shiftId: 'now');
    server.sell('mine', ago(0, 30), shiftId: 'now');
    for (var i = 0; i < 30; i++) {
      server.sell('old$i', ago(i + 1), shiftId: 'before')
        ..['customerId'] = 'c1'
        ..['mechanicId'] = 'm1'
        ..['paymentMethod'] = 'เครดิตช่าง';
    }
    server.giveBack('cn', 'old3', ago(2));

    const written = {'sales', 'sale_items', 'returns', 'return_items', 'sync_cursors'};
    Future<Map<String, String>> others() async => {
      for (final t in db.allTables)
        if (!written.contains(t.actualTableName))
          t.actualTableName: '${await db.select(t).get()}',
    };
    final shifts = ShiftsRepository(db);
    Future<double> expected() async =>
        (await shifts.drawerCash((await shifts.getCashDrawer())!)).expected;
    final before = await others();
    expect(await expected(), 1107);

    expect(await history.run(), isTrue);
    expect(await ids(), hasLength(31));
    expect(await others(), before);
    expect(await expected(), 1107);
  });

  group('a bill changed elsewhere', () {
    test('a void within the window is taken over', () async {
      server.sell('a', ago(3));
      await history.run();
      server.voidBill('a', today, 'คีย์ผิด');
      await history.run();
      expect((await bill('a')).voidReason, 'คีย์ผิด');
    });

    test('a new full return voids a bill of long ago', () async {
      server
        ..sell('old', ago(200))
        ..sell('recent', ago(0, 1));
      await history.run();
      server.giveBack('cn', 'old', today);
      server.requests.clear();
      await history.run();
      expect((await bill('old')).voided, isTrue);
      expect(await SalesRepository(db).getRefundedQty('old'), {'p1': 1});
      expect(server.requests.map((u) => u.path), contains('/api/v1/sales/old'));

      server.requests.clear();
      await history.run(); // a known note asks for nothing more
      expect(server.requests, hasLength(4));
    });
  });

  test('an interrupted backfill goes on where it stopped', () async {
    for (var i = 0; i < 900; i++) {
      server.sell('s${1000 + i}', ago(i ~/ 5, i % 5));
    }
    var salesPages = 0;
    server.intercept = (req) async =>
        req.url.path == '/api/v1/sales' && ++salesPages > 2
        ? http.Response('down', 502)
        : null;
    expect(await history.run(), isFalse);
    expect(history.upToDate, isFalse);
    expect(await ids(), hasLength(400));
    expect(await cursor(BillHistorySync.backfillKey('returns')), 'done');

    // The tab was closed; another one opens on the same database.
    server
      ..intercept = null
      ..requests.clear()
      ..sell('meanwhile', today);
    history = BillHistorySync(db, server.api, pace: Duration.zero);
    expect(await history.run(), isTrue);
    expect(await ids(), hasLength(901));
    expect(await db.select(db.saleItems).get(), hasLength(901));
    final backfill = [
      for (final u in server.asked('sales'))
        if (u.queryParameters.containsKey('to')) u,
    ];
    expect(backfill, hasLength(3)); // 501 left, not 901
  });

  test('an answer that is no list does not end the backfill', () async {
    server.sell('a', today);
    server.intercept = (_) async =>
        FakeHistoryServer.json(200, {'status': 'success', 'data': null});
    expect(await history.run(), isFalse);
    server.intercept = null;
    expect(await history.run(), isTrue);
    expect(await ids(), ['a']);
  });

  test('one run at a time; a failure offline keeps the bills that are here', () async {
    server.sell('a', today);
    final both = await Future.wait([history.run(), history.run()]);
    expect(both, [true, true]);
    expect(server.requests, hasLength(4)); // each list, and its number of rows

    server.intercept = (_) async => throw http.ClientException('offline');
    expect(await history.run(), isFalse);
    expect(history.upToDate, isFalse);
    expect(await ids(), ['a']);
  });

  group('asked again soon after a good run', () {
    Future<bool> asks(Future<void> Function() run) async {
      server.requests.clear();
      await run();
      return server.requests.isNotEmpty;
    }

    setUp(() async {
      server.sell('a', today);
      history = BillHistorySync(db, server.api, pace: Duration.zero);
      expect(await history.run(), isTrue);
    });

    test('nothing goes out, unless it must be current', () async {
      expect(await asks(() async => expect(await history.run(), isTrue)), isFalse);
      server.sell('b', today);
      expect(await asks(() => history.run(current: true)), isTrue);
      expect(await ids(), ['a', 'b']);
      expect(await asks(history.run), isFalse);
    });

    test('a minute later it goes out', () async {
      history = BillHistorySync(
        db,
        server.api,
        pace: Duration.zero,
        goodFor: const Duration(milliseconds: 50),
      );
      await history.run();
      expect(await asks(history.run), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(await asks(history.run), isTrue);
    });

    test('after a failure it goes out', () async {
      server.intercept = (_) async => throw http.ClientException('offline');
      expect(await history.run(current: true), isFalse);
      server.intercept = null;
      expect(await asks(history.run), isTrue);
      expect(history.upToDate, isTrue);
    });

    test('after a cache reset or an owner import it goes out', () async {
      await db.resetAfterServerImport();
      expect(await asks(history.run), isTrue);
      expect(await ids(), ['a']);
    });
  });

  group('the server and the device do not have the same bills', () {
    Iterable<Uri> wholeRead() => server.requests.where(
      (u) => u.queryParameters['page'] == '2' && !u.query.contains('from'),
    );

    setUp(() async {
      for (var i = 0; i < 300; i++) {
        server.sell('s${1000 + i}', ago(i ~/ 5, i % 5));
      }
      server.giveBack('cn', 's1001', ago(0));
      await history.run();
      server.requests.clear();
    });

    test('a bill that came late is fetched, once', () async {
      server.sell('late', ago(50));
      expect(await history.run(), isTrue);
      expect(await ids(), contains('late'));
      expect(wholeRead(), hasLength(1));

      server.requests.clear();
      expect(await history.run(), isTrue);
      expect(wholeRead(), isEmpty);

      server.sell('later', ago(55)); // and a second one
      expect(await history.run(), isTrue);
      expect(await ids(), contains('later'));
    });

    test('a late credit note comes with the void of its bill', () async {
      server.giveBack('late', 's1200', ago(30));
      expect(await history.run(), isTrue);
      expect((await bill('s1200')).voided, isTrue);
      expect(await SalesRepository(db).getRefundedQty('s1200'), {'p1': 1});
    });

    test('data replaced by an import elsewhere: never called complete', () async {
      server.sales.clear();
      server.returns.clear();
      for (var i = 0; i < 20; i++) {
        server.sell('import$i', ago(i));
      }
      expect(await history.run(), isFalse);
      expect(history.upToDate, isFalse);
      expect(history.failed, isFalse);
      expect(wholeRead(), isEmpty);
      expect((await ids()).where((id) => id.startsWith('s1')), hasLength(300));
    });

    test('what cannot be mended is read again once, not at every run', () async {
      server.intercept = (req) async {
        // One more in the number than the list ever shows.
        if (req.url.path != '/api/v1/sales') return null;
        final res = await server.answer(req);
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        (body['meta'] as Map)['total'] += 1;
        return FakeHistoryServer.json(200, body);
      };
      expect(await history.run(), isFalse);
      expect(wholeRead(), hasLength(1));
      expect(await history.run(), isFalse);
      expect(wholeRead(), hasLength(1));
    });

    test('sales made during the run are no difference', () async {
      var n = 0;
      server.intercept = (req) async {
        if (req.url.path != '/api/v1/sales') return null;
        // Rung up here, on both sides, just before the server counts and just
        // after; and one by another device.
        n++;
        server.sell('before$n', today, shiftId: 'x');
        await local('before$n', today);
        server.sell('other$n', today);
        final res = await server.answer(req);
        server.sell('after$n', today);
        await local('after$n', today);
        return res;
      };
      expect(await history.run(), isTrue);
      expect(wholeRead(), isEmpty);
      server.intercept = null;
      expect(await history.run(), isTrue);
      expect(await ids(), hasLength(server.sales.length));
    });

    test('unsent and unclear bills are no difference, sent or not', () async {
      await local('unsent', today);
      await local('lost answer', today);
      await queue('sale.create', ['sale:unsent', 'sale:lost answer']);
      server.sell('lost answer', today);
      await UnclearSaleStore(db).write(
        const UnclearSaleEntry(id: 'unclear', key: 'k', body: {}),
      );
      expect(await history.run(), isTrue);
      server.sell('unclear', today);
      expect(await history.run(), isTrue);
      expect(wholeRead(), isEmpty);
    });
  });

  test('another shop sees none of the first shop\'s bills', () async {
    final guard = TenantCacheGuard(db);
    await guard.admit('shop-a', viaDeviceToken: false);
    for (var i = 0; i < 450; i++) {
      server.sell('a${1000 + i}', ago(i ~/ 5, i % 5));
    }
    // Shop B signs in while a page of shop A is on its way.
    final answer = Completer<void>(), asked = Completer<void>();
    var pages = 0;
    server.intercept = (req) async {
      if (req.url.path == '/api/v1/sales' && ++pages == 2) {
        asked.complete();
        await answer.future;
      }
      return null;
    };
    final first = history.run();
    await asked.future;
    expect(await ids(), hasLength(200));
    await guard.admit('shop-b', viaDeviceToken: false);

    final shopA = [...server.sales];
    server.sales.clear();
    server.sell('b1', ago(40));
    final second = history.run();
    expect(await second, isTrue);
    server.sales.addAll(shopA);
    answer.complete();
    expect(await first, isFalse);
    expect(await ids(), ['b1']);
    expect(history.upToDate, isTrue);
  });
}
