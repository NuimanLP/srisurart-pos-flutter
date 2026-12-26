// The บิลทั้งหมด list: the server's bills on the API build, this device's when
// the server does not answer. Reads only.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/bills_repository.dart';

final _from = DateTime(2026, 12, 26);
final _to = DateTime(2026, 12, 27);

Map<String, dynamic> _wireSale(
  String id,
  DateTime date, {
  bool voided = false,
}) => {
  'id': id,
  'receiptNo': 'RC-$id',
  'subtotal': '1000.50',
  'discount': '100.25',
  'total': '900.25',
  'paymentMethod': 'โอน/QR',
  'customerId': null,
  'customerName': null,
  'mechanicId': 'm1',
  'mechanicName': 'ช่างเอก',
  'mechanicDelta': '-50.00',
  'pointsGranted': 90,
  'date': date.toUtc().toIso8601String(),
  'voided': voided,
  'voidedAt': null,
  'voidReason': null,
  'soldOffline': false,
  'shiftId': 's1',
  'paymentAccountId': 'acc1',
  'items': [
    {
      'lineNo': 1,
      'productId': 'p1',
      'partNo': 'BP-1',
      'name': 'Brake pad',
      'nameTH': 'ผ้าเบรก',
      'qty': 3,
      'price': '333.50',
      'costAtSale': '200.00',
    },
  ],
};

