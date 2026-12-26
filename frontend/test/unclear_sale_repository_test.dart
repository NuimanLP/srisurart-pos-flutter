// A bill that was sent and whose result is not known must not be sold a second
// time: not after a refresh, not after a change, not with another answer to the
// credit question — and the shop must still be able to sell.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/errors/pos_exception.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/services/doc_number_service.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';

import 'support/fake_sales_server.dart';

void main() {
  late AppDatabase db;
  late FakeSalesServer server;
  late _BeforeProducts beforeProducts;

  /// A new one is what a refreshed page has: only the database is left.
  ApiSalesRepository open({bool offline = false, SalesRepository? reads}) => ApiSalesRepository(
    api: ApiClient(
      baseUrl: 'http://server.test',
      httpClient: MockClient(server.handle),
    ),
    db: db,
    drift: reads ?? SalesRepository(db),
    isOffline: offline,
    docNumberService: offline ? _Numbers(db: db) : null,
  );

  setUp(() async {
    beforeProducts = _BeforeProducts();
    db = AppDatabase(NativeDatabase.memory().interceptWith(beforeProducts));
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
    String? id,
  }) => SaleInput(
    id: id,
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

  Future<http.Response> down(http.Request _) async => http.Response('', 503);

  Matcher code(String c) =>
      isA<PosException>().having((e) => e.code, 'code', c);

  // The server cannot say what became of it either.
  group('one bill is recorded once', () {
    setUp(() => server.onSettle = down);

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

  group('the answer is lost, and the server is asked by itself', () {
    test('recorded: sold, like any other', () async {
      server.nextPost = server.commitThen504;
      final till = open();
      final sale = await till.saveSale(input(id: 'sale-1'));
      expect(sale.receiptNo, 'RC-1');
      expect((await SalesRepository(db).getSales()).single.sale.id, 'sale-1');
      expect(till.wasLeftUnclear('sale-1'), isFalse);
      expect(await till.hasUnclearSale(), isFalse);
      expect(server.posts, hasLength(1));
      expect(
        server.settles.single.headers['Idempotency-Key'],
        server.posts.single.headers['Idempotency-Key'],
      );
    });

    test('not recorded: a plain failure, for good. The lost request arrives '
        'later and is refused; sold again it is one bill', () async {
      late http.Request late;
      server.nextPost = (req) async {
        late = req;
        return http.Response('', 504);
      };
      final till = open();
      expect(
        await failure(() => till.saveSale(input(id: 'sale-1'))),
        isNotNull,
      );
      expect(till.wasLeftUnclear('sale-1'), isFalse);
      expect(await till.hasUnclearSale(), isFalse);
      await till.saveSale(input(id: 'sale-2'));
      expect(server.post(late).statusCode, 409);
      expect(server.bills.keys, ['sale-2']);
    });

    test('voided already: said, not shown as sold', () async {
      server.nextPost = (req) {
        final answer = server.commitThen504(req);
        server.bills.values.single['voided'] = true;
        return answer;
      };
      expect(await failure(() => open().saveSale(input())), code('SALE_VOIDED'));
      expect(await open().hasUnclearSale(), isFalse);
    });

    test('it is asked once', () async {
      server
        ..nextPost = server.commitThen504
        ..onSettle = down;
      final till = open();
      await failure(() => till.saveSale(input(id: 'sale-1')));
      expect(server.settles, hasLength(1));
      expect(till.wasLeftUnclear('sale-1'), isTrue);
    });

    test('a refusal is an answer: nothing is asked', () async {
      server.nextPost = (_) async => FakeSalesServer.error(409, 'OUT_OF_STOCK');
      await failure(() => open().saveSale(input()));
      expect(server.settles, isEmpty);
      expect(await open().hasUnclearSale(), isFalse);
    });
  });

  /// Sends [input] and learns nothing; [committed]: the server has the bill.
  Future<void> lose(SaleInput input, {bool committed = true}) async {
    final settle = server.onSettle;
    server
      ..onSettle = down
      ..nextPost = committed
          ? server.commitThen504
          : (_) async => FakeSalesServer.error(502, 'BAD_GATEWAY');
    expect(await failure(() => open().saveSale(input)), isNotNull);
    server.onSettle = settle;
  }

  Future<String> firstId() async =>
      (await open().watchUnclearSales().first).first.id;

  /// As the screen asks: for a bill that is unclear now.
  Future<SaleWithItems?> check([ApiSalesRepository? repo]) async =>
      (await (repo ?? open()).checkUnclearSale(await firstId())).recorded;

  Future<SaleWithItems?> resend([ApiSalesRepository? repo]) async =>
      (await (repo ?? open()).resendUnclearSale(await firstId())).recorded;

  group('finding out', () {
    test('recorded: the bill comes back, with its own lines and number', () async {
      await lose(input(qty: 2));
      final bill = await check();
      expect(bill!.sale.receiptNo, 'RC-1');
      expect(bill.items.single.qty, 2);
      expect(await open().unclearSale(), isNull);
      await open().saveSale(input(qty: 2)); // the next customer's
      expect(server.totals, ['200.00', '200.00']);
    });

    test('surely not recorded: the next cart is a new bill, with its own id '
        'and key', () async {
      await lose(input(), committed: false);
      expect(await check(), isNull);
      await open().saveSale(input());
      expect(server.totals, ['100.00']);
      expect(server.sentPairs, hasLength(2));
    });

    test('the answer "not recorded" is lost as well: the same on asking again', () async {
      await lose(input(), committed: false);
      server.onSettle = (req) async {
        server.settle(req);
        return http.Response('', 504);
      };
      expect(await failure(check), isNotNull);
      server.onSettle = null;
      expect(await failure(resend), code('IDEMPOTENCY_KEY_REUSED'));
      expect(await open().hasUnclearSale(), isTrue);
      expect(await check(), isNull);
    });

    test('voided since: said, and settled', () async {
      await lose(input());
      server.bills.values.single['voided'] = true;
      final id = (await open().unclearSale())!.id;
      final result = await open().checkUnclearSale(id);
      expect(result.recorded, isNull);
      expect(result.why, contains('ถูกยกเลิกแล้ว'));
      expect(await open().hasUnclearSale(), isFalse);
    });

    for (final (name, answer) in [
      ('500', () async => FakeSalesServer.error(500, 'INTERNAL')),
      ('401', () async => FakeSalesServer.error(401, 'UNAUTHORIZED')),
      ('still being written', () async => FakeSalesServer.error(503, 'IDEMPOTENCY_KEY_IN_FLIGHT')),
      ('a server without this route', () async => FakeSalesServer.error(404, 'NOT_FOUND')),
      ('no such bill', () async => FakeSalesServer.error(404, 'SALE_NOT_FOUND')),
      ('the key was used for another', () async => FakeSalesServer.error(409, 'IDEMPOTENCY_KEY_REUSED')),
      ('no JSON', () async => http.Response('<html>', 200)),
      for (final data in [
        'null',
        '{}',
        '{"recorded":null}',
        '{"recorded":"false"}',
        '{"recorded":true}',
        '{"recorded":true,"sale":{"id":"another","voided":false}}',
        '{"recorded":true,"sale":{"id":"sale-1"}}',
        '{"recorded":true,"sale":{"id":"sale-1","voided":false}}',
      ])
        (data, () async => http.Response('{"status":"success","data":$data}', 200)),
      ('no connection', () async => throw const SocketException('gone')),
    ]) {
      test('the question fails ($name): still unclear', () async {
        await lose(input(id: 'sale-1'));
        server.onSettle = (_) => answer();
        expect(await failure(check), isNotNull);
        expect(await open().watchUnclearSales().first, hasLength(1));
        expect(
          await failure(() => open().saveSale(input())),
          code('SALE_UNCLEAR'),
        );
        expect(server.posts, hasLength(1));
      });
    }
  });

  group('sending it again', () {
    for (final committed in [true, false]) {
      test('the server ${committed ? 'had it' : 'did not have it'}: one bill, '
          'the same request', () async {
        await lose(input(), committed: committed);
        final bill = await resend();
        expect(bill!.sale.receiptNo, 'RC-1');
        expect(server.totals, ['100.00']);
        expect(server.sentPairs, hasLength(1));
        expect(server.posts.map((r) => r.body).toSet(), hasLength(1));
        expect(await open().hasUnclearSale(), isFalse);
      });
    }

    test('refused while the first can still arrive: it stays open, and the '
        'late first one is the only bill', () async {
      late http.Request late;
      server
        ..creditLimit = 50
        ..onSettle = down
        ..nextPost = (req) async {
          late = req;
          return http.Response('', 504);
        };
      await failure(() => open().saveSale(input(method: 'เครดิตช่าง')));
      expect(
        await failure(resend),
        code('CREDIT_LIMIT_EXCEEDED'),
      );
      expect(
        await failure(
          () => open().saveSale(input(method: 'เครดิตช่าง', override: true)),
        ),
        code('SALE_UNCLEAR'),
      );
      server
        ..creditLimit = 500 // the mechanic has paid
        ..onSettle = null
        ..post(late);
      expect(await check(), isNotNull);
      expect(server.totals, ['100.00']);
    });

    test('refused, then sent again by another tab meanwhile: it stays', () async {
      final till = open();
      server.onSettle = down;
      server.nextPost = (_) async {
        server.nextPost = (_) async => http.Response('', 504);
        await failure(resend);
        return FakeSalesServer.error(409, 'OUT_OF_STOCK');
      };
      await failure(() => till.saveSale(input(id: 'sale-1')));
      expect(await open().hasUnclearSale(), isTrue);
      expect(till.wasLeftUnclear('sale-1'), isTrue);
    });

    test('refused: the server is asked what became of the first, and the '
        'changed bill is a new one', () async {
      server.creditLimit = 50;
      await lose(input(method: 'เครดิตช่าง'), committed: false);
      expect(
        await failure(resend),
        code('CREDIT_LIMIT_EXCEEDED'),
      );
      expect(await open().hasUnclearSale(), isTrue);
      expect(await check(), isNull);
      await open().saveSale(input(method: 'เครดิตช่าง', override: true));
      expect(server.totals, ['100.00']);
      expect(server.sentPairs, hasLength(2));
    });

    for (final (status, errorCode) in [
      (401, 'UNAUTHORIZED'),
      (403, 'POS_DEVICE_REQUIRED'),
      (409, 'OUT_OF_STOCK'),
      (409, 'SALE_ID_REUSED'),
      (409, 'IDEMPOTENCY_KEY_REUSED'),
      (422, 'NO_OPEN_SHIFT'),
      (429, 'RATE_LIMITED'),
      (503, 'IDEMPOTENCY_KEY_IN_FLIGHT'),
    ]) {
      test('refused with $status $errorCode, however late: the bill that was '
          'recorded is not forgotten', () async {
        await lose(input());
        server.nextPost = (_) async => FakeSalesServer.error(status, errorCode);
        expect(await failure(resend), isNotNull);

        for (final (status, errorCode) in [
          (401, 'UNAUTHORIZED'),
          (403, 'POS_DEVICE_REQUIRED'),
        ]) {
          server.onSettle = (_) async => FakeSalesServer.error(status, errorCode);
          expect(await failure(check), isNotNull);
        }
        expect(
          await failure(() => open().saveSale(input())),
          code('SALE_UNCLEAR'),
        );

        server.onSettle = null;
        expect((await check())!.sale.receiptNo, 'RC-1');
        expect(server.totals, ['100.00']);
      });
    }
  });

  group('the server does not say what became of it', () {
    setUp(() => server.onSettle = down);

    test('other goods are sold, its own are not, and the shift cannot be '
        'closed', () async {
      await lose(input());
      final till = open();
      expect(await failure(() => check(till)), isNotNull);
      expect(await till.hasUnclearSale(), isTrue);
      expect(till.hasParkedAttempt, isTrue);
      expect(await till.unclearSale(selling: {'p1', 'p2'}), isNotNull);
      expect(await till.unclearSale(selling: {'p2'}), isNull);
      await till.saveSale(input(product: 'p2'));
      expect(
        await failure(() => till.saveSale(input(qty: 3))),
        code('SALE_UNCLEAR'),
      );
      expect(server.totals, ['100.00', '100.00']);

      server.onSettle = null;
      expect((await check(till))!.sale.receiptNo, 'RC-1');
      expect(await till.hasUnclearSale(), isFalse);
      expect(till.hasParkedAttempt, isFalse);
      await till.saveSale(input());
      expect(server.totals, hasLength(3));
    });

    test('sent again and again without an answer: still one bill', () async {
      await lose(input(), committed: false);
      for (var i = 0; i < 3; i++) {
        server.nextPost = i == 1 ? server.commitThen504 : down;
        expect(await failure(resend), isNotNull);
        expect(await open().hasUnclearSale(), isTrue);
      }
      server.onSettle = null;
      expect(await check(), isNotNull);
      expect(server.totals, ['100.00']);
      expect(server.sentPairs, hasLength(1));
    });

    test('a second bill is lost meanwhile: both are kept, each with its own '
        'goods, and each is settled alone', () async {
      await lose(input());
      await lose(input(product: 'p2', qty: 2), committed: false);
      final till = open();
      final both = await till.watchUnclearSales().first;
      expect([for (final s in both) s.input!.items.single.productId], [
        'p1',
        'p2',
      ]);
      await till.saveSale(input(product: 'p3'));
      for (final p in ['p1', 'p2']) {
        expect(
          await failure(() => till.saveSale(input(product: p))),
          code('SALE_UNCLEAR'),
        );
      }

      server.onSettle = null;
      expect((await till.checkUnclearSale(both.last.id)).recorded, isNull);
      await till.saveSale(input(product: 'p2'));
      expect(
        await failure(() => till.saveSale(input())),
        code('SALE_UNCLEAR'),
      );
      expect((await till.checkUnclearSale(both.first.id)).recorded, isNotNull);
      expect(await till.watchUnclearSales().first, isEmpty);
      expect(server.bills, hasLength(3));
    });

    test('one id is one body: another one under it is refused', () async {
      await lose(input(id: 'sale-1'));
      expect(
        await failure(
          () => open().saveSale(input(id: 'sale-1', product: 'p2')),
        ),
        code('SALE_UNCLEAR'),
      );
      expect(server.posts, hasLength(1));
    });
  });

  group('offline', () {
    setUp(() async {
      for (final id in ['p1', 'p2']) {
        await db.into(db.products).insert(
          ProductsCompanion.insert(
            id: 'x$id',
            partNo: 'X-$id',
            name: id,
            nameTH: id,
            category: 'c',
            brand: 'b',
            price: 100,
            cost: 50,
            stock: 5,
            minStock: 1,
          ),
        );
      }
    });

    test('kept as an offline bill under its own id and key', () async {
      await lose(input(product: 'xp1'));
      final sent = server.posts.single;
      final bill = await resend(open(offline: true));
      final op = await db.select(db.outboxOps).getSingle();
      expect(bill!.sale.soldOffline, isTrue);
      expect(op.idempotencyKey, sent.headers['Idempotency-Key']);
      expect(jsonDecode(op.payload)['id'], (jsonDecode(sent.body) as Map)['id']);
      expect(await open().hasUnclearSale(), isFalse);
    });

    test('other goods are sold meanwhile, as a bill of their own; the same '
        'goods are not', () async {
      await lose(input(product: 'xp1'));
      final sent = jsonDecode(server.posts.single.body) as Map;
      final till = open(offline: true);
      expect(
        await failure(() => till.saveSale(input(product: 'xp1', qty: 2))),
        code('SALE_UNCLEAR'),
      );
      expect(await till.unclearSale(selling: {'xp1', 'xp2'}), isNotNull);
      expect(await till.unclearSale(selling: {'xp2'}), isNull);
      final other = await till.saveSale(input(product: 'xp2'));
      expect(other.id, isNot(sent['id']));
      expect((await till.unclearSale())!.id, sent['id']);
    });

    test('another tab was told "not recorded" while this one waited for the '
        'bill to be stored: not queued here, the goods are on sale again', () async {
      await lose(input(product: 'xp1'), committed: false);
      final id = await firstId();
      beforeProducts.run = () async => expect(await check(), isNull);
      expect(
        await failure(() => open(offline: true).resendUnclearSale(id)),
        code('SALE_SETTLED_ELSEWHERE'),
      );
      expect(await db.select(db.outboxOps).get(), isEmpty);
      expect(await db.select(db.sales).get(), isEmpty);
    });

    test('what cannot be stored stays unclear', () async {
      await lose(input(product: 'xp1', qty: 6)); // more than this till has
      expect(await failure(() => resend(open(offline: true))), isNotNull);
      expect(await db.select(db.outboxOps).get(), isEmpty);
      expect(await open().hasUnclearSale(), isTrue);
    });
  });

  group('the entry', () {
    Future<void> put(String value) => db
        .into(db.appMeta)
        .insertOnConflictUpdate(
          AppMetaCompanion.insert(key: 'unclear_sale:x', value: value),
        );

    test('unreadable: told once, counts as unclear, then sells', () async {
      await put('{"id":1');
      final repo = open();
      expect(await repo.hasUnclearSale(), isTrue);
      expect(
        await failure(() => repo.saveSale(input())),
        code('UNCLEAR_SALE_UNREADABLE'),
      );
      expect(server.posts, isEmpty);
      await repo.saveSale(input());
      expect(server.totals, ['100.00']);
    });

    for (final (what, stored) in [
      ('the body', '"body":"?","cart":null'),
      ('a line', '"body":{"items":[{}]},"cart":null'),
      ('the cart', '"body":null,"cart":7'),
    ]) {
      for (final recorded in [true, false]) {
        test('$what is damaged: it stops no sale, and its key still settles it '
            '(${recorded ? 'recorded' : 'not recorded'})', () async {
          await put('{"key":"k1",$stored}');
          final till = open();
          expect((await till.unclearSale())!.input, isNull);
          expect(await till.hasUnclearSale(), isTrue);
          await till.saveSale(input());

          if (recorded) {
            server.bills['x'] = {
              ...jsonDecode(server.posts.single.body) as Map<String, dynamic>,
              'id': 'x',
            };
          }
          final bill = (await till.checkUnclearSale('x')).recorded;
          expect(bill?.sale.receiptNo, recorded ? 'RC-2' : null);
          expect(server.settles.single.headers['Idempotency-Key'], 'k1');
          expect(await till.hasUnclearSale(), isFalse);
        });
      }
    }

    test('left by the version before this one: read, and settled', () async {
      await lose(input(id: 'x'));
      final now = await (db.select(db.appMeta)
            ..where((t) => t.key.equals('unclear_sale:x')))
          .getSingle();
      await put(
        jsonEncode({
          ...(jsonDecode(now.value) as Map)..remove('again'),
          'id': 'x',
          'send': 'some-uuid',
          'since': '2026-12-26T02:00:00.000Z',
          'gone': true,
        }),
      );
      final till = open();
      expect(
        await failure(() => till.saveSale(input())),
        code('SALE_UNCLEAR'),
      );
      expect((await check(till))!.sale.receiptNo, 'RC-1');
    });

    // `UnclearSaleStore._decode` of the release before (main e4a7e263). It drops
    // what it cannot read, and the goods could then be sold again.
    test('a page of the version before can read it, and takes every sending '
        'for a new one', () async {
      server
        ..nextPost = down
        ..onSettle = down;
      final till = open();
      await failure(() => till.saveSale(input(id: 'x')));
      Future<String> readThere() async {
        final row = await (db.select(
          db.appMeta,
        )..where((t) => t.key.equals('unclear_sale:x'))).getSingle();
        final json = jsonDecode(row.value) as Map<String, dynamic>;
        expect(json['id'] as String, 'x');
        expect(json['key'] as String, server.posts.first.headers['Idempotency-Key']);
        expect(json['body'] as Map<String, dynamic>, contains('items'));
        expect(json['cart'] as Map<String, dynamic>?, isNull);
        expect(json['since'] as String?, isNull); // its wait starts from nothing
        expect(json['gone'] as bool, isFalse); // it can still arrive
        return json['send'] as String;
      }

      final first = await readThere();
      server.nextPost = down;
      await failure(() => till.resendUnclearSale('x'));
      // That page ends an entry only while `send` is what it was when it asked.
      expect(await readThere(), isNot(first));
    });

    test('sent again by a page of the version before, and refused here: it '
        'stays', () async {
      final answer = Completer<void>();
      server
        ..nextPost = (req) async {
          await answer.future;
          return FakeSalesServer.error(409, 'INSUFFICIENT_STOCK');
        }
        ..onSettle = down;
      final till = open();
      final sold = failure(() => till.saveSale(input(id: 'x')));
      await pumpEventQueue();
      final row = await (db.select(
        db.appMeta,
      )..where((t) => t.key.equals('unclear_sale:x'))).getSingle();
      await put(
        jsonEncode({
          ...(jsonDecode(row.value) as Map)..remove('again'),
          'id': 'x',
          'send': 'some-uuid',
          'gone': false,
        }),
      );
      answer.complete();
      await sold;
      expect(till.wasLeftUnclear('x'), isTrue);
      expect(await till.hasUnclearSale(), isTrue);
    });

    test('cannot be written: nothing is sent', () async {
      await db.customStatement(
        "CREATE TRIGGER full BEFORE INSERT ON app_meta BEGIN SELECT RAISE(ABORT, 'full'); END",
      );
      expect(
        await failure(() => open().saveSale(input())),
        code('LOCAL_STORE_FAILED'),
      );
      expect(server.posts, isEmpty);
    });

    test('two tabs: the second cannot replace it, and what one settles the '
        'other does not report as failed', () async {
      final first = open();
      final answer = Completer<http.Response>();
      server.nextPost = (req) {
        server.post(req);
        return answer.future;
      };
      final sale = first.saveSale(input());
      await pumpEventQueue();
      expect(await first.unclearSale(), isNull); // on its way, not unclear
      expect(first.hasParkedAttempt, isFalse);

      final second = open();
      expect(
        await failure(() => second.saveSale(input(qty: 2))),
        code('SALE_UNCLEAR'),
      );
      expect(await check(second), isNotNull);
      answer.complete(http.Response('', 504));
      expect((await sale).receiptNo, 'RC-1');
      expect(server.totals, ['100.00']);
    });

    test('settled by another tab: this one is told what that one found', () async {
      await lose(input());
      final id = (await open().unclearSale())!.id;
      await resend();
      expect((await open().checkUnclearSale(id)).recorded!.sale.id, id);
      expect((await open().resendUnclearSale(id)).recorded!.sale.id, id);
      expect(server.totals, ['100.00']);
    });

    for (final again in [false, true]) {
      test('recorded offline by another tab, and voided there '
          '(${again ? 're-send' : 'check'}): said, not shown as sold', () async {
        await lose(input());
        final id = await firstId();
        final other = open(offline: true);
        await other.resendUnclearSale(id);
        await other.voidSaleOffline(id, 'x');
        final till = open();
        final result = again
            ? await till.resendUnclearSale(id)
            : await till.checkUnclearSale(id);
        expect(result.recorded, isNull);
        expect(result.why, contains('ถูกยกเลิกแล้ว'));
      });

      test('recorded by another tab between the two looks '
          '(${again ? 're-send' : 'check'}): seen as recorded', () async {
        await lose(input());
        final id = (await open().unclearSale())!.id;
        final other = open();
        final till = open(reads: _Between(db, () => other.checkUnclearSale(id)));
        final result = again
            ? await till.resendUnclearSale(id)
            : await till.checkUnclearSale(id);
        expect(result.recorded!.sale.id, id);
        expect(server.totals, ['100.00']);
      });

      test('ended by another tab, no bill here (${again ? 're-send' : 'check'}): '
          'unclear, never "not recorded"', () async {
        await lose(input());
        final till = open();
        final id = (await till.unclearSale())!.id;
        await db.delete(db.appMeta).go();
        expect(
          await failure(
            () => again ? till.resendUnclearSale(id) : till.checkUnclearSale(id),
          ),
          code('SALE_SETTLED_ELSEWHERE'),
        );
        expect(server.posts, hasLength(1));
      });
    }

    test('sent again by another tab while this one is told "not recorded": '
        'that holds for both requests', () async {
      await lose(input(), committed: false);
      final other = open();
      final id = await firstId();
      late http.Request late;
      server.onSettle = (req) async {
        server
          ..onSettle = down
          ..nextPost = (r) async {
            late = r;
            return http.Response('', 504);
          };
        await failure(() => other.resendUnclearSale(id));
        return server.settle(req);
      };
      expect(await check(), isNull);
      expect(await open().hasUnclearSale(), isFalse);
      expect(server.post(late).statusCode, 409);
      expect(server.bills, isEmpty);
    });

    test('ended by another tab: this page still knows that it never learned '
        'the result; a refusal is one', () async {
      server
        ..nextPost = down
        ..onSettle = down;
      final till = open();
      final sent = input(id: 'sale-1');
      await failure(() => till.saveSale(sent));
      await db.delete(db.appMeta).go();
      expect(till.wasLeftUnclear('sale-1'), isTrue);

      server.nextPost = (_) async => FakeSalesServer.error(409, 'OUT_OF_STOCK');
      await failure(() => till.saveSale(input(id: 'sale-2')));
      expect(till.wasLeftUnclear('sale-2'), isFalse);
    });

    test('refused here, but another tab had sent it again and it was recorded: '
        'not a plain refusal', () async {
      final till = open();
      server.nextPost = (_) async {
        await resend();
        await db.delete(db.saleItems).go(); // what that tab wrote is not
        await db.delete(db.sales).go(); // what is looked at here
        return FakeSalesServer.error(409, 'OUT_OF_STOCK');
      };
      expect(
        await failure(() => till.saveSale(input(id: 'sale-1'))),
        code('OUT_OF_STOCK'),
      );
      expect(server.totals, ['100.00']);
      expect(till.wasLeftUnclear('sale-1'), isTrue);
    });

    test('a refreshed page counts it as unsent', () async {
      await lose(input());
      final repo = open();
      await pumpEventQueue();
      expect(repo.hasParkedAttempt, isTrue);
      expect(await repo.watchUnclearSales().first, hasLength(1));
    });
  });
}

class _Numbers extends DocNumberService {
  _Numbers({required super.db});

  var _next = 0;

  @override
  Future<String> issueOffline({required String docType, DateTime? now}) async =>
      'RC01-6912-${'${++_next}'.padLeft(4, '0')}';
}

/// Lets [run] go first, once, when the products are read.
class _BeforeProducts extends QueryInterceptor {
  Future<void> Function()? run;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final first = statement.contains('"products"') ? run : null;
    if (first != null) run = null;
    await first?.call();
    return super.runSelect(executor, statement, args);
  }
}

/// Lets [meanwhile] go first, once, right after this one looked for the bill.
class _Between extends SalesRepository {
  _Between(super.db, this.meanwhile);

  final Future<void> Function() meanwhile;
  var _done = false;

  @override
  Future<List<SaleWithItems>> getSalesByIds(Iterable<String> ids) async {
    final found = await super.getSalesByIds(ids);
    if (!_done) {
      _done = true;
      unawaited(Zone.root.run(meanwhile));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return found;
  }
}
