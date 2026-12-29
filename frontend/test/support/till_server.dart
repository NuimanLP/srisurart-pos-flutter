// A shop's server, small enough to read: stock, ledgers, bills and credit notes
// in whole satang, a key that answers one body once, and the list pages with
// their cursor. For the tests in which everything can happen in any order.
import 'dart:convert';

import 'package:http/http.dart' as http;

int _satang(Object? wire) => (double.parse('$wire') * 100).round();
String _baht(int satang) => (satang / 100).toStringAsFixed(2);

class TillServer {
  TillServer({required this.period});

  final String period;
  final products = <String, Map<String, dynamic>>{};
  final customers = <String, Map<String, dynamic>>{};
  final mechanics = <String, Map<String, dynamic>>{};

  /// By id, the bodies as they were sent, with the number each was given.
  final bills = <String, Map<String, dynamic>>{};
  final notes = <String, Map<String, dynamic>>{};

  final _answers = <String, (String, http.Response)>{};
  var _receipts = 0;
  var _creditNotes = 0;

  /// Every write is a minute after the last: a pull asks from 30 seconds before
  /// its cursor, which must not hide what the cursor itself misses.
  var _minutes = 0;
  String get _now =>
      DateTime.utc(2026, 9).add(Duration(minutes: _minutes)).toIso8601String();
  void _changed(Map<String, dynamic> row) {
    _minutes++;
    row['updatedAt'] = _now;
  }

  void addProduct(String id, {int stock = 0}) => _changed(
    products[id] = {
      'id': id, 'partNo': 'PN-$id', 'name': id, 'nameTH': id, 'category': 'c',
      'brand': '', 'price': '100.00', 'cost': '60.00', 'stock': stock,
      'minStock': 0, 'deletedAt': null,
    },
  );

  void addCustomer(String id) => _changed(
    customers[id] = {
      'id': id, 'code': id, 'name': id, 'nameTH': id, 'points': 0,
      'totalSpend': '0.00', 'createdAt': '2026-09-01', 'deletedAt': null,
    },
  );

  void addMechanic(String id) => _changed(
    mechanics[id] = {
      'id': id, 'code': id, 'name': id, 'createdAt': '2026-09-01',
      'creditLimit': '0.00', 'creditBalance': '0.00', 'totalSales': '0.00',
      'totalDiscount': '0.00', 'totalMarkup': '0.00', 'deletedAt': null,
    },
  );

  void _add(Map<String, dynamic> row, String field, int satang) =>
      row[field] = _baht(_satang(row[field]) + satang);

  /// The owner counts the shelf, at another device.
  void setStock(String id, int stock) =>
      _changed(products[id]!..['stock'] = stock);

  /// Another device sells for 100 baht on credit.
  void sellElsewhere({required String customer, required String mechanic}) {
    final c = customers[customer]!, m = mechanics[mechanic]!;
    c['points'] += 10;
    _add(c, 'totalSpend', 10000);
    _add(m, 'totalSales', 10000);
    _add(m, 'creditBalance', 10000);
    _changed(c);
    _changed(m);
  }

  http.Response handle(http.Request req) {
    final path = req.url.path.replaceFirst('/api/v1/', '');
    if (path == '/health/ready') return http.Response('', 200);
    if (req.method == 'GET') return _page(path, req.url.queryParameters);
    final body = req.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(req.body) as Map<String, dynamic>;
    final key = req.headers['Idempotency-Key'] ?? '';
    if (path == 'sync/push') return _push(body);
    if (path == 'sync/discards') {
      final id = body['clientId'];
      final has = bills.containsKey(id) || notes.containsKey(id);
      return _ok({'serverHasRow': has});
    }
    if (path.endsWith('/settle')) {
      return _settle(req.url.pathSegments.reversed.elementAt(1), key);
    }
    return _once(key, req.body, () => _do(path, body));
  }

  http.Response _once(String key, String body, http.Response Function() run) {
    final before = _answers[key];
    if (before != null) {
      return before.$1 == body
          ? before.$2
          : error(409, 'IDEMPOTENCY_KEY_REUSED');
    }
    final answer = run();
    if (answer.statusCode < 300) _answers[key] = (body, answer);
    return answer;
  }