http.Response _page(List<Object> data, {int page = 1, int totalPages = 1}) =>
    http.Response(
      jsonEncode({
        'status': 'success',
        'data': data,
        'meta': {'page': page, 'totalPages': totalPages, 'limit': 200},
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  late AppDatabase db;
  late List<http.BaseRequest> sent;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    sent = [];
  });
  tearDown(() => db.close());

  ApiBillsRepository api(http.Response Function(http.Request) reply) =>
      ApiBillsRepository(
        db,
        ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async {
            sent.add(req);
            return reply(req);
          }),
        ),
      );

  Future<void> localSale(
    String id,
    DateTime date, {
    bool voided = false,
  }) async {
    await db
        .into(db.sales)
        .insert(
          SalesCompanion.insert(
            id: id,
            receiptNo: 'RC-$id',
            subtotal: 100,
            total: 100,
            paymentMethod: 'เงินสด',
            date: date,
            voided: Value(voided),
            voidReason: Value(voided ? 'ลูกค้าเปลี่ยนใจ' : null),
          ),
        );
    await db
        .into(db.saleItems)
        .insert(
          SaleItemsCompanion.insert(
            saleId: id,
            productId: 'p1',
            name: 'Brake pad',
            qty: 3,
            price: 100 / 3,
          ),
        );
  }

  Future<void> localReturn(String id, String saleId, int qty) async {
    await db
        .into(db.returns)
        .insert(
          ReturnsCompanion.insert(
            id: id,
            cnNo: 'CN-$id',
            saleId: saleId,
            receiptNo: 'RC-$saleId',
            refundSubtotal: 1,
            refundDiscount: 0,
            refundTotal: 1,
            refundMethod: 'เงินสด',
            date: DateTime(2026, 12, 28),
          ),
        );
    await db
        .into(db.returnItems)
        .insert(
          ReturnItemsCompanion.insert(
            returnId: id,
            productId: 'p1',
            name: 'Brake pad',
            qty: qty,
            price: 1,
          ),
        );
  }

  List<String> ids(BillList l) => [for (final b in l.bills) b.bill.sale.id];

  test('Drift build: one local day, newest first, with what came back '
      '(even on a later day)', () async {
    await localSale('before', _from.subtract(const Duration(seconds: 1)));
    await localSale('first', _from);
    await localSale('last', _to.subtract(const Duration(seconds: 1)));
    await localSale('after', _to);
    await localReturn('r1', 'first', 1);
    await localReturn('r2', 'first', 1);

    final list = await BillsRepository(db).getBills(from: _from, to: _to);
    expect(ids(list), ['last', 'first']);
    expect(list.localOnly, isFalse);
    expect(list.bills.last.returnedQty, 2);
    expect(list.bills.last.soldQty, 3);
    expect(list.bills.first.returnedQty, 0);
  });

  test('API build: every page of the shop\'s own day, each bill once, the '
      'stored figures', () async {
    final repo = api((req) {
      final page = int.parse(req.url.queryParameters['page']!);
      if (req.url.path == '/api/v1/returns') {
        return _page([
          {
            'saleId': 'b',
            'items': [
              {'productId': 'p1', 'qty': 1},
            ],
            'id': 'r1',
          },
        ]);
      }
      return page == 1
          ? _page([
              _wireSale('c', DateTime(2026, 12, 26, 15)),
              _wireSale('b', DateTime(2026, 12, 26, 12)),
            ], totalPages: 2)
          // 'b' again: a new bill pushed the pages down meanwhile.
          : _page([
              _wireSale('b', DateTime(2026, 12, 26, 12)),
              _wireSale('a', DateTime(2026, 12, 26, 9), voided: true),
            ], page: 2, totalPages: 2);
    });

    final list = await repo.getBills(from: _from, to: _to);
    expect(ids(list), ['c', 'b', 'a']);
    expect(list.localOnly, isFalse);
    expect(list.bills.map((b) => b.returnedQty), [0, 1, 0]);
    expect(list.bills.any((b) => b.notOnServer), isFalse);
    expect(list.bills.last.bill.sale.voided, isTrue);

    final sale = list.bills.first.bill.sale;
    expect(
      (sale.subtotal, sale.discount, sale.total, sale.mechanicDelta),
      (1000.50, 100.25, 900.25, -50.0),
    );
    expect(sale.paymentAccountId, 'acc1');
    expect(sale.date, DateTime(2026, 12, 26, 15));
    expect(list.bills.first.bill.items.single.price, 333.50);

    final q = sent.first.url.queryParameters;
    expect(DateTime.parse(q['from']!).isAtSameMomentAs(_from), isTrue);
    // The server's `to` is inclusive: the last microsecond before midnight.
    expect(DateTime.parse(q['to']!).isBefore(_to), isTrue);
    expect(
      _to.difference(DateTime.parse(q['to']!)),
      const Duration(microseconds: 1),
    );
    expect(sent.map((r) => r.method).toSet(), {'GET'});
  });

  test('work this device has not sent yet is not lost', () async {
    await localSale('offline', DateTime(2026, 12, 26, 11));
    await localSale('voidedHere', DateTime(2026, 12, 26, 10), voided: true);
    await localSale('returnedHere', DateTime(2026, 12, 26, 9));
    await localReturn('r1', 'returnedHere', 2);
    final repo = api(
      (req) => req.url.path == '/api/v1/returns'
          ? _page([])
          : _page([
              _wireSale('voidedHere', DateTime(2026, 12, 26, 10)),
              _wireSale('returnedHere', DateTime(2026, 12, 26, 9)),
            ]),
    );

    final list = await repo.getBills(from: _from, to: _to);
    expect(ids(list), ['offline', 'voidedHere', 'returnedHere']);
    expect(list.bills.map((b) => b.notOnServer), [true, false, false]);
    expect(list.bills[1].bill.sale.voided, isTrue);
    expect(list.bills[1].bill.sale.voidReason, 'ลูกค้าเปลี่ยนใจ');
    expect(list.bills[1].bill.sale.total, 900.25, reason: 'server figures');
    expect(list.bills[2].returnedQty, 2);
  });

  group('the server does not answer: this device\'s bills, and it says so', () {
    for (final (name, reply) in <(String, http.Response Function())>[
      ('no connection', () => throw http.ClientException('offline')),
      ('503', () => http.Response('{}', 503)),
      ('not our JSON', () => http.Response('<html>login</html>', 200)),
    ]) {
      test(name, () async {
        await localSale('here', DateTime(2026, 12, 26, 11));
        final list = await api((_) => reply()).getBills(from: _from, to: _to);
        expect(ids(list), ['here']);
        expect(list.localOnly, isTrue);
        expect(list.bills.single.notOnServer, isFalse);
      });
    }

    test('known to be away: not asked at all', () async {
      final list = await api(
        (_) => _page([]),
      ).getBills(from: _from, to: _to, askServer: false);
      expect(list.localOnly, isTrue);
      expect(sent, isEmpty);
    });
  });
}
