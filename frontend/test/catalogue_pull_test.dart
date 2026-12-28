// The products / customers / mechanics pull: one at a time per repository, and a
// pull that was cut short goes on from the last page it wrote.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_customers_repository.dart';
import 'package:srisurart_pos/data/repositories/api_mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';
import 'package:srisurart_pos/data/sync/sync_service.dart';

import 'pull_sync_test.dart' show InMemoryTokenStorage;

/// Answers a keyset list like the server: (updatedAt, id) order, `limit` a page.
class _Server {
  final rows = <Map<String, dynamic>>[];
  final requests = <Uri>[];
  final posts = <String>[];

  /// Set: the request with this number (from 1) waits for it, or fails with 429.
  int? hangAt;
  final hang = Completer<void>();
  int? refuseFrom;

  void add(int n) {
    for (var i = 0; i < n; i++) {
      final k = rows.length;
      rows.add({
        'id': 'r${'$k'.padLeft(5, '0')}',
        'code': 'C$k',
        'partNo': 'PN-$k',
        'name': 'row $k',
        'nameTH': 'แถว $k',
        'category': 'เบรก',
        'price': '10.00',
        'cost': '5.00',
        'stock': 3,
        'points': 1,
        'totalSpend': '10.00',
        'creditBalance': '0.00',
        // A minute apart, so the 30 s rewind re-reads one row at most.
        'updatedAt': DateTime.utc(
          2026,
          1,
          1,
        ).add(Duration(minutes: k)).toIso8601String(),
      });
    }
  }

  late final client = ApiClient(
    baseUrl: 'http://test',
    tokenStorage: InMemoryTokenStorage(),
    httpClient: http_,
  );

  late final http_ = MockClient((req) async {
    if (req.method == 'POST') {
      posts.add(req.url.path);
      final ops = (jsonDecode(req.body) as Map)['ops'] as List;
      return _json({
        'data': {
          'results': [
            for (final o in ops) {'opId': o['opId'], 'status': 'applied'},
          ],
        },
      });
    }
    requests.add(req.url);
    final n = requests.length;
    // What the server has when it is asked, not when it answers.
    final q = req.url.queryParameters;
    final since = q['updatedSince']!, after = q['afterId'];
    final page = rows
        .where((r) {
          final c = (r['updatedAt'] as String).compareTo(since);
          return c > 0 ||
              (c == 0 &&
                  after != null &&
                  (r['id'] as String).compareTo(after) > 0);
        })
        .take(int.parse(q['limit']!))
        .toList();
    final body = {
      'data': page,
      'meta': {
        'nextCursor': page.isEmpty
            ? null
            : {
                'updatedSince': page.last['updatedAt'],
                'afterId': page.last['id'],
              },
      },
    };
    if (n == hangAt) await hang.future;
    if (refuseFrom != null && n >= refuseFrom!) {
      return http.Response(
        jsonEncode({
          'error': {'code': 'RATE_LIMITED', 'message': 'x'},
        }),
        429,
        headers: {'content-type': 'application/json'},
      );
    }
    return _json(body);
  });

