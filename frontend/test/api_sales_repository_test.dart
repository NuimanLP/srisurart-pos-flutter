// ApiSalesRepository (#56) — the server owns the numbers, Drift only remembers them.
//
// Every assertion here is written so that it FAILS if the client computed
// anything itself. The mock deliberately answers with figures the client's own
// arithmetic could never produce (stock 3 after selling 2 from 10, 7 points on a
// ฿200 bill where `floor(total/10)` is 20), so a repository that quietly fell
// back to `saveSale`'s local maths would be caught rather than congratulated.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/core/network/api_exception.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api/api_sales_repository.dart';
import 'package:srisurart_pos/data/repositories/sales_repository.dart';
import 'package:srisurart_pos/data/services/doc_number_service.dart';
import 'package:srisurart_pos/data/storage/token_storage.dart';
import 'package:srisurart_pos/data/sync/sync_facade.dart';
import 'package:srisurart_pos/data/sync/sync_service.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';
import 'package:srisurart_pos/domain/models/auth_models.dart';
import 'support/test_ids.dart';

class _MemoryTokenStorage implements TokenStorage {
  String? accessToken = 'access-1';
  String? refreshToken = 'refresh-1';
  String? deviceToken;
  AuthUser? user;

  @override
  Future<String?> getAccessToken() async => accessToken;
  @override
  Future<void> setAccessToken(String? t) async => accessToken = t;
  @override
  Future<String?> getRefreshToken() async => refreshToken;
  @override
  Future<void> setRefreshToken(String? t) async => refreshToken = t;
  @override
  Future<String?> getDeviceToken() async => deviceToken;
  @override
  Future<void> setDeviceToken(String? t) async => deviceToken = t;
  @override
  Future<AuthUser?> getUser() async => user;
  @override
  Future<void> setUser(AuthUser? u) async => user = u;
  @override
  Future<void> clearAuthTokens() async {
    accessToken = null;
    refreshToken = null;
  }

  @override
  Future<void> clearAll() async => clearAuthTokens();
}

/// A `TokenStorage` whose refresh-token read throws
/// [TokenStoreUnavailableException] — the web IndexedDB token store being
/// unreachable on the 401→refresh path. `getAccessToken` still answers
/// normally: only the refresh/device tokens ever live in that store.
class _TokenStoreUnavailableStorage implements TokenStorage {
  String? accessToken = 'access-1';

  @override
  Future<String?> getAccessToken() async => accessToken;
  @override
  Future<void> setAccessToken(String? t) async => accessToken = t;
  @override
  Future<String?> getRefreshToken() async =>
      throw const TokenStoreUnavailableException();
  @override
  Future<void> setRefreshToken(String? t) async =>
      throw const TokenStoreUnavailableException();
  @override
  Future<String?> getDeviceToken() async =>
      throw const TokenStoreUnavailableException();
  @override
  Future<void> setDeviceToken(String? t) async =>
      throw const TokenStoreUnavailableException();
  @override
  Future<AuthUser?> getUser() async => null;
  @override
  Future<void> setUser(AuthUser? u) async {}
  @override
  Future<void> clearAuthTokens() async {}
  @override
  Future<void> clearAll() async {}
}

String _ok(Map<String, dynamic> data) =>
    jsonEncode({'status': 'success', 'data': data});

String _err(String code, String message) => jsonEncode({
  'status': 'error',
  'error': {'code': code, 'message': message},
});