  http.Response _do(String what, Map<String, dynamic> body) => switch (what) {
    'sales' || 'sale.create' => _sell(body, pushed: what == 'sale.create'),
    'returns' || 'return.create' => _takeBack(body),
    'credit_payment.create' => _pay(body['mechanicId'], body),
    'sale.void_offline' => _void(bills[body['saleId']]!),
    _ => switch (what.split('/')) {
      ['products', final id, 'adjust-stock'] => _count(id, body),
      ['products'] => _create(body, 'p', products, addProduct),
      ['customers'] => _create(body, 'c', customers, addCustomer),
      ['mechanics'] => _create(body, 'm', mechanics, addMechanic),
      ['products', final id] => _edit(products[id]!, body),
      ['customers', final id] => _edit(customers[id]!, body),
      ['mechanics', final id] => _edit(mechanics[id]!, body),
      ['purchase-orders', _, 'receive'] => _receive(),
      ['mechanics', final id, 'credit-payments'] => _pay(id, body),
      _ => error(404, 'NOT_FOUND'),
    },
  };

  http.Response _count(String id, Map<String, dynamic> body) {
    setStock(id, products[id]!['stock'] + body['delta']);
    return _ok({'stockAfter': products[id]!['stock']});
  }

  http.Response _create(
    Map<String, dynamic> body,
    String kind,
    Map<String, Map<String, dynamic>> list,
    void Function(String id) add,
  ) {
    final id = body['id'] as String? ?? '$kind${list.length + 1}';
    add(id);
    return _ok(list[id]!..addAll(body), 201);
  }

  http.Response _edit(Map<String, dynamic> row, Map<String, dynamic> body) {
    _changed(row..addAll(body));
    return _ok(row);
  }

  /// The one order there is: five of p1, which now cost 80.
  http.Response _receive() {
    final p = products['p1']!..['cost'] = '80.00';
    setStock('p1', p['stock'] + 5);
    return _ok({
      'receivedAt': _now,
      'updated': [
        {
          'productId': 'p1', 'partNo': p['partNo'], 'stockAfter': p['stock'],
          'costAfter': p['cost'],
        },
      ],
      'unmatched': <Object>[],
    });
  }

  http.Response _pay(String id, Map<String, dynamic> body) {
    final m = mechanics[id]!;
    _add(m, 'creditBalance', -_satang(body['amount']));
    _changed(m);
    return _ok({
      ...body, 'receiptNo': 'CP-1',
      'mechanicCreditBalanceAfter': m['creditBalance'],
    }, 201);
  }

  http.Response _void(Map<String, dynamic> bill) {
    bill['voided'] = true;
    final items = (bill['items'] as List).cast<Map<String, dynamic>>();
    for (final i in items) {
      final p = i['productId'] as String;
      setStock(p, products[p]!['stock'] + i['qty']);
    }
    final total = -_satang(bill['total']);
    final c = customers[bill['customerId']]!, m = mechanics[bill['mechanicId']]!;
    c['points'] -= bill['pointsGranted'];
    _add(c, 'totalSpend', total);
    _add(m, 'totalSales', total);
    _add(m, 'creditBalance', total);
    _changed(c);
    _changed(m);
    return _ok({
      'saleId': bill['id'], 'status': 'voided',
      'stockRestored': [
        for (final i in items)
          {
            'productId': i['productId'],
            'stock': products[i['productId']]!['stock'],
          },
      ],
    });
  }

  http.Response _settle(String id, String key) {
    final bill = bills[id];
    if (bill == null) {
      final (what, _) = _answers.putIfAbsent(
        key,
        () => ('settle $id', error(409, 'IDEMPOTENCY_KEY_REUSED')),
      );
      if (what != 'settle $id') return error(409, 'IDEMPOTENCY_KEY_REUSED');
      return _ok({'recorded': false});
    }
    return _ok({
      'recorded': true,
      'sale': {...bill, 'voided': bill['voided'] ?? false},
    });
  }

