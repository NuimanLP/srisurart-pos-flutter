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

  /// Sends [input] and loses the answer; [committed]: the server has the bill.
  /// Then asks for it at once, as the screen does, without learning anything.
  Future<void> lose(SaleInput input, {bool committed = true}) async {
    server.nextPost = committed
        ? server.commitThen504
        : (_) async => FakeSalesServer.error(502, 'BAD_GATEWAY');
    await failure(() => open().saveSale(input));
    final get = server.onGet;
    server.onGet = (_) async => FakeSalesServer.error(500, 'INTERNAL');
    final id = (await open().watchUnclearSales().first).last.id;
    expect(await failure(() => open().checkUnclearSale(id)), isNotNull);
    server.onGet = get;
  }

  Future<String> firstId() async =>
      (await open().watchUnclearSales().first).first.id;

  /// As the screen asks: for a bill that is unclear now.
  Future<SaleWithItems?> check([ApiSalesRepository? repo]) async =>
      (await (repo ?? open()).checkUnclearSale(await firstId())).recorded;

  Future<SaleWithItems?> resend([ApiSalesRepository? repo]) async =>
      (await (repo ?? open()).resendUnclearSale(await firstId())).recorded;

  Matcher code(String c) =>
      isA<PosException>().having((e) => e.code, 'code', c);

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

    test('no bill yet is not "not recorded": nothing else is sold, until no '
        'request can still be running', () async {
      late http.Request late;
      server.nextPost = (req) async {
        late = req;
        return http.Response('', 504);
      };
      final repo = open();
      await failure(() => repo.saveSale(input()));
      expect(await failure(() => check(repo)), code('SALE_NOT_FOUND_YET'));

      server.later(const Duration(minutes: 5, seconds: 59));
      expect(await failure(() => check(repo)), code('SALE_NOT_FOUND_YET'));
      expect(
        await failure(() => repo.saveSale(input(product: 'p2'))),
        code('SALE_UNCLEAR'),
      );

      server.post(late); // it arrives now
      expect((await check(repo))!.items.single.productId, 'p1');
      expect(server.totals, ['100.00']);
    });

    test('surely not recorded: the next cart is a new bill, with its own id '
        'and key — also with the same total', () async {
      await lose(input(), committed: false);
      server.later(ApiSalesRepository.notRunningAfter);
      expect(await check(), isNull);
      await open().saveSale(input(product: 'p2'));
      expect(server.bills.values.single['items'], [
        containsPair('productId', 'p2'),
      ]);
      expect(server.sentPairs, hasLength(2));
    });

    test('no time on the answers: never "not recorded", and nothing else is '
        'sold', () async {
      server.time = null;
      await lose(input(), committed: false);
      for (var i = 0; i < 3; i++) {
        expect(await failure(check), code('SALE_NOT_FOUND_YET'));
      }
      expect(
        await failure(() => open().saveSale(input(product: 'p2'))),
        code('SALE_UNCLEAR'),
      );
      // It counts from the first one that has it.
      server.time = DateTime.utc(2027);
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
      server.later(ApiSalesRepository.notRunningAfter);
      expect(await check(), isNull);
    });

    test('the server has not answered since it was sent: the time before that '
        'does not count', () async {
      server.nextPost = (_) async => throw const SocketException('gone');
      await failure(() => open().saveSale(input()));
      server.later(const Duration(hours: 1));
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
    });

    test("the server's clock was set back: it still ends", () async {
      await lose(input(), committed: false);
      server.later(const Duration(days: -400));
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
      server.later(ApiSalesRepository.notRunningAfter);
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
      ('no JSON', () async => http.Response('<html>', 200)),
      ('no bill', () async => http.Response('{"status":"success","data":{}}', 200)),
      ('no connection', () async => throw const SocketException('gone')),
    ]) {
      test('the question fails ($name): still unclear', () async {
        await lose(input());
        server.later(const Duration(days: 1));
        server.onGet = (_) => answer();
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
        ..nextPost = (req) async {
          late = req;
          return http.Response('', 504);
        };
      await failure(() => open().saveSale(input(method: 'เครดิตช่าง')));
      server.later(const Duration(minutes: 1));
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
        ..post(late);
      expect(await check(), isNotNull);
      expect(server.totals, ['100.00']);
    });

    test('refused, then sent again by another tab meanwhile: it stays', () async {
      await lose(input(), committed: false);
      server.later(ApiSalesRepository.notRunningAfter);
      server.nextPost = (_) async {
        server.later(const Duration(seconds: 1));
        server.nextPost = (_) async => http.Response('', 504);
        await failure(resend);
        return FakeSalesServer.error(409, 'OUT_OF_STOCK');
      };
      await failure(resend);
      expect(await open().hasUnclearSale(), isTrue);
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
    });

    test('refused, and the first can no longer arrive: the server is asked, '
        'and the changed bill is a new one', () async {
      server.creditLimit = 50;
      await lose(input(method: 'เครดิตช่าง'), committed: false);
      server.later(ApiSalesRepository.notRunningAfter);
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
        server.later(const Duration(hours: 1));
        server.nextPost = (_) async => FakeSalesServer.error(status, errorCode);
        expect(await failure(resend), isNotNull);

        for (final (status, errorCode) in [
          (401, 'UNAUTHORIZED'),
          (403, 'POS_DEVICE_REQUIRED'),
        ]) {
          server.onGet = (_) async => FakeSalesServer.error(status, errorCode);
          expect(await failure(check), isNotNull);
        }
        expect(
          await failure(() => open().saveSale(input())),
          code('SALE_UNCLEAR'),
        );

        server.onGet = null;
        expect((await check())!.sale.receiptNo, 'RC-1');
        expect(server.totals, ['100.00']);
      });
    }

    test('the wait starts again with every send', () async {
      await lose(input(), committed: false);
      server.later(ApiSalesRepository.notRunningAfter);
      server.nextPost = (_) async => http.Response('', 504);
      await failure(resend);
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
    });
  });

  group('the server does not say what became of it', () {
    Future<http.Response> down(http.Request _) async => http.Response('', 503);

    /// The first bill (p1), for which the server only answers 503.
    Future<String> stuck({bool committed = true}) async {
      await lose(input(), committed: committed);
      server.onGet = down;
      server.later(ApiSalesRepository.notRunningAfter);
      return firstId();
    }

    test('until it can no longer arrive nothing is sold; then other goods are, '
        'its own are not, and the shift can be closed', () async {
      await lose(input());
      server.onGet = down;
      server.later(const Duration(minutes: 5, seconds: 59));
      final till = open();
      expect(
        await failure(() => check(till)),
        isA<PosException>().having((e) => e.message, 'text', contains('1 นาที')),
      );
      expect(
        await failure(() => till.saveSale(input(product: 'p2'))),
        code('SALE_UNCLEAR'),
      );
      expect(await till.hasUnclearSale(), isTrue);
      expect(till.hasParkedAttempt, isTrue);

      server.later(const Duration(seconds: 1));
      expect(
        await failure(() => check(till)),
        isA<PosException>().having(
          (e) => e.message,
          'text',
          contains('ขายสินค้าอื่นต่อได้'),
        ),
      );
      expect(await till.hasUnclearSale(), isFalse);
      expect(till.hasParkedAttempt, isFalse);
      expect(await open().watchUnclearSales().first, hasLength(1));
      expect(await till.unclearSale(selling: {'p1', 'p2'}), isNotNull);
      expect(await till.unclearSale(selling: {'p2'}), isNull);
      await till.saveSale(input(product: 'p2'));
      expect(
        await failure(() => till.saveSale(input(qty: 3))),
        code('SALE_UNCLEAR'),
      );
      expect(server.totals, ['100.00', '100.00']);

      server.onGet = null;
      expect((await check())!.sale.receiptNo, 'RC-1');
      await till.saveSale(input());
      expect(server.totals, hasLength(3));
    });

    test('sent again and again without an answer: the last one counts', () async {
      final id = await stuck(committed: false);
      final till = open();
      expect(await failure(() => check(till)), isNotNull);
      expect(await till.hasUnclearSale(), isFalse);
      for (var minute = 0; minute < 5; minute++) {
        server.nextPost = down;
        expect(await failure(() => till.resendUnclearSale(id)), isNotNull);
        expect(await failure(() => check(till)), isNotNull);
        expect(await till.hasUnclearSale(), isTrue);
        server.later(const Duration(minutes: 1));
      }
      server.later(const Duration(minutes: 5));
      expect(await failure(() => check(till)), isNotNull);
      await till.saveSale(input(product: 'p2'));
      expect(server.totals, ['100.00']);
    });

    test('a re-send that is refused changes nothing of that', () async {
      final id = await stuck();
      final till = open();
      await failure(() => check(till));
      server.nextPost = (_) async =>
          FakeSalesServer.error(403, 'DEVICE_ROLE_FORBIDDEN');
      expect(await failure(() => till.resendUnclearSale(id)), isNotNull);
      expect(await till.hasUnclearSale(), isFalse);
      await till.saveSale(input(product: 'p2'));
      expect(
        await failure(() => till.saveSale(input())),
        code('SALE_UNCLEAR'),
      );
    });

    test('a second bill is lost meanwhile: both are kept, each with its own '
        'goods, and each is settled alone', () async {
      final first = await stuck();
      await failure(check);
      await lose(input(product: 'p2', qty: 2), committed: false);
      final till = open();
      final both = await till.watchUnclearSales().first;
      expect([for (final s in both) s.input.items.single.productId], [
        'p1',
        'p2',
      ]);
      expect(await till.hasUnclearSale(), isTrue);
      expect(
        await failure(() => till.saveSale(input(product: 'p3'))),
        code('SALE_UNCLEAR'),
      );

      server.onGet = down;
      server.later(ApiSalesRepository.notRunningAfter);
      expect(
        await failure(() => till.checkUnclearSale(both.last.id)),
        isNotNull,
      );
      await till.saveSale(input(product: 'p3'));
      for (final p in ['p1', 'p2']) {
        expect(
          await failure(() => till.saveSale(input(product: p))),
          code('SALE_UNCLEAR'),
        );
      }

      server.onGet = null;
      expect((await till.checkUnclearSale(both.last.id)).recorded, isNull);
      await till.saveSale(input(product: 'p2'));
      expect(
        await failure(() => till.saveSale(input())),
        code('SALE_UNCLEAR'),
      );
      expect((await till.checkUnclearSale(first)).recorded, isNotNull);
      expect(await till.watchUnclearSales().first, isEmpty);
      expect(server.bills, hasLength(3));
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
        await failure(() => second.saveSale(input(product: 'p2'))),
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

    test('sent again by another tab while this one gets its 404: unclear', () async {
      await lose(input(), committed: false);
      server.later(ApiSalesRepository.notRunningAfter);
      final other = open();
      final id = (await other.unclearSale())!.id;
      server.onGet = (_) async {
        server.later(const Duration(seconds: 1));
        server.nextPost = (_) async => http.Response('', 504);
        await failure(() => other.resendUnclearSale(id));
        return FakeSalesServer.error(404, 'SALE_NOT_FOUND');
      };
      expect(await failure(check), code('SALE_NOT_FOUND_YET'));
      expect(await open().hasUnclearSale(), isTrue);
    });

    test('ended by another tab: this page still knows that it never learned '
        'the result; a refusal is one', () async {
      server.nextPost = (_) async => http.Response('', 504);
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

    test('a refused first bill leaves none', () async {
      server.nextPost = (_) async => FakeSalesServer.error(409, 'OUT_OF_STOCK');
      await failure(() => open().saveSale(input()));
      expect(await open().hasUnclearSale(), isFalse);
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
