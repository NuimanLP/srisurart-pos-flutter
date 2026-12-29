// Server → client: every field the server sends for a row of a list is read. The
// rows are the real server's: `server/test/server-response-fixtures.e2e-spec.ts`
// puts each into Postgres and must get it back exactly.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/api_customers_repository.dart';
import 'package:srisurart_pos/data/repositories/api_mechanics_repository.dart';
import 'package:srisurart_pos/data/repositories/api_products_repository.dart';

import '../pull_sync_test.dart' show InMemoryTokenStorage;

/// Sent, and left alone on purpose: the old alias of `totalDiscount`
/// (`patchMechanicAfter` in api_wire.dart).
const _notRead = {'totalCredit'};

/// The cached row after a pull of [row], or null when the pull refused it.
Future<String?> _pulled(String list, Map<String, dynamic> row) async {
  final client = ApiClient(
    baseUrl: 'http://test',
    tokenStorage: InMemoryTokenStorage(),
    httpClient: MockClient(
      (req) async => http.Response(
        jsonEncode({
          'data': [row],
          'meta': {'nextCursor': null},
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    ),
  );
  final db = AppDatabase(NativeDatabase.memory());
  final (sync, rows) = switch (list) {
    'products' => (
      ApiProductsRepository(db, client).syncFromServer,
      () async => {...await db.select(db.products).get()},
    ),
    'customers' => (
      ApiCustomersRepository(db, client).syncFromServer,
      () async => {...await db.select(db.customers).get()},
    ),
    'mechanics' => (
      ApiMechanicsRepository(db, client).syncFromServer,
      () async => {...await db.select(db.mechanics).get()},
    ),
    _ => fail('no pull of $list here'),
  };
  try {
    final seeded = await rows();
    await sync();
    final pulled = (await rows()).difference(seeded);
    return pulled.isEmpty ? null : '${pulled.single}';
  } finally {
    await db.close();
  }
}

void main() {
  final dir = Directory('../docs/Backend_design/fixtures/server-responses');
  for (final file in dir.listSync().whereType<File>()) {
    final list = file.uri.pathSegments.last.replaceFirst('.json', '');
    test('GET /$list: every field that is sent is read', () async {
      final row = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final whole = await _pulled(list, row);
      expect(whole, contains(row['id'] as String));
      expect(
        [
          for (final field in row.keys)
            if (await _pulled(list, {...row}..remove(field)) == whole) field,
        ],
        row.keys.where(_notRead.contains),
        reason: 'sent by the server, ignored by the till',
      );
    });
  }
}