  http.Response _push(Map<String, dynamic> body) {
    final results = <Map<String, dynamic>>[];
    for (final op in (body['ops'] as List).cast<Map<String, dynamic>>()) {
      final payload = op['payload'] as Map<String, dynamic>;
      http.Response run() => _do(op['type'] as String, payload);
      // One that was recorded online is known by its id: its body was another.
      final id = payload['id'];
      final key = op['idempotencyKey'] as String;
      // And a key that a settle has closed is this bill's own: it takes it over.
      if (_answers[key]?.$1 == 'settle $id') _answers.remove(key);
      final answer = bills.containsKey(id) || notes.containsKey(id)
          ? run()
          : _once(key, jsonEncode(payload), run);
      final said = jsonDecode(answer.body) as Map<String, dynamic>;
      results.add({
        'opId': op['opId'],
        if (answer.statusCode < 300) ...{
          'status': 'applied',
          'response': said['data'],
        } else ...{
          'status': 'rejected',
          'code': (said['error'] as Map)['code'],
          'message': 'x',
        },
      });
    }
    return _ok({'results': results});
  }

  http.Response _sell(Map<String, dynamic> body, {required bool pushed}) {
    final id = body['id'] as String;
    final known = bills[id];
    if (known != null) {
      if (known['total'] != body['total']) return error(409, 'SALE_ID_REUSED');
      return _ok(_saleReply(known), 201);
    }
    final items = (body['items'] as List).cast<Map<String, dynamic>>();
    final want = <String, int>{};
    for (final i in items) {
      final p = i['productId'] as String;
      want[p] = (want[p] ?? 0) + (i['qty'] as int);
    }
    if (want.entries.any((w) => products[w.key]!['stock'] < w.value)) {
      return error(409, 'INSUFFICIENT_STOCK');
    }
    want.forEach((p, qty) => setStock(p, products[p]!['stock'] - qty));
    final total = _satang(body['total']);
    final points = total ~/ 1000;
    final customer = customers[body['customerId']];
    if (customer != null) {
      customer['points'] += points;
      _add(customer, 'totalSpend', total);
      _changed(customer);
    }
    final mechanic = mechanics[body['mechanicId']];
    if (mechanic != null) {
      final delta = _satang(body['mechanicDelta'] ?? 0);
      _add(mechanic, 'totalSales', total);
      _add(mechanic, delta < 0 ? 'totalDiscount' : 'totalMarkup', delta.abs());
      if (body['paymentMethod'] == 'เครดิตช่าง') {
        _add(mechanic, 'creditBalance', total);
      }
      _changed(mechanic);
    }
    // An offline number is kept if nobody has it.
    final printed = body['receiptNo'];
    final free = !bills.values.any((b) => b['receiptNo'] == printed);
    final no = pushed && printed is String && free
        ? printed
        : 'RC01-$period-${'${_receipts + 1}'.padLeft(4, '0')}';
    final n = int.parse(no.split('-').last);
    if (n > _receipts) _receipts = n;
    final bill = bills[id] = {
      ...body,
      'receiptNo': no,
      'pointsGranted': points,
      'date': body['date'] ?? _now,
      'shiftId': 'shift-1',
      'items': [
        for (final i in items) {...i, 'costAtSale': '60.00'},
      ],
    };
    return _ok(_saleReply(bill), 201);
  }

  Map<String, dynamic> _saleReply(Map<String, dynamic> bill) => {
    ...bill,
    ..._after(bill, bill['items'] as List),
  };

  Map<String, dynamic> _after(Map<String, dynamic> bill, List items) => {
    'products': [
      for (final id in {for (final i in items) i['productId']})
        {'id': id, 'stock': products[id]!['stock']},
    ],
    'customerAfter': ?customers[bill['customerId']],
    'mechanicAfter': ?mechanics[bill['mechanicId']],
  };

