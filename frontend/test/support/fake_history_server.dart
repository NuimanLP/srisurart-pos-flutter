// `GET /sales`, `GET /sales/:id` and `GET /returns` as the server answers them
// (`sale-reads.service.ts`, `returns.service.ts`): newest first, 200 a page,
// `from`/`to` inclusive on the bill's own `date`, money as strings.

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:srisurart_pos/core/network/api_client.dart';

class FakeHistoryServer {
  final sales = <Map<String, dynamic>>[];
  final returns = <Map<String, dynamic>>[];
  final requests = <Uri>[];

  /// Answers this instead, when it is not null.
  Future<http.Response?> Function(http.Request req)? intercept;

  late final api = ApiClient(
    baseUrl: 'http://server.test',
    httpClient: MockClient(handle),
  );

  Iterable<Uri> asked(String feed) =>
      requests.where((u) => u.path == '/api/v1/$feed');

  Map<String, dynamic> sell(
    String id,
    DateTime date, {
    int qty = 1,
    double price = 107,
    String? shiftId,
    bool soldOffline = false,
  }) {
    final bill = <String, dynamic>{
      'id': id,
      'receiptNo': 'RC-$id',
      'subtotal': (qty * price).toStringAsFixed(2),
      'discount': '0.00',
      'total': (qty * price).toStringAsFixed(2),
      'paymentMethod': 'เงินสด',
      'pointsGranted': 0,
      'date': date.toUtc().toIso8601String(),
      'voided': false,
      'soldOffline': soldOffline,
      'shiftId': shiftId,
      'items': [
        {
          'lineNo': 1,
          'productId': 'p1',
          'partNo': 'P-1',
          'name': 'Pad',
          'nameTH': 'ผ้าเบรก',
          'qty': qty,
          'price': price.toStringAsFixed(2),
          'costAtSale': '60.00',
        },
      ],
    };
    sales.add(bill);
    return bill;
  }

  void voidBill(String id, DateTime at, String reason) {
    sales.singleWhere((s) => s['id'] == id)
      ..['voided'] = true
      ..['voidedAt'] = at.toUtc().toIso8601String()
      ..['voidReason'] = reason;
  }

  /// A credit note for [qty] of the bill; giving back the last one voids it.
  void giveBack(String id, String saleId, DateTime date, {int qty = 1}) {
    final sale = sales.singleWhere((s) => s['id'] == saleId);
    final line = (sale['items'] as List).single as Map;
    final refund = (qty * double.parse(line['price'] as String))
        .toStringAsFixed(2);
    returns.add({
      'id': id,
      'cnNo': 'CN-$id',
      'saleId': saleId,
      'receiptNo': sale['receiptNo'],
      'refundSubtotal': refund,
      'refundDiscount': '0.00',
      'refundTotal': refund,
      'refundMethod': 'เงินสด',
      'reason': 'ชำรุด',
      'date': date.toUtc().toIso8601String(),
      'items': [
        {
          'lineNo': 1,
          'productId': line['productId'],
          'name': line['name'],
          'qty': qty,
          'price': line['price'],
          'originalQty': line['qty'],
        },
      ],
    });
    final back = returns
        .where((r) => r['saleId'] == saleId)
        .fold(0, (n, r) => n + ((r['items'] as List).single['qty'] as int));
    if (back >= (line['qty'] as int)) voidBill(saleId, date, 'คืนสินค้าครบ');
  }

  Future<http.Response> handle(http.Request req) async {
    requests.add(req.url);
    final other = await intercept?.call(req);
    return other ?? answer(req);
  }

  Future<http.Response> answer(http.Request req) async {
    final [_, _, feed, ...rest] = req.url.pathSegments;
    final all = feed == 'sales' ? sales : returns;
    if (rest case [final id]) {
      final one = all.where((r) => r['id'] == id).firstOrNull;
      return one == null
          ? json(404, {
              'status': 'error',
              'error': {'code': 'SALE_NOT_FOUND', 'message': 'x'},
            })
          : json(200, {'status': 'success', 'data': one});
    }
    final q = req.url.queryParameters;
    DateTime? at(String k) => q[k] == null ? null : DateTime.parse(q[k]!);
    final rows = [
      for (final r in all)
        if (DateTime.parse(r['date'] as String) case final d
            when !(at('from')?.isAfter(d) ?? false) &&
                !(at('to')?.isBefore(d) ?? false))
          r,
    ]..sort((a, b) {
        final d = (b['date'] as String).compareTo(a['date'] as String);
        return d != 0 ? d : (b['id'] as String).compareTo(a['id'] as String);
      });
    final page = int.parse(q['page']!), limit = int.parse(q['limit']!);
    return json(200, {
      'status': 'success',
      'data': rows.skip((page - 1) * limit).take(limit).toList(),
      'meta': {
        'total': rows.length,
        'page': page,
        'limit': limit,
        'totalPages': (rows.length / limit).ceil(),
      },
    });
  }

  static http.Response json(int status, Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}
