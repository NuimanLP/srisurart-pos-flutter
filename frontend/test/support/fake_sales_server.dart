// The server's side of `POST /sales` and `POST /sales/:id/settle`, with the rules
// that decide whether a bill can exist twice (`idempotency.service.ts`,
// `sales.service.ts`): a key replays the same body and refuses another one, an
// id is one bill, and the credit limit is checked only for a new bill. Settling
// uses up the key of a bill that is not there (`test/sale-settle.e2e-spec.ts`).

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class FakeSalesServer {
  /// The recorded bills, by id: the body of each, as it was sent.
  final bills = <String, Map<String, dynamic>>{};
  final requests = <http.Request>[];

  final _keys = <String, String>{};
  final creditBalance = <String, double>{};
  double creditLimit = double.infinity;

  /// What the next `POST /sales` does instead of answering, once.
  Future<http.Response> Function(http.Request req)? nextPost;

  /// What every `POST /sales/:id/settle` does instead of answering.
  Future<http.Response> Function(http.Request req)? onSettle;

  Iterable<http.Request> get posts =>
      requests.where((r) => r.method == 'POST' && r.url.path == '/api/v1/sales');

  /// The different ids and keys that bills were sent under.
  Set<(Object?, String?)> get sentPairs => {
    for (final r in posts)
      ((jsonDecode(r.body) as Map)['id'], r.headers['Idempotency-Key']),
  };

  Iterable<http.Request> get settles =>
      requests.where((r) => r.url.path.endsWith('/settle'));

  List<String> get totals => [for (final b in bills.values) '${b['total']}'];

  Future<http.Response> handle(http.Request req) async {
    requests.add(req);
    if (req.method == 'POST' && req.url.path == '/api/v1/sales') {
      final next = nextPost;
      nextPost = null;
      return next == null ? post(req) : next(req);
    }
    if (req.method == 'POST' && req.url.path.endsWith('/settle')) {
      final other = onSettle;
      return other == null ? settle(req) : other(req);
    }
    return error(404, 'NOT_FOUND');
  }

  http.Response settle(http.Request req) {
    final [..., id, _] = req.url.pathSegments;
    final by = _keys.putIfAbsent(
      req.headers['Idempotency-Key']!,
      () => 'settle $id',
    );
    final bill = bills[id];
    if (bill == null && by != 'settle $id') {
      return error(409, 'IDEMPOTENCY_KEY_REUSED');
    }
    return _json(200, {
      'status': 'success',
      'data': {'recorded': bill != null, if (bill != null) 'sale': _read(bill)},
    });
  }

  /// Records the bill and loses the answer: nginx's own 504.
  Future<http.Response> commitThen504(http.Request req) async {
    post(req);
    return http.Response('<html>504 Gateway Time-out</html>', 504);
  }

  http.Response post(http.Request req) {
    final key = req.headers['Idempotency-Key']!;
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    final id = body['id'] as String;
    if (_keys.containsKey(key)) {
      if (_keys[key] != req.body) return error(409, 'IDEMPOTENCY_KEY_REUSED');
      return _created(bills[id]!);
    }
    final existing = bills[id];
    if (existing != null) {
      if (existing['total'] != body['total']) return error(409, 'SALE_ID_REUSED');
      return _created(existing);
    }
    final mechanic = body['mechanicId'] as String?;
    if (mechanic != null && body['paymentMethod'] == 'เครดิตช่าง') {
      final after =
          (creditBalance[mechanic] ?? 0) + double.parse(body['total'] as String);
      if (after > creditLimit && body['overrideCreditLimit'] != true) {
        return error(409, 'CREDIT_LIMIT_EXCEEDED', {
          'newBalance': after.toStringAsFixed(2),
          'creditLimit': creditLimit.toStringAsFixed(2),
        });
      }
      creditBalance[mechanic] = after;
    }
    _keys[key] = req.body;
    bills[id] = body;
    return _created(body);
  }

  http.Response _created(Map<String, dynamic> bill) => _json(201, {
    'status': 'success',
    'data': {
      for (final k in ['id', 'total', 'paymentAccountId']) k: bill[k],
      ..._numbers(bill),
      'items': [
        for (final i in bill['items'] as List)
          {'lineNo': i['lineNo'], 'productId': i['productId'], 'costAtSale': '1.00'},
      ],
    },
  });

  /// As it is read back: the whole bill, but no stock and no ledgers.
  Map<String, dynamic> _read(Map<String, dynamic> bill) => {
    ...bill,
    ..._numbers(bill),
    'voided': bill['voided'] ?? false,
    'items': [
      for (final i in bill['items'] as List) {...i as Map, 'costAtSale': '1.00'},
    ],
  };

  Map<String, dynamic> _numbers(Map<String, dynamic> bill) => {
    'receiptNo': 'RC-${bills.keys.toList().indexOf(bill['id'] as String) + 1}',
    'pointsGranted': 0,
    'date': '2026-12-26T03:00:00.000Z',
    'shiftId': 'shift-1',
  };

  static http.Response error(int status, String code, [Object? details]) =>
      _json(status, {
        'status': 'error',
        'error': {'code': code, 'message': code, 'details': ?details},
      });

  static http.Response _json(int status, Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}