void main() {
  late AppDatabase db;
  late List<http.Request> sent;

  /// Rebuilds the repository around a mock that answers `/sales` with [handler].
  /// The refresh endpoint always succeeds, so `ApiClient`'s 401 path is available
  /// to any test that wants it.
  ApiSalesRepository repoWith(
    Future<http.Response> Function(http.Request req) handler, {
    Duration writeTimeout = ApiClient.defaultWriteTimeout,
    SyncService? syncService,
    DocNumberService? docNumberService,
  }) {
    final client = MockClient((req) async {
      sent.add(req);
      if (req.url.path.endsWith('/auth/refresh')) {
        return http.Response(
          jsonEncode({'accessToken': 'access-2', 'refreshToken': 'refresh-2'}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return handler(req);
    });
    return ApiSalesRepository(
      api: ApiClient(
        baseUrl: 'http://server.test',
        httpClient: client,
        tokenStorage: _MemoryTokenStorage(),
        writeTimeout: writeTimeout,
      ),
      db: db,
      drift: SalesRepository(db),
      syncService: syncService,
      docNumberService: docNumberService,
    );
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    sent = [];
    // A clean, known world — the seed rows are left alone and never touched.
    await db
        .into(db.products)
        .insert(
          ProductsCompanion.insert(
            id: 'tp1',
            partNo: 'TP-1',
            name: 'Brake Pad',
            nameTH: 'ผ้าเบรก',
            category: 'เบรก',
            brand: 'X',
            price: 100,
            cost: 60,
            stock: 10,
            minStock: 1,
          ),
        );
    await db
        .into(db.customers)
        .insert(
          CustomersCompanion.insert(
            id: 'tc1',
            code: 'C-1',
            name: 'Somchai',
            nameTH: 'สมชาย',
            createdAt: '2026-01-01',
            points: const Value(0),
            totalSpend: const Value(0),
          ),
        );
    await db
        .into(db.mechanics)
        .insert(
          MechanicsCompanion.insert(
            id: 'tm1',
            code: 'M-1',
            name: 'Chang',
            createdAt: '2026-01-01',
            creditLimit: const Value(5000),
            creditBalance: const Value(0),
          ),
        );
    // An open drawer: since 2026-09-13 the API build sells only with one. Its id
    // is nothing the server answers with, so it cannot pass for `shiftId` below.
    await db
        .into(db.shifts)
        .insert(
          ShiftsCompanion.insert(
            id: 'tsh-local-open',
            dateStr: '2026-09-12',
            startingCash: 500,
            openedAt: DateTime(2026, 9, 12, 8),
            isActive: const Value(true),
          ),
        );
  });

  tearDown(() async => db.close());

  /// Two pads at ฿100 — the client's own arithmetic would be stock 8,
  /// points 20, spend 200, credit 200. The mock answers none of those.
  SaleInput input({
    String paymentMethod = 'เงินสด',
    bool overrideCreditLimit = false,
    double total = 200,
    String? mechanicId = 'tm1',
    String? mechanicName = 'ช่างเอ',
    String? quoteId,
    double mechanicDelta = -15,
    // The bill's own id; pressed again, it is the same one.
    String? id = '01900000-0000-7000-8000-000000000001',
  }) => SaleInput(
    id: id,
    subtotal: 200,
    discount: 0,
    total: total,
    paymentMethod: paymentMethod,
    overrideCreditLimit: overrideCreditLimit,
    customerId: 'tc1',
    customerName: 'สมชาย',
    mechanicId: mechanicId,
    mechanicName: mechanicName,
    mechanicDelta: mechanicDelta,
    quoteId: quoteId,
    items: const [
      SaleLineInput(
        productId: 'tp1',
        name: 'Brake Pad',
        qty: 2,
        price: 100,
        partNo: 'TP-1',
        nameTH: 'ผ้าเบรก',
      ),
    ],
  );

  Map<String, dynamic> created({String id = 's-server'}) => {
    'id': id,
    'receiptNo': 'RC-00042',
    'total': '200.00',
    // 7, not floor(200/10) = 20.
    'pointsGranted': 7,
    'date': '2026-09-12T03:00:00.000Z',
    // 3, not 10 - 2 = 8.
    'products': [
      {'id': 'tp1', 'stock': 3},
    ],
    'mechanicCreditBalanceAfter': '1234.50',
    'customerAfter': {'id': 'tc1', 'points': 41, 'totalSpend': '999.50'},
    // ── #82's four new fields ──
    // The drawer the server filed the bill under; this device's own open shift
    // is `tsh-local-open`, so nothing local could have produced it.
    'shiftId': 'shift-server-9',
    // 58.25, not the local `products.cost` of 60.
    'items': [
      {'lineNo': 1, 'productId': 'tp1', 'costAtSale': '58.25'},
    ],
    // stockAfter 3 again — the same number no local `10 - 2` can reach.
    'movements': [
      {
        'id': 'mv-server-1',
        'productId': 'tp1',
        'partNo': 'TP-1',
        'name': 'Brake Pad',
        'delta': -2,
        'type': 'sale',
        'note': 'RC-00042',
        'stockAfter': 3,
        'date': '2026-09-12T03:00:00.000Z',
      },
    ],
    // All four totals, none of them reachable from a ฿200 bill with a -15
    // mechanic delta: the client would say 200 / 15 / 0.
    'mechanicAfter': {
      'id': 'tm1',
      'totalSales': '4321.00',
      'totalDiscount': '77.25',
      'totalMarkup': '13.75',
      'creditBalance': '1234.50',
    },
  };

  /// The same bill as answered by a server that has not shipped #82 yet: no
  /// `shiftId`, no `items`, no `movements`, no `mechanicAfter`.
  Map<String, dynamic> createdPre82() => created()
    ..remove('shiftId')
    ..remove('items')
    ..remove('movements')
    ..remove('mechanicAfter');

  test(
    'AC3 — every patched number is the SERVER\'s, never the client\'s arithmetic',
    () async {
      late Map<String, dynamic> body;
      final repo = repoWith((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      final sale = await repo.saveSale(input());

      // ── The bill the screen prints ──
      final sales = await db.select(db.sales).get();
      expect(sales, hasLength(1));
      expect(sale.id, 's-server');
      expect(sale.receiptNo, 'RC-00042');
      expect(sale.total, 200);
      expect(sale.pointsGranted, 7); // server's, not 20
      expect(sale.date, DateTime.parse('2026-09-12T03:00:00.000Z').toLocal());
      expect(sales.single.receiptNo, 'RC-00042');
      expect(sales.single.pointsGranted, 7);
      // #82: the drawer the SERVER filed it under. A locally-chosen value could
      // only have been this device's `tsh-local-open`.
      expect(sale.shiftId, 'shift-server-9');
      expect(sales.single.shiftId, 'shift-server-9');

      // ── The cache ──
      final p = await (db.select(
        db.products,
      )..where((t) => t.id.equals('tp1'))).getSingle();
      expect(p.stock, 3, reason: 'server value; local maths would give 8');
      // Not stamped locally: `updatedAt` is #55's sync cursor and the response
      // carries none.
      expect(p.updatedAt, isNull);

      final c = await (db.select(
        db.customers,
      )..where((t) => t.id.equals('tc1'))).getSingle();
      expect(c.points, 41); // not 0 + 20
      expect(c.totalSpend, 999.5); // not 0 + 200

      final m = await (db.select(
        db.mechanics,
      )..where((t) => t.id.equals('tm1'))).getSingle();
      expect(m.creditBalance, 1234.5); // not 0 (cash bill) and not 0 + 200
      // #82: all four running totals, not just the balance. None of these is
      // reachable from this cart — the client's own sums would be 200 / 15 / 0.
      expect(m.totalSales, 4321);
      expect(m.totalDiscount, 77.25);
      expect(m.totalMarkup, 13.75);
      // 🔴 The legacy alias of totalDiscount (#11): the server never writes it,
      // so neither may the client.
      expect(m.totalCredit, 0);

      // ── Lines and the stock log ──
      final lines = await db.select(db.saleItems).get();
      expect(lines, hasLength(1));
      expect(lines.single.saleId, 's-server');
      expect(lines.single.qty, 2);
      expect(
        lines.single.costAtSale,
        58.25,
        reason: "the server's locked cost; local products.cost is 60",
      );

      final mv = await db.select(db.movements).get();
      expect(mv, hasLength(1));
      expect(mv.single.id, 'mv-server-1'); // the server's row id, not newUuid()
      expect(mv.single.type, 'sale');
      expect(mv.single.delta, -2);
      expect(mv.single.stockAfter, 3, reason: 'server value; local maths says 8');
      expect(mv.single.note, 'RC-00042');
      expect(mv.single.date, DateTime.parse('2026-09-12T03:00:00.000Z').toLocal());

      // ── The wire ──
      expect(body['id'], matches(uuidV7));
      expect(body['subtotal'], '200.00');
      expect(body['total'], '200.00');
      expect(body['mechanicDelta'], '-15.00');
      expect(body['items'], hasLength(1));
      expect((body['items'] as List).single['lineNo'], 1);
      expect((body['items'] as List).single['price'], '100.00');
      // Server-owned fields the client must never claim.
      expect(body.containsKey('receiptNo'), isFalse);
      expect(body.containsKey('shiftId'), isFalse);
    },
  );

  test(
    '#82 — costAtSale is joined on lineNo, so the same product twice keeps two costs',
    () async {
      // The case a `productId` join silently corrupts: one bill, the same part
      // on two lines, sold at two prices and (because the shop received stock
      // between them) recorded at two costs. Joining on productId would hand
      // both lines whichever entry it read last — 71.50 here — and the bill's
      // profit would be wrong in a way no screen could show.
      const twoLines = SaleInput(
        subtotal: 180,
        discount: 0,
        total: 180,
        paymentMethod: 'เงินสด',
        items: [
          SaleLineInput(
            productId: 'tp1',
            name: 'Brake Pad',
            qty: 1,
            price: 100,
            partNo: 'TP-1',
            nameTH: 'ผ้าเบรก',
          ),
          SaleLineInput(
            productId: 'tp1',
            name: 'Brake Pad',
            qty: 1,
            price: 80,
            partNo: 'TP-1',
            nameTH: 'ผ้าเบรก',
          ),
        ],
      );

      late Map<String, dynamic> body;
      final repo = repoWith((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          _ok(
            created()
              ..['total'] = '180.00'
              // Out of order on purpose: the join must use lineNo, not the
              // order the list happens to arrive in either.
              ..['items'] = [
                {'lineNo': 2, 'productId': 'tp1', 'costAtSale': '71.50'},
                {'lineNo': 1, 'productId': 'tp1', 'costAtSale': '58.25'},
              ],
          ),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await repo.saveSale(twoLines);

      // The lineNo the client sent is the join key, so pin it on the wire too.
      final wireLines = (body['items'] as List).cast<Map<String, dynamic>>();
      expect(wireLines.map((l) => l['lineNo']), [1, 2]);
      expect(wireLines.map((l) => l['price']), ['100.00', '80.00']);

      final lines =
          await (db.select(db.saleItems)
                ..orderBy([(t) => OrderingTerm.asc(t.rowId)]))
              .get();
      expect(lines, hasLength(2));
      expect(lines[0].price, 100);
      expect(lines[0].costAtSale, 58.25);
      expect(lines[1].price, 80);
      expect(
        lines[1].costAtSale,
        71.5,
        reason: 'a productId join would have given this line 58.25 or 71.50 twice',
      );
    },
  );

  test(
    '#82 — a response WITHOUT the new fields leaves those rows stale and does not throw',
    () async {
      // A server that has not shipped #82 yet. Absent must mean "stale", never
      // "compute it here" (ADR-0010 §3) — and it must certainly not put an
      // exception in front of the counter.
      await (db.update(db.mechanics)..where((t) => t.id.equals('tm1'))).write(
        const MechanicsCompanion(
          totalSales: Value(11.11),
          totalDiscount: Value(22.22),
          totalMarkup: Value(33.33),
        ),
      );

      final repo = repoWith(
        (req) async => http.Response(
          _ok(createdPre82()),
          201,
          headers: {'content-type': 'application/json'},
        ),
      );

      final sale = await repo.saveSale(input());

      // The bill itself still lands, with everything the old response does carry.
      expect(sale.receiptNo, 'RC-00042');
      expect(sale.pointsGranted, 7);
      expect(sale.shiftId, isNull, reason: 'unknown here, not guessed locally');

      expect(
        (await db.select(db.saleItems).get()).single.costAtSale,
        isNull,
        reason: 'no cost in the response; local products.cost would be a guess',
      );
      expect(
        await db.select(db.movements).get(),
        isEmpty,
        reason: 'movements are not in the response and must not be synthesised',
      );

      final m = await (db.select(
        db.mechanics,
      )..where((t) => t.id.equals('tm1'))).getSingle();
      expect(m.totalSales, 11.11, reason: 'stale, not moved by local arithmetic');
      expect(m.totalDiscount, 22.22);
      expect(m.totalMarkup, 33.33);
      // The legacy field still comes back and is still honoured.
      expect(m.creditBalance, 1234.5);
    },
  );

  test(
    'AC2 — one Idempotency-Key survives ApiClient\'s 401 refresh retry',
    () async {
      var attempts = 0;
      final repo = repoWith((req) async {
        attempts++;
        if (attempts == 1) {
          return http.Response(
            _err('UNAUTHENTICATED', 'token expired'),
            401,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await repo.saveSale(input());

      final salePosts = sent
          .where((r) => r.url.path == '/api/v1/sales')
          .toList();
      expect(salePosts, hasLength(2), reason: '401 → refresh → retry');
      final keys = salePosts.map((r) => r.headers['Idempotency-Key']).toSet();
      expect(keys, hasLength(1));
      expect(keys.single, isNotNull);
      // The bill's own id is the server's second idempotency key — same too.
      final ids = salePosts
          .map((r) => (jsonDecode(r.body) as Map)['id'])
          .toSet();
      expect(ids, hasLength(1));

      expect(await db.select(db.sales).get(), hasLength(1));
    },
  );

  test(
    'AC4 — a 409 INSUFFICIENT_STOCK shows all three lines and writes nothing',
    () async {
      const thai =
          'สต็อกไม่พอ:\n'
          'ผ้าเบรกหน้า: สต็อก 0 แต่ต้องการ 1\n'
          'กรองน้ำมัน: สต็อก 2 แต่ต้องการ 5\n'
          'หัวเทียน: ไม่พบในสต็อก';
      final repo = repoWith(
        (req) async => http.Response(
          _err('INSUFFICIENT_STOCK', thai),
          409,
          headers: {'content-type': 'application/json'},
        ),
      );

      Object? thrown;
      try {
        await repo.saveSale(input());
      } catch (e) {
        thrown = e;
      }

      final msg = thrown.toString().replaceFirst('Exception: ', '');
      expect(msg, thai);
      expect(msg.split('\n'), hasLength(4));
      expect(msg, contains('ผ้าเบรกหน้า: สต็อก 0 แต่ต้องการ 1'));
      expect(msg, contains('กรองน้ำมัน: สต็อก 2 แต่ต้องการ 5'));
      expect(msg, contains('หัวเทียน: ไม่พบในสต็อก'));

      expect(await db.select(db.sales).get(), isEmpty);
      expect(await db.select(db.saleItems).get(), isEmpty);
      final p = await (db.select(
        db.products,
      )..where((t) => t.id.equals('tp1'))).getSingle();
      expect(p.stock, 10, reason: 'nothing may be patched on a refusal');
    },
  );

  test(
    'AC7 — a 403 DEVICE_ROLE_FORBIDDEN surfaces เครื่องนี้ขายของไม่ได้',
    () async {
      final repo = repoWith(
        (req) async => http.Response(
          // Exactly what `DeviceRoleForbiddenException` renders.
          _err('DEVICE_ROLE_FORBIDDEN', 'เครื่องนี้ขายของไม่ได้'),
          403,
          headers: {'content-type': 'application/json'},
        ),
      );

      Object? thrown;
      try {
        await repo.saveSale(input());
      } catch (e) {
        thrown = e;
      }
      expect(
        thrown.toString().replaceFirst('Exception: ', ''),
        'เครื่องนี้ขายของไม่ได้',
      );
    },
  );

  test(
    'what reaches the screen is a plain Exception, never an ApiException',
    () async {
      final repo = repoWith(
        (req) async => http.Response(
          _err('TOTAL_MISMATCH', 'totals do not add up'),
          409,
          headers: {'content-type': 'application/json'},
        ),
      );

      Object? thrown;
      try {
        await repo.saveSale(input());
      } catch (e) {
        thrown = e;
      }

      expect(thrown, isA<Exception>());
      expect(thrown, isNot(isA<ApiException>()));
      final msg = thrown.toString().replaceFirst('Exception: ', '');
      // The screens render exactly this string; an ApiException would have put
      // `ApiException(status: 409, code: …)` on the counter's screen.
      expect(msg, 'ยอดเงินไม่ตรงกัน กรุณาทำรายการใหม่');
      expect(msg, isNot(contains('ApiException')));
    },
  );

  group('TokenStoreUnavailableException on the 401→refresh path (#token-store-unavailable)', () {
    test(
      'surfaces as-is — not UNREADABLE_RESPONSE, not queued offline',
      () async {
        // Simulates the web token store (IndexedDB) being unreachable when a
        // 401 triggers `ApiClient`'s refresh. The repository must never read
        // this as "the server answered and probably committed" (#413).
        final repo = ApiSalesRepository(
          api: ApiClient(
            baseUrl: 'http://server.test',
            httpClient: MockClient((req) async {
              sent.add(req);
              throw const TokenStoreUnavailableException();
            }),
            tokenStorage: _MemoryTokenStorage(),
          ),
          db: db,
          drift: SalesRepository(db),
        );

        await expectLater(
          () => repo.saveSale(input()),
          throwsA(isA<TokenStoreUnavailableException>()),
        );

        expect(await db.select(db.sales).get(), isEmpty);
        expect(await db.select(db.outboxOps).get(), isEmpty);
      },
    );

    test(
      'the till shows the exception\'s own Thai sentence, not "ยังไม่ได้เชื่อมต่อ"',
      () async {
        final repo = ApiSalesRepository(
          api: ApiClient(
            baseUrl: 'http://server.test',
            httpClient: MockClient((req) async => http.Response('', 401)),
            tokenStorage: _TokenStoreUnavailableStorage(),
          ),
          db: db,
          drift: SalesRepository(db),
        );

        Object? thrown;
        try {
          await repo.saveSale(input());
        } catch (e) {
          thrown = e;
        }
        expect(thrown, isA<TokenStoreUnavailableException>());
        expect(thrown.toString(), TokenStoreUnavailableException.message);
      },
    );

    test(
      'the attempt stays parked: once the store is reachable again a retry '
      'reuses the SAME bill id and Idempotency-Key',
      () async {
        // The real wiring end to end: `_executeRefresh` reads the refresh
        // token BEFORE sending anything, so it throws before any
        // `/auth/refresh` request goes out — the POST /sales that got the 401
        // is the only request this attempt ever sent, and it was refused, not
        // committed.
        var salesAttempts = 0;
        final client = MockClient((req) async {
          sent.add(req);
          if (req.url.path == '/api/v1/sales') {
            salesAttempts++;
            if (salesAttempts == 1) return http.Response('', 401);
            return http.Response(
              _ok(created()),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('', 404);
        });
        final repo = ApiSalesRepository(
          api: ApiClient(
            baseUrl: 'http://server.test',
            httpClient: client,
            tokenStorage: _TokenStoreUnavailableStorage(),
          ),
          db: db,
          drift: SalesRepository(db),
        );

        await expectLater(
          () => repo.saveSale(input()),
          throwsA(isA<TokenStoreUnavailableException>()),
        );
        // A brand-new SaleInput, as `checkout_screen.dart` builds on every press.
        final sale = await repo.saveSale(input());

        final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
        expect(posts, hasLength(2));
        expect(
          posts.map((r) => r.headers['Idempotency-Key']).toSet(),
          hasLength(1),
          reason: 'a fresh key would defeat the server idempotency module',
        );
        expect(
          posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
          hasLength(1),
          reason: "a fresh bill id would defeat the server's existingSale check",
        );
        expect(sale.receiptNo, 'RC-00042');
        expect(await db.select(db.sales).get(), hasLength(1));
      },
    );
  });

  group('a lost reply must not become a second bill (AC2)', () {
    test(
      'a dropped connection then a second press replays the SAME bill id and key',
      () async {
        // The shape the shop actually hits: the server commits the bill, the
        // reply is lost on the way back, the counter sees the failure and
        // presses ยืนยัน again on the same cart. The second press must be the
        // same bill, or `existingSale` and `idempotency_keys` both see a new
        // request and the customer is charged twice.
        var attempt = 0;
        final repo = repoWith((req) async {
          attempt++;
          if (attempt == 1) throw const SocketException('connection closed');
          return http.Response(
            _ok(created()),
            201,
            headers: {'content-type': 'application/json'},
          );
        });

        final cart = input();
        await expectLater(() => repo.saveSale(cart), throwsA(isA<SocketException>()));

        // A brand-new SaleInput, as `checkout_screen.dart` builds on every press.
        final sale = await repo.saveSale(input());

        final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
        expect(posts, hasLength(2));
        expect(
          posts.map((r) => r.headers['Idempotency-Key']).toSet(),
          hasLength(1),
          reason: 'a fresh key would defeat the server idempotency module',
        );
        expect(
          posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
          hasLength(1),
          reason: "a fresh bill id would defeat the server's existingSale check",
        );
        expect(sale.receiptNo, 'RC-00042');
        expect(await db.select(db.sales).get(), hasLength(1));
      },
    );

    test('a timeout then a second press replays the SAME bill id and key (#183)', () async {
      // The hung socket: the first POST reaches the server, commits, and its
      // reply never comes. The timeout must read like a dropped socket — fate
      // unknown — so the attempt stays parked and the retry replays it.
      var attempt = 0;
      final repo = repoWith((req) {
        attempt++;
        if (attempt == 1) return Completer<http.Response>().future; // never answers
        return Future.value(http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        ));
      }, writeTimeout: const Duration(milliseconds: 200));

      await expectLater(
        () => repo.saveSale(input()),
        throwsA(allOf(isA<ApiTimeoutException>(), isNot(isA<ApiException>()), isNot(isA<PosException>()))),
      );
      final sale = await repo.saveSale(input());

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts, hasLength(2));
      expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
      expect(
        posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
        hasLength(1),
        reason: 'a timeout is not a verdict; a fresh id is a second bill',
      );
      expect(sale.receiptNo, 'RC-00042');
      expect(await db.select(db.sales).get(), hasLength(1));
    });

    test(
      'a parked attempt shows in the outboxRemaining stream (close button), '
      'never in currentOutboxRemaining (review 2026-10-21)',
      () async {
        final tokenStorage = _MemoryTokenStorage();
        final sync = SyncService(
          db: db,
          apiClient: ApiClient(
            baseUrl: 'http://server.test',
            httpClient: MockClient((req) async => fail('the sync engine sends nothing here')),
            tokenStorage: tokenStorage,
          ),
          tokenStorage: tokenStorage,
          autoStartHealthProbe: false,
        );
        addTearDown(sync.dispose);
        final counts = <int>[];
        final sub = sync.outboxRemaining.listen(counts.add);
        addTearDown(sub.cancel);

        var attempt = 0;
        final repo = repoWith((req) async {
          attempt++;
          if (attempt == 1) return http.Response('<html>504 Gateway Time-out</html>', 504);
          return http.Response(
            _ok(created()),
            201,
            headers: {'content-type': 'application/json'},
          );
        }, syncService: sync);

        await expectLater(() => repo.saveSale(input()), throwsA(isA<Exception>()));
        await pumpEventQueue();
        expect(counts.last, 1, reason: 'the close button must see the parked sale');
        expect(
          sync.currentOutboxRemaining,
          0,
          reason: 'the parked sale must still be retried online, not queued',
        );

        await repo.saveSale(input());
        await pumpEventQueue();
        expect(counts.last, 0, reason: 'replayed and applied: nothing left to block');
      },
    );

    test('but a server VERDICT closes the attempt — the next bill is a new one', () async {
      // A 409 is an answer: nothing was committed, and the next press is a
      // different sale that must not inherit the refused bill's id.
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        if (attempt == 1) {
          return http.Response(
            _err('INSUFFICIENT_STOCK', 'สต็อกไม่พอ:\nBrake Pad: สต็อก 1 แต่ต้องการ 2'),
            409,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input()), throwsA(isA<Exception>()));
      await repo.saveSale(input(id: null)); // the next press

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts, hasLength(2));
      expect(
        posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
        hasLength(2),
        reason: 'the refused bill was never written; this is a different sale',
      );
    });

    test('a 504 from the proxy is NOT a verdict — the retry replays the bill', () async {
      // The likeliest real shape of a lost reply. `ApiClient`'s write timeout
      // sits above nginx's, so what usually fires first is nginx's own
      // `proxy_read_timeout`, and that arrives as an ordinary `ApiException` —
      // not the `SocketException` the test above uses. Treating every `ApiException` as a verdict is how
      // a committed bill gets rung up a second time.
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        if (attempt == 1) {
          return http.Response('<html>504 Gateway Time-out</html>', 504);
        }
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input()), throwsA(isA<Exception>()));
      await repo.saveSale(input());

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts, hasLength(2));
      expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
      expect(
        posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
        hasLength(1),
        reason: 'a 5xx leaves the fate of the bill unknown; reuse the id',
      );
      expect(await db.select(db.sales).get(), hasLength(1));
    });

    test('503 IDEMPOTENCY_KEY_IN_FLIGHT keeps the attempt parked', () async {
      // The one reply that says in so many words "the original is still
      // running; retrying later is right, executing now is not"
      // (`idempotency.service.ts`). Closing the attempt on it is the worst
      // possible reading of the clearest possible message.
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        if (attempt == 1) {
          return http.Response(
            _err('IDEMPOTENCY_KEY_IN_FLIGHT', 'the original request is running'),
            503,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input()), throwsA(isA<Exception>()));
      await repo.saveSale(input());

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
      expect(
        posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
        hasLength(1),
      );
    });

    test('a patch that throws leaves the attempt parked', () async {
      // The server committed and answered; only the local write-through failed
      // — here because the reply is missing `receiptNo`, the shape a version
      // skew produces. The counter still reads ขายไม่สำเร็จ and still presses
      // again, so the attempt is exactly as unresolved as a lost socket.
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        return http.Response(
          _ok(attempt == 1 ? (created()..remove('receiptNo')) : created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input()), throwsA(anything));
      final sale = await repo.saveSale(input());

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts, hasLength(2));
      expect(
        posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(),
        hasLength(1),
        reason: 'a second id here is a second bill for goods that left once',
      );
      expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
      expect(sale.receiptNo, 'RC-00042');
      expect(await db.select(db.sales).get(), hasLength(1));
    });

    test('a different cart is refused while the first bill is unclear, and sends nothing', () async {
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        if (attempt == 1) throw const SocketException('connection closed');
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input()), throwsA(isA<SocketException>()));
      await expectLater(
        () => repo.saveSale(input(total: 350)),
        throwsA(isA<PosException>().having((e) => e.code, 'code', 'SALE_UNCLEAR')),
      );

      expect(sent.where((r) => r.url.path == '/api/v1/sales'), hasLength(1));
    });
  });

  group('the credit limit', () {
    test(
      'the counter\'s confirmation is CARRIED, not re-derived from the cache',
      () async {
        // The mechanic is deep over his limit in the local cache. That must not
        // be what decides the override: the screen tests the MechanicRow it
        // captured when its list loaded, this row is the live one, and the two
        // drift apart (a prior bill on the same screen already patches it). If
        // the repository re-derived consent from this row, the 409 below would
        // be retried with the flag and the server would log an override the
        // counter was never shown a dialog for.
        await (db.update(db.mechanics)..where((t) => t.id.equals('tm1'))).write(
          const MechanicsCompanion(creditBalance: Value(4900)),
        );

        var calls = 0;
        final repo = repoWith((req) async {
          calls++;
          return http.Response(
            _err('CREDIT_LIMIT_EXCEEDED', 'Credit limit exceeded'),
            409,
            headers: {'content-type': 'application/json'},
          );
        });

        Object? thrown;
        try {
          await repo.saveSale(input(paymentMethod: 'เครดิตช่าง'));
        } catch (e) {
          thrown = e;
        }

        expect(calls, 1, reason: 'no second POST — consent was never given');
        expect(
          thrown.toString().replaceFirst('Exception: ', ''),
          'เกินวงเงินเครดิต! ยอดค้างของช่างจะเกินวงเงิน กรุณาเลือกวิธีชำระอื่น',
        );
        expect(await db.select(db.sales).get(), isEmpty);
      },
    );

    test('overrideCreditLimit travels in the body when the input carries it', () async {
      final bodies = <Map<String, dynamic>>[];
      final repo = repoWith((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await repo.saveSale(
        input(paymentMethod: 'เครดิตช่าง', overrideCreditLimit: true),
      );

      expect(bodies, hasLength(1));
      expect(bodies.single['overrideCreditLimit'], isTrue);
    });

    test('and defaults to false, so an unconfirmed bill cannot carry it', () async {
      final bodies = <Map<String, dynamic>>[];
      final repo = repoWith((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await repo.saveSale(input(paymentMethod: 'เครดิตช่าง'));

      expect(bodies.single['overrideCreditLimit'], isFalse);
    });
  });

  group('no open shift, no sale (owner, 2026-09-13)', () {
    Future<Object?> attempt(ApiSalesRepository repo) async {
      try {
        await repo.saveSale(input());
      } catch (e) {
        return e;
      }
      return null;
    }

    test('with no open drawer the bill never leaves the device', () async {
      await db.delete(db.shifts).go();
      final repo = repoWith((req) async => fail('nothing may be sent'));

      final thrown = await attempt(repo);

      expect(thrown, isA<PosException>());
      expect((thrown as PosException).code, 'NO_OPEN_SHIFT');
      expect(thrown.toString(), 'กรุณาเปิดกะก่อนขาย');
      expect(sent, isEmpty);
      expect(await db.select(db.sales).get(), isEmpty);
    });

    test('a drawer that is closed but not yet archived is not open', () async {
      // `closeShift` leaves `isActive` true until the next open archives it, so
      // `isActive` alone would let this bill through — the server tests
      // `closed_at IS NULL` and would refuse it.
      await (db.update(db.shifts)).write(
        ShiftsCompanion(closedAt: Value(DateTime(2026, 9, 12, 20))),
      );
      final repo = repoWith((req) async => fail('nothing may be sent'));

      final thrown = await attempt(repo);

      expect(thrown.toString(), 'กรุณาเปิดกะก่อนขาย');
      expect(sent, isEmpty);
    });

    test('a server 409 NO_OPEN_SHIFT (stale cache) reads the same in Thai', () async {
      final repo = repoWith(
        (req) async => http.Response(
          _err('NO_OPEN_SHIFT', 'No open shift'),
          409,
          headers: {'content-type': 'application/json'},
        ),
      );

      final thrown = await attempt(repo);

      expect(thrown, isNot(isA<ApiException>()));
      expect(thrown.toString(), 'กรุณาเปิดกะก่อนขาย');
      expect(await db.select(db.sales).get(), isEmpty);
    });
  });

  group('#27 (owner 2026-10-03, (ข)): a quote cart is sold through POST /sales with quoteId', () {
    setUp(() async {
      await db.into(db.quotes).insert(
            QuoteRow(
              id: 'tq1',
              quoteNo: 'QT07-2569-10-0001',
              status: 'open',
              date: DateTime(2026, 10, 1),
              validUntil: DateTime(2099, 1, 1),
              subtotal: 500,
              discount: 0,
              total: 500,
            ),
          );
    });

    test('posts /sales (never /convert) with the quoteId, and patches the quote from the reply', () async {
      late Map<String, dynamic> body;
      final repo = repoWith((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          _ok({
            ...created(),
            'quote': {
              'id': 'tq1',
              'status': 'converted',
              'convertedAt': '2026-10-03T04:00:00.000Z',
              'convertedSaleId': 's-server',
            },
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      // The cart is not the quote's (฿200 of brake pads vs a ฿500 quote): the
      // cashier edited it, and it still converts this quote.
      await repo.saveSale(input(quoteId: 'tq1'));

      expect(sent.map((r) => r.url.path), ['/api/v1/sales']);
      expect(body['quoteId'], 'tq1');
      expect(body['total'], '200.00');
      final q = await (db.select(db.quotes)..where((t) => t.id.equals('tq1'))).getSingle();
      expect(q.status, 'converted');
      expect(q.convertedAt, DateTime.parse('2026-10-03T04:00:00.000Z').toLocal());
    });

    test('a 5xx then a second press resends the SAME bill id, key and quoteId', () async {
      var attempt = 0;
      final repo = repoWith((req) async {
        attempt++;
        if (attempt == 1) {
          return http.Response(
            _err('INTERNAL_ERROR', 'boom'),
            503,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          _ok(created()),
          201,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(() => repo.saveSale(input(quoteId: 'tq1')), throwsA(anything));
      await repo.saveSale(input(quoteId: 'tq1'));

      final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
      expect(posts, hasLength(2));
      expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
      final bodies = posts.map((r) => jsonDecode(r.body) as Map).toList();
      expect(bodies.map((b) => b['id']).toSet(), hasLength(1));
      expect(bodies.map((b) => b['quoteId']).toSet(), {'tq1'});
    });

    test('the same cart without its quote is another bill: refused while the first is unclear', () async {
      final repo = repoWith((req) async {
        return http.Response(
          _err('INTERNAL_ERROR', 'boom'),
          503,
          headers: {'content-type': 'application/json'},
        );
      });
      await expectLater(() => repo.saveSale(input(quoteId: 'tq1')), throwsA(anything));
      await expectLater(
        () => repo.saveSale(input()),
        throwsA(isA<PosException>().having((e) => e.code, 'code', 'SALE_UNCLEAR')),
      );
      expect(sent.where((r) => r.url.path == '/api/v1/sales'), hasLength(1));
    });
  });

  group('offline sales & overrideCreditLimit (Slice 14-c / Issue #194)', () {
    // A seeded device (08 §9): offline RC numbers come only from its counter (#472).
    const deviceId = 'dev-pos-01';
    late DocNumberService numbers;
    late String period;
    setUp(() async {
      numbers = DocNumberService(db: db);
      period = DocNumberService.formatPeriod(DateTime.now());
      await db.into(db.docCounters).insert(
        DocCountersCompanion.insert(
          deviceId: deviceId,
          deviceNo: 1,
          docType: 'receipt',
          period: period,
          lastNo: 41,
        ),
      );
      await numbers.recordSeedMarker(deviceId: deviceId, period: period);
    });

    test('offline credit sale with overrideCreditLimit: true inserts outbox_ops with overrideCreditLimit: true', () async {
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called offline')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );

      final sale = await repo.saveSale(
        input(paymentMethod: 'เครดิตช่าง', overrideCreditLimit: true),
      );

      // 1. Verify sale row in db
      final localSales = await db.select(db.sales).get();
      expect(localSales, hasLength(1));
      expect(localSales.single.id, sale.id);
      expect(localSales.single.paymentMethod, 'เครดิตช่าง');
      expect(localSales.single.shiftId, 'tsh-local-open');

      // 2. Verify product stock decremented strictly
      final p = await (db.select(db.products)..where((t) => t.id.equals('tp1'))).getSingle();
      expect(p.stock, 8); // 10 - 2

      // 3. Verify mechanic creditBalance and running totals updated
      final m = await (db.select(db.mechanics)..where((t) => t.id.equals('tm1'))).getSingle();
      expect(m.creditBalance, 200.0);
      expect(m.totalSales, 200.0);
      expect(m.totalDiscount, 15.0); // mechanicDelta was -15

      // 4. Verify customer points & spend updated
      final c = await (db.select(db.customers)..where((t) => t.id.equals('tc1'))).getSingle();
      expect(c.totalSpend, 200.0);
      expect(c.points, 20); // 200 / 10

      // 5. Verify outbox_ops record (atomic with sale)
      final ops = await db.select(db.outboxOps).get();
      expect(ops, hasLength(1));
      final op = ops.single;
      expect(op.type, 'sale.create');
      expect(op.status, 'pending');

      final aggregates = (jsonDecode(op.aggregates) as List).cast<String>();
      expect(aggregates, contains('sale:${sale.id}'));
      expect(aggregates, contains('shift:tsh-local-open'));
      expect(aggregates, contains('customer:tc1'));

      final payload = jsonDecode(op.payload) as Map<String, dynamic>;
      expect(payload['id'], sale.id);
      expect(payload['receiptNo'], sale.receiptNo);
      expect(payload['overrideCreditLimit'], isTrue);
      expect(payload['paymentMethod'], 'เครดิตช่าง');
      expect(payload['total'], '200.00');
      expect(payload['items'], hasLength(1));
    });

    test('an offline bill at a mechanic price above the shop price adds the markup', () async {
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called offline')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );
      await (db.update(db.mechanics)..where((t) => t.id.equals('tm1')))
          .write(const MechanicsCompanion(totalMarkup: Value(4)));
      await repo.saveSale(input(mechanicDelta: 15));
      final m = await (db.select(db.mechanics)..where((t) => t.id.equals('tm1'))).getSingle();
      expect((m.totalMarkup, m.totalDiscount), (19, 0));
    });

    test('#27: an offline quote cart queues sale.create WITH quoteId (the server does not act on it yet)', () async {
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called offline')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );
      await repo.saveSale(input(quoteId: 'tq-offline'));
      final payload =
          jsonDecode((await db.select(db.outboxOps).getSingle()).payload) as Map<String, dynamic>;
      expect(payload['quoteId'], 'tq-offline');
    });

    test('offline credit sale with overrideCreditLimit: false carries false directly into payload without guessing', () async {
      // Mechanic has limit 5000, current balance 4900 -> total 200 puts it at 5100 (over limit).
      await (db.update(db.mechanics)..where((t) => t.id.equals('tm1'))).write(
        const MechanicsCompanion(creditBalance: Value(4900)),
      );

      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called offline')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );

      // Explicitly overrideCreditLimit: false
      final sale = await repo.saveSale(
        input(paymentMethod: 'เครดิตช่าง', overrideCreditLimit: false),
      );

      final ops = await db.select(db.outboxOps).get();
      expect(ops, hasLength(1));
      final payload = jsonDecode(ops.single.payload) as Map<String, dynamic>;
      expect(
        payload['overrideCreditLimit'],
        isFalse,
        reason: 'Consent must be carried from input, never guessed by comparing balance with limit',
      );
      expect(sale.paymentMethod, 'เครดิตช่าง');
    });

    test('SyncStatus.degraded triggers offline save without network call', () async {
      final tokenStorage = _MemoryTokenStorage();
      final syncService = SyncService(
        db: db,
        apiClient: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('Network call in degraded mode')),
          tokenStorage: tokenStorage,
        ),
        tokenStorage: tokenStorage,
      );
      syncService.recordNonVerdictWrite();
      expect(syncService.currentStatus, SyncStatus.degraded);

      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        syncService: syncService,
        docNumberService: numbers,
      );

      final sale = await repo.saveSale(
        input(paymentMethod: 'เครดิตช่าง', overrideCreditLimit: true),
      );

      final ops = await db.select(db.outboxOps).get();
      expect(ops, hasLength(1));
      final payload = jsonDecode(ops.single.payload) as Map<String, dynamic>;
      expect(payload['overrideCreditLimit'], isTrue);
      expect(payload['id'], sale.id);
    });

    test('online write failure (SocketException) falls back to outbox carrying overrideCreditLimit', () async {
      final tokenStorage = _MemoryTokenStorage();
      final syncService = SyncService(
        db: db,
        apiClient: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => throw const SocketException('Network down')),
          tokenStorage: tokenStorage,
        ),
        tokenStorage: tokenStorage,
        autoStartHealthProbe: false,
      );

      expect(syncService.currentStatus, SyncStatus.online);

      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => throw const SocketException('Network down')),
          tokenStorage: tokenStorage,
        ),
        db: db,
        drift: SalesRepository(db),
        syncService: syncService,
        docNumberService: numbers,
      );

      final sale = await repo.saveSale(
        input(
          paymentMethod: 'เครดิตช่าง',
          overrideCreditLimit: true,
        ),
      );

      expect(sale.id, isNotEmpty);
      expect(syncService.currentStatus, SyncStatus.degraded);

      final ops = await db.select(db.outboxOps).get();
      expect(ops, hasLength(1));
      final payload = jsonDecode(ops.single.payload) as Map<String, dynamic>;
      expect(payload['overrideCreditLimit'], isTrue);
    });

    group('#409: only a transport failure may become an offline bill', () {
      SyncService syncWith(_MemoryTokenStorage tokenStorage) => SyncService(
            db: db,
            apiClient: ApiClient(
              baseUrl: 'http://server.test',
              httpClient: MockClient((req) async => fail('the probe is not under test')),
              tokenStorage: tokenStorage,
            ),
            tokenStorage: tokenStorage,
            autoStartHealthProbe: false,
          );

      test('a 2xx whose body cannot be read is NOT queued offline — Thai error, attempt stays parked', () async {
        // The server answered 201, so the bill is committed; only its body is
        // unreadable. Queuing it would push the same id+key later with an offline
        // receipt number the customer already holds — the #409 shape.
        final sync = syncWith(_MemoryTokenStorage());
        var attempt = 0;
        final repo = repoWith((req) async {
          attempt++;
          return http.Response(
            attempt == 1
                ? jsonEncode({'status': 'success', 'data': 'not a bill'})
                : _ok(created()),
            201,
            headers: {'content-type': 'application/json'},
          );
        }, syncService: sync);

        final thrown = await repo.saveSale(input()).then<Object?>((_) => null, onError: (Object e) => e);
        expect(thrown, isA<PosException>());
        expect(thrown.toString(), 'เกิดข้อผิดพลาดในการเชื่อมต่อกับเซิร์ฟเวอร์');
        expect(await db.select(db.outboxOps).get(), isEmpty);
        expect(await db.select(db.sales).get(), isEmpty);
        expect(sync.currentStatus, SyncStatus.online);

        // The next press replays the same bill id and key instead of ringing a second bill.
        await repo.saveSale(input());
        final posts = sent.where((r) => r.url.path == '/api/v1/sales').toList();
        expect(posts, hasLength(2));
        expect(posts.map((r) => r.headers['Idempotency-Key']).toSet(), hasLength(1));
        expect(posts.map((r) => (jsonDecode(r.body) as Map)['id']).toSet(), hasLength(1));
        expect(await db.select(db.outboxOps).get(), isEmpty);
      });

      test('an http.ClientException (what IOClient/BrowserClient raise) still falls back to the outbox', () async {
        final sync = syncWith(_MemoryTokenStorage());
        final repo = repoWith(
          (req) async => throw http.ClientException('Connection reset', req.url),
          syncService: sync,
          docNumberService: numbers,
        );

        final sale = await repo.saveSale(input());

        expect(sale.soldOffline, isTrue);
        expect(await db.select(db.outboxOps).get(), hasLength(1));
        expect(sync.currentStatus, SyncStatus.degraded);
      });

      test('an ApiTimeoutException falls back to the outbox with the same id and key', () async {
        final sync = syncWith(_MemoryTokenStorage());
        final repo = repoWith(
          (req) => Completer<http.Response>().future, // never answers
          syncService: sync,
          docNumberService: numbers,
          writeTimeout: const Duration(milliseconds: 100),
        );

        final sale = await repo.saveSale(input());

        final ops = await db.select(db.outboxOps).get();
        expect(ops, hasLength(1));
        final post = sent.singleWhere((r) => r.url.path == '/api/v1/sales');
        expect(ops.single.idempotencyKey, post.headers['Idempotency-Key']);
        expect(sale.id, (jsonDecode(post.body) as Map)['id']);
      });
    });

    test('offline stock pre-validation refuses sale with insufficient stock', () async {
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );

      // Product tp1 has stock 10. Request 11.
      final invalidInput = SaleInput(
        subtotal: 1100,
        discount: 0,
        total: 1100,
        paymentMethod: 'เงินสด',
        overrideCreditLimit: false,
        items: const [
          SaleLineInput(
            productId: 'tp1',
            name: 'Brake Pad',
            qty: 11,
            price: 100,
          ),
        ],
      );

      expect(
        () => repo.saveSale(invalidInput),
        throwsA(
          isA<PosException>().having(
            (e) => e.code,
            'code',
            'INSUFFICIENT_STOCK',
          ),
        ),
      );

      // Nothing written to sales or outbox_ops
      expect(await db.select(db.sales).get(), isEmpty);
      expect(await db.select(db.outboxOps).get(), isEmpty);
      // Stock remains untouched
      final p = await (db.select(db.products)..where((t) => t.id.equals('tp1'))).getSingle();
      expect(p.stock, 10);
    });

    test('offline sale with DocNumberService issues and commits offline receipt number', () async {
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );

      final sale = await repo.saveSale(input(overrideCreditLimit: true));
      expect(sale.receiptNo, 'RC01-$period-0042');

      final ops = await db.select(db.outboxOps).get();
      final payload = jsonDecode(ops.single.payload) as Map<String, dynamic>;
      expect(payload['receiptNo'], 'RC01-$period-0042');
      expect(payload['overrideCreditLimit'], isTrue);
    });

    group('#472: offline RC numbering follows the CN rule', () {
      ApiSalesRepository offlineRepo({bool withNumbers = true}) =>
          ApiSalesRepository(
            api: ApiClient(
              baseUrl: 'http://server.test',
              httpClient: MockClient((req) async => fail('HTTP should not be called')),
              tokenStorage: _MemoryTokenStorage(),
            ),
            db: db,
            drift: SalesRepository(db),
            docNumberService: withNumbers ? numbers : null,
            isOffline: true,
          );

      Future<int> stock() async =>
          (await (db.select(db.products)..where((t) => t.id.equals('tp1')))
                  .getSingle())
              .stock;

      Future<void> expectNothingWritten() async {
        expect(await db.select(db.sales).get(), isEmpty);
        expect(await db.select(db.outboxOps).get(), isEmpty);
        expect(await stock(), 10);
        expect(await numbers.getLastNo(deviceId: deviceId, docType: 'receipt'), 41);
      }

      test('a re-enrolled browser numbers under its NEW device, not the first counter row', () async {
        // The new device is seeded later and carries its own series (RC02).
        await db.into(db.docCounters).insert(
          DocCountersCompanion.insert(
            deviceId: 'dev-new',
            deviceNo: 2,
            docType: 'receipt',
            period: period,
            lastNo: 6,
          ),
        );
        await numbers.recordSeedMarker(
          deviceId: 'dev-new',
          period: period,
          seededAt: DateTime.now().add(const Duration(minutes: 1)),
        );

        final sale = await offlineRepo().saveSale(input());

        expect(sale.receiptNo, 'RC02-$period-0007');
        expect(await numbers.getLastNo(deviceId: 'dev-new', docType: 'receipt'), 7);
        expect(await numbers.getLastNo(deviceId: deviceId, docType: 'receipt'), 41);
      });

      test('seeded but the device number is unknown: refused, never guessed as 01', () async {
        await numbers.recordSeedMarker(
          deviceId: 'dev-new',
          period: period,
          seededAt: DateTime.now().add(const Duration(minutes: 1)),
        );

        await expectLater(
          () => offlineRepo().saveSale(input()),
          throwsA(isA<OfflineSeedRequiredException>()),
        );
        await expectNothingWritten();
      });

      test('no DocNumberService: refused, no legacy docNo(RC) fallback', () async {
        await expectLater(
          () => offlineRepo(withNumbers: false).saveSale(input()),
          throwsA(isA<OfflineSeedRequiredException>()),
        );
        await expectNothingWritten();
      });

      test('an insert failing mid-transaction burns no number', () async {
        await db.customStatement(
          'CREATE TRIGGER boom BEFORE INSERT ON outbox_ops '
          "BEGIN SELECT RAISE(ABORT, 'boom'); END",
        );

        await expectLater(() => offlineRepo().saveSale(input()), throwsA(anything));
        await expectNothingWritten();
      });
    });
  });

  group('#489: an online receipt number moves the local counter', () {
    const deviceId = 'dev-pos-01';
    late DocNumberService numbers;
    late String period;
    setUp(() async {
      numbers = DocNumberService(db: db);
      period = DocNumberService.formatPeriod(DateTime.now());
      // Seeded at login: last RC 0100 for device no. 1.
      await numbers.commitDocNo(
        deviceId: deviceId,
        deviceNo: 1,
        docType: 'receipt',
        period: period,
        seq: 100,
      );
      await numbers.recordSeedMarker(deviceId: deviceId, period: period);
    });

    http.Response billNo(String receiptNo, {String id = 's-server'}) =>
        http.Response(
          _ok(
            created(id: id)
              ..['receiptNo'] = receiptNo
              // One server movement row per bill id, or two bills collide on it.
              ..['movements'] = [
                {...(created()['movements'] as List).single as Map, 'id': 'mv-$id'},
              ],
          ),
          201,
          headers: {'content-type': 'application/json'},
        );

    Future<int> lastNo() =>
        numbers.getLastNo(deviceId: deviceId, docType: 'receipt');

    test('online sale then offline sale → offline is the server\'s last + 1', () async {
      final repo = repoWith(
        (req) async => billNo('RC01-$period-0105'),
        docNumberService: numbers,
      );

      final online = await repo.saveSale(input());
      expect(online.receiptNo, 'RC01-$period-0105');
      expect(await lastNo(), 105);

      repo.isOffline = true;
      final offline = await repo.saveSale(input(total: 150));
      expect(offline.receiptNo, 'RC01-$period-0106');
    });

    test('a replayed response advances the counter; an older number never lowers it', () async {
      var calls = 0;
      final repo = repoWith((req) async {
        if (req.url.path.endsWith('/settle')) {
          return http.Response(_err('INTERNAL', 'x'), 502);
        }
        calls++;
        // First press: the reply is lost (5xx, not a verdict) — then replayed.
        if (calls == 1) return http.Response(_err('INTERNAL', 'x'), 502);
        if (calls == 2) return billNo('RC01-$period-0105');
        return billNo('RC01-$period-0103', id: 's-server-old');
      }, docNumberService: numbers);

      await expectLater(() => repo.saveSale(input()), throwsA(anything));
      expect(await lastNo(), 100);
      final replayed = await repo.saveSale(input());
      expect(replayed.receiptNo, 'RC01-$period-0105');
      expect(await lastNo(), 105);

      await repo.saveSale(input(total: 150));
      expect(await lastNo(), 105);
    });

    test('lost POST → offline bill → push replay with the server\'s number → counter reaches it', () async {
      // The online attempt committed server-side as S; the reply was lost, so
      // the till fell back offline under L. The push replays by key → S.
      final now = DateTime.now();
      final serverPeriod =
          DocNumberService.formatPeriod(DateTime(now.year, now.month + 1, 1));
      final serverNo = 'RC01-$serverPeriod-0001';
      final tokenStorage = _MemoryTokenStorage();
      final pushClient = MockClient((req) async {
        expect(req.url.path, '/api/v1/sync/push');
        final op = ((jsonDecode(req.body) as Map)['ops'] as List).single as Map;
        return http.Response(
          jsonEncode({
            'status': 'success',
            'data': {
              'results': [
                {
                  'opId': op['opId'],
                  'status': 'applied',
                  'response': {
                    'id': (op['payload'] as Map)['id'],
                    'receiptNo': serverNo,
                  },
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final sync = SyncService(
        db: db,
        apiClient: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: pushClient,
          tokenStorage: tokenStorage,
        ),
        tokenStorage: tokenStorage,
        httpClient: pushClient,
        autoStartHealthProbe: false,
        docNumberService: numbers,
      );
      addTearDown(sync.dispose);
      final repo = repoWith(
        (req) async => throw const SocketException('reply lost'),
        syncService: sync,
        docNumberService: numbers,
      );

      final offline = await repo.saveSale(input());
      expect(offline.receiptNo, 'RC01-$period-0101');
      expect(await db.select(db.opEffects).get(), hasLength(1));

      await sync.push();

      expect(await db.select(db.outboxOps).get(), isEmpty);
      // #488: an applied op's recorded deltas go with it.
      expect(await db.select(db.opEffects).get(), isEmpty);
      expect((await db.select(db.sales).getSingle()).receiptNo, serverNo);
      expect(
        await numbers.getLastNo(
          deviceId: deviceId,
          docType: 'receipt',
          period: serverPeriod,
        ),
        1,
      );
    });

    test('another device\'s series is never filed under this one', () async {
      final repo = repoWith(
        (req) async => billNo('RC02-$period-0500'),
        docNumberService: numbers,
      );
      await repo.saveSale(input());
      expect(await lastNo(), 100);
    });

    test('no number is committed when the patch transaction fails', () async {
      await db.customStatement(
        'CREATE TRIGGER boom BEFORE INSERT ON movements '
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      final repo = repoWith(
        (req) async => billNo('RC01-$period-0105'),
        docNumberService: numbers,
      );

      await expectLater(() => repo.saveSale(input()), throwsA(anything));
      expect(await db.select(db.sales).get(), isEmpty);
      expect(await lastNo(), 100);
    });
  });

  test('reads still come from Drift', () async {
    final repo = repoWith((req) async => http.Response('unexpected', 500));
    expect(await repo.getSales(), isEmpty);
    expect(await repo.getRefundedQty('nope'), isEmpty);
  });

  test('getSales passes the #417 date bounds through to Drift', () async {
    final repo = repoWith((req) async => http.Response('unexpected', 500));
    await db.into(db.sales).insert(
      SalesCompanion.insert(
        id: 'old',
        receiptNo: 'RC-old',
        subtotal: 1,
        total: 1,
        paymentMethod: 'เงินสด',
        date: DateTime(2020, 1, 1),
      ),
    );
    expect(await repo.getSales(), hasLength(1));
    expect(await repo.getSales(from: DateTime(2021)), isEmpty);
    expect(await repo.getSales(to: DateTime(2020)), isEmpty);
  });

  group('QR payment account (owner 2026-10-10)', () {
    SaleInput qrInput(String method) => SaleInput(
          subtotal: 200,
          discount: 0,
          total: 200,
          paymentMethod: method,
          paymentAccountId: 'pa1',
          items: const [
            SaleLineInput(productId: 'tp1', name: 'Brake Pad', qty: 2, price: 100),
          ],
        );

    test('a โอน/QR bill sends paymentAccountId and stores the server\'s echo', () async {
      late Map<String, dynamic> body;
      final repo = repoWith((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          _ok(created()..['paymentAccountId'] = 'pa1'),
          201,
          headers: {'content-type': 'application/json'},
        );
      });
      final sale = await repo.saveSale(qrInput('โอน/QR'));
      expect(body['paymentAccountId'], 'pa1');
      expect(sale.paymentAccountId, 'pa1');
      expect((await db.select(db.sales).getSingle()).paymentAccountId, 'pa1');
    });

    test('any other method never sends an account, even if the input carries one', () async {
      late Map<String, dynamic> body;
      final repo = repoWith((req) async {
        body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(_ok(created()), 201,
            headers: {'content-type': 'application/json'});
      });
      final sale = await repo.saveSale(qrInput('เงินสด'));
      expect(body.containsKey('paymentAccountId'), isFalse);
      expect(sale.paymentAccountId, isNull);
    });

    test('a reply that omits the field keeps the account that was sent', () async {
      final repo = repoWith((req) async => http.Response(_ok(created()), 201,
          headers: {'content-type': 'application/json'}));
      final sale = await repo.saveSale(qrInput('โอน/QR'));
      expect(sale.paymentAccountId, 'pa1');
    });

    test('an offline โอน/QR bill queues sale.create carrying paymentAccountId', () async {
      const deviceId = 'dev-pos-qr';
      final numbers = DocNumberService(db: db);
      final period = DocNumberService.formatPeriod(DateTime.now());
      await db.into(db.docCounters).insert(DocCountersCompanion.insert(
            deviceId: deviceId,
            deviceNo: 1,
            docType: 'receipt',
            period: period,
            lastNo: 0,
          ));
      await numbers.recordSeedMarker(deviceId: deviceId, period: period);
      final repo = ApiSalesRepository(
        api: ApiClient(
          baseUrl: 'http://server.test',
          httpClient: MockClient((req) async => fail('HTTP should not be called offline')),
          tokenStorage: _MemoryTokenStorage(),
        ),
        db: db,
        drift: SalesRepository(db),
        docNumberService: numbers,
        isOffline: true,
      );
      final sale = await repo.saveSale(qrInput('โอน/QR'));
      final payload =
          jsonDecode((await db.select(db.outboxOps).getSingle()).payload) as Map<String, dynamic>;
      expect(payload['paymentAccountId'], 'pa1');
      expect((await db.select(db.sales).getSingle()).paymentAccountId, 'pa1');
      expect(sale.paymentAccountId, 'pa1');
    });
  });
}