  static http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

typedef _Pull = Future<void> Function({bool forceFull});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Server server;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.delete(db.products).go();
    await db.delete(db.customers).go();
    await db.delete(db.mechanics).go();
    server = _Server();
  });
  tearDown(() => db.close());

  Future<String?> cursor(String entity) async => (await (db.select(
    db.syncCursors,
  )..where((t) => t.entity.equals(entity))).getSingleOrNull())?.cursor;

  final pulls = <String, (_Pull Function(), Future<int> Function())>{
    'products': (
      () => ApiProductsRepository(db, server.client).syncFromServer,
      () async => (await db.select(db.products).get()).length,
    ),
    'customers': (
      () => ApiCustomersRepository(db, server.client).syncFromServer,
      () async => (await db.select(db.customers).get()).length,
    ),
    'mechanics': (
      () => ApiMechanicsRepository(db, server.client).syncFromServer,
      () async => (await db.select(db.mechanics).get()).length,
    ),
  };

  for (final MapEntry(key: entity, value: (make, count)) in pulls.entries) {
    group(entity, () {
      test('reads 200 rows a page', () async {
        server.add(450);
        await make()();
        expect(await count(), 450);
        expect(server.requests, hasLength(4), reason: '3 pages and the end');
        expect(server.requests.first.queryParameters['limit'], '200');
      });

      test(
        'cut short: the next pull goes on, it does not start again',
        () async {
          server
            ..add(700)
            ..refuseFrom = 3;
          final pull = make();
          await pull();
          expect(await count(), 400);
          expect(await cursor(entity), server.rows[399]['updatedAt']);

          server
            ..refuseFrom = null
            ..requests.clear();
          await pull();
          expect(await count(), 700);
          expect(
            server.requests.first.queryParameters['updatedSince'],
            DateTime.parse(
              server.rows[399]['updatedAt'] as String,
            ).subtract(const Duration(seconds: 30)).toIso8601String(),
          );
          expect(server.requests, hasLength(3));
        },
      );

      test(
        'callers at the same time make one pull; a later one its own',
        () async {
          server.add(250);
          final pull = make();
          await Future.wait([pull(), pull(), pull()]);
          expect(server.requests, hasLength(3));
          await pull();
          expect(server.requests.length, greaterThan(3));
        },
      );

      test(
        'forceFull does not settle for a running incremental pull',
        () async {
          server
            ..add(250)
            ..hangAt = 1;
          await db
              .into(db.syncCursors)
              .insert(
                SyncCursorsCompanion.insert(
                  entity: entity,
                  cursor: Value(server.rows[240]['updatedAt'] as String),
                ),
              );
          final pull = make();
          final incremental = pull();
          final full = pull(forceFull: true);
          await pumpEventQueue();
          expect(server.requests, hasLength(1), reason: 'one at a time');
          server.hang.complete();
          await Future.wait([incremental, full]);
          expect(await count(), 250);
        },
      );

      test(
        'the cache is reset meanwhile: the next pull does not join',
        () async {
          server
            ..add(3)
            ..hangAt = 1;
          final pull = make();
          final old = pull();
          await pumpEventQueue();
          db.fenceCacheWrites();
          await pull();
          expect(await count(), 3);
          server.rows.clear();
          await (db.delete(db.syncCursors)).go();
          server.hang.complete();
          await old;
          expect(
            await cursor(entity),
            isNull,
            reason: 'the old one writes nothing',
          );
        },
      );
    });
  }

  test(
    'customers: a cursor saved with a page stays behind a protected row',
    () async {
      server
        ..add(500)
        ..refuseFrom = 3;
      final held = server.rows[150];
      await db
          .into(db.outboxOps)
          .insert(
            OutboxOpsCompanion.insert(
              opId: 'op',
              idempotencyKey: 'k',
              type: 'sale.create',
              payload: jsonEncode({'customerId': held['id'], 'items': []}),
              aggregates: jsonEncode(['sale:s', 'customer:${held['id']}']),
              createdAt: DateTime.now().toUtc(),
              status: 'pending',
            ),
          );
      await ApiCustomersRepository(db, server.client).syncFromServer();
      expect((await db.select(db.customers).get()), hasLength(400));
      expect(await cursor('customers'), held['updatedAt']);
    },
  );

  group('getAllFresh', () {
    test('does not join a pull that began before it', () async {
      server
        ..add(2)
        ..hangAt = 2; // the end of the first pull, asked for before the change
      final repo = ApiProductsRepository(db, server.client);
      final running = repo.getAll();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      server.rows.last
        ..['stock'] = 99
        ..['updatedAt'] = '2026-06-01T00:00:00.000Z';
      final fresh = repo.getAllFresh();
      final joined = repo.getAll();
      await pumpEventQueue();
      expect(server.requests, hasLength(2), reason: 'it waits its turn');
      server.hang.complete();
      expect((await fresh).last.stock, 99);
      await Future.wait([running, joined]);
    });

    test('still throws, and only to its own caller', () async {
      server
        ..add(2)
        ..hangAt = 1
        ..refuseFrom = 1;
      final repo = ApiProductsRepository(db, server.client);
      final fresh = expectLater(repo.getAllFresh(), throwsA(anything));
      final other = repo.getAll(); // joins it
      server.hang.complete();
      await fresh;
      expect(await other, isEmpty);
    });
  });

  group('getMechanics and the outbox', () {
    late int pulled;
    ApiMechanicsRepository repo() {
      pulled = 0;
      final sync = SyncService(
        db: db,
        apiClient: server.client,
        tokenStorage: InMemoryTokenStorage(),
        httpClient: server.http_,
        autoStartHealthProbe: false,
        onPull: () async => pulled++,
      );
      addTearDown(sync.dispose);
      return ApiMechanicsRepository(db, server.client, syncService: sync);
    }

    Future<void> queueSale({String status = 'pending'}) => db
        .into(db.outboxOps)
        .insert(
          OutboxOpsCompanion.insert(
            opId: 'op-$status',
            idempotencyKey: 'k-$status',
            type: 'sale.create',
            payload: jsonEncode({'id': 's1', 'items': []}),
            aggregates: jsonEncode(['sale:s1']),
            createdAt: DateTime.now().toUtc(),
            status: status,
          ),
        );

    test('nothing to send: no push, and no pull of everything', () async {
      server.add(1);
      expect(await repo().getMechanics(), hasLength(1));
      await pumpEventQueue();
      expect(server.posts, isEmpty);
      expect(pulled, 0);
    });

    test('a stuck op alone is nothing to send', () async {
      await queueSale(status: 'stuck');
      await repo().getMechanics();
      await pumpEventQueue();
      expect(server.posts, isEmpty);
      expect(pulled, 0);
    });

    test('a sale is waiting: it goes out, then everything is pulled', () async {
      await queueSale();
      await repo().getMechanics();
      await pumpEventQueue();
      expect(server.posts, ['/api/v1/sync/push']);
      expect(await db.select(db.outboxOps).get(), isEmpty);
      expect(pulled, 1);
    });
  });
}
