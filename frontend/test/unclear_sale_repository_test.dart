// A bill that was sent and whose result is not known must not be sold a second
// time: not after a refresh, not after a change, not with another answer to the
// credit question — and the shop must still be able to sell.

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';

import 'support/fake_sales_server.dart';

void main() {
  late AppDatabase db;
  late FakeSalesServer server;

  /// A new one is what a refreshed page has: only the database is left.
  ApiSalesRepository open() => ApiSalesRepository(
    api: ApiClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(server.handle),
    ),
    db: db,
    drift: SalesRepository(db),
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    server = FakeSalesServer();
    await db.into(db.shifts).insert(
      ShiftsCompanion.insert(
        id: 'shift-1',
        dateStr: '2026-12-26',
        startingCash: 500,
        openedAt: DateTime(2026, 12, 26, 8),
        isActive: const Value(true),
      ),
    );
  });
  tearDown(() => db.close());

  SaleInput input({
    String product = 'p1',
    int qty = 1,
    String method = 'เงินสด',
    bool override = false,
  }) => SaleInput(
    subtotal: 100.0 * qty,
    discount: 0,
    total: 100.0 * qty,
    paymentMethod: method,
    mechanicId: method == 'เครดิตช่าง' ? 'm1' : null,
    overrideCreditLimit: override,
    items: [
      SaleLineInput(productId: product, name: product, qty: qty, price: 100),
    ],
  );

  Future<Object?> failure(Future<void> Function() run) async {
    try {
      await run();
    } catch (e) {
      return e;
    }
    return null;
  }

  group('one bill is recorded once', () {
    test('1a: the page is refreshed and the same goods are rung up again', () async {
      server.nextPost = server.commitThen504;
      expect(await failure(() => open().saveSale(input())), isNotNull);
      await failure(() => open().saveSale(input()));
      expect(server.totals, ['100.00']);
    });

    test('1a: refreshed while the request was still on its way', () async {
      server.nextPost = (req) {
        server.post(req);
        return Completer<Never>().future;
      };
      unawaited(failure(() => open().saveSale(input())));
      await pumpEventQueue();
      await failure(() => open().saveSale(input()));
      expect(server.totals, ['100.00']);
    });

    test('1b: the bill is changed before it is sent again', () async {
      server.nextPost = server.commitThen504;
      final repo = open();
      await failure(() => repo.saveSale(input()));
      await failure(() => repo.saveSale(input(qty: 2)));
      expect(server.totals, ['100.00']);
    });

    test('1c: the credit question is answered with yes on the second press', () async {
      server
        ..creditLimit = 150
        ..nextPost = server.commitThen504;
      final repo = open();
      await failure(() => repo.saveSale(input(method: 'เครดิตช่าง')));
      await failure(
        () => repo.saveSale(input(method: 'เครดิตช่าง', override: true)),
      );
      expect(server.totals, ['100.00']);
      expect(server.creditBalance['m1'], 100);
    });

    test('1a: a dropped connection, then a refresh', () async {
      server.nextPost = (req) async {
        server.post(req);
        throw const SocketException('gone');
      };
      await failure(() => open().saveSale(input()));
      await failure(() => open().saveSale(input()));
      expect(server.totals, ['100.00']);
    });
  });
}