  http.Response _takeBack(Map<String, dynamic> body) {
    final id = body['id'] as String;
    final known = notes[id];
    final bill = bills[body['saleId']];
    if (known != null) {
      return _ok({...known, ..._after(bill!, known['items'] as List)}, 201);
    }
    if (bill == null) return error(404, 'SALE_NOT_FOUND');
    if (bill['voided'] == true) return error(409, 'SALE_VOIDED');
    final items = (body['items'] as List).cast<Map<String, dynamic>>();
    final earlier = notes.values.where((n) => n['saleId'] == bill['id']);
    int back(String p, Iterable<Map<String, dynamic>> notes) => [
      for (final n in notes)
        for (final i in n['items'] as List)
          if (i['productId'] == p) i['qty'] as int,
    ].fold(0, (s, q) => s + q);
    int sold(String p) => [
      for (final i in bill['items'] as List)
        if (i['productId'] == p) i['qty'] as int,
    ].fold(0, (s, q) => s + q);
    for (final i in items) {
      final p = i['productId'] as String;
      if (i['qty'] > sold(p) - back(p, earlier)) {
        return error(409, 'OVER_REFUND');
      }
    }
    // These bills have no discount, and points and mechanic money are whole per
    // piece: what a share comes to is not what is looked at here.
    final refund = items.fold<int>(
      0,
      (s, i) => s + _satang(i['price']) * (i['qty'] as int),
    );
    final share = refund / _satang(bill['total']);
    for (final i in items) {
      final p = i['productId'] as String;
      setStock(p, products[p]!['stock'] + i['qty']);
    }
    final customer = customers[bill['customerId']];
    if (customer != null) {
      customer['points'] -= refund ~/ 1000;
      _add(customer, 'totalSpend', -refund);
      _changed(customer);
    }
    final mechanic = mechanics[bill['mechanicId']];
    if (mechanic != null) {
      final delta = (_satang(bill['mechanicDelta'] ?? 0) * share).round();
      _add(mechanic, 'totalSales', -refund);
      _add(mechanic, delta < 0 ? 'totalDiscount' : 'totalMarkup', -delta.abs());
      if (body['refundMethod'] == 'หักจากเครดิต') {
        _add(mechanic, 'creditBalance', -refund);
      }
      _changed(mechanic);
    }
    _creditNotes++;
    final note = <String, dynamic>{
      ...body,
      'cnNo':
          body['cnNo'] ??
          'CN01-$period-${'$_creditNotes'.padLeft(4, '0')}',
      'receiptNo': bill['receiptNo'],
      'refundSubtotal': _baht(refund),
      'refundDiscount': '0.00',
      'refundTotal': _baht(refund),
      'date': body['date'] ?? _now,
      'customerId': bill['customerId'],
      'mechanicId': bill['mechanicId'],
    };
    notes[id] = note;
    final units = (bill['items'] as List).fold<int>(
      0,
      (s, i) => s + (i['qty'] as int),
    );
    final returned = {
      for (final i in bill['items'] as List) i['productId'] as String,
    }.fold<int>(
      0,
      (s, p) => s + back(p, notes.values.where((n) => n['saleId'] == bill['id'])),
    );
    if (returned == units) bill['voided'] = true;
    note['saleVoided'] = bill['voided'] ?? false;
    return _ok({...note, ..._after(bill, items)}, 201);
  }

  http.Response _page(String list, Map<String, String> q) {
    final rows = switch (list) {
      'products' => products,
      'customers' => customers,
      _ => mechanics,
    };
    final since = DateTime.parse(q['updatedSince']!);
    final after = q['afterId'];
    final page = [
      for (final r in rows.values)
        if (DateTime.parse(r['updatedAt'] as String) case final at
            when at.isAfter(since) ||
                at.isAtSameMomentAs(since) &&
                    (after == null || (r['id'] as String).compareTo(after) > 0))
          r,
    ]..sort((a, b) => '${a['updatedAt']}'.compareTo('${b['updatedAt']}'));
    final some = page.take(3).toList(); // small, so that a pull has many pages
    return _json(200, {
      'status': 'success',
      'data': some,
      'meta': {
        'nextCursor': some.isEmpty
            ? null
            : {
                'updatedSince': some.last['updatedAt'],
                'afterId': some.last['id'],
              },
      },
    });
  }

  static http.Response error(int status, String code) => _json(status, {
    'status': 'error',
    'error': {'code': code, 'message': code},
  });

  static http.Response _ok(Object data, [int status = 200]) =>
      _json(status, {'status': 'success', 'data': data});

  static http.Response _json(int status, Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}
