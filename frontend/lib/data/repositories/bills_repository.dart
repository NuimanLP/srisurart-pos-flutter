// BillsRepository — the read side of the บิลทั้งหมด screen. Reads only: it
// writes nothing, neither to the server nor to this device's cache.
//
// Drift build: this device's bills. API build ([ApiBillsRepository]): the
// server's, because `BillHistorySync` may not have filled the cache yet.

import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/network/api_client.dart';
import '../../domain/models/aggregates.dart';
import '../db/database.dart';
import 'api/api_wire.dart';
import 'sales_repository.dart';

/// One bill of the list.
class BillEntry {
  final SaleWithItems bill;

  /// productId → units credited back.
  final Map<String, int> returned;

  /// Sold on this device and not on the server yet (API build).
  final bool notOnServer;

  const BillEntry(
    this.bill, {
    this.returned = const {},
    this.notOnServer = false,
  });

  int get returnedQty => returned.values.fold(0, (a, b) => a + b);
  int get soldQty => bill.items.fold(0, (a, i) => a + i.qty);
}

class BillList {
  /// Newest first.
  final List<BillEntry> bills;

  /// The server did not answer: only what this device knows.
  final bool localOnly;

  const BillList(this.bills, {this.localOnly = false});
}

class BillsRepository {
  final AppDatabase db;
  BillsRepository(this.db);

  /// Every bill dated from [from] (inclusive) to [to] (exclusive).
  /// [askServer] false skips the server when it is known to be away.
  Future<BillList> getBills({
    required DateTime from,
    required DateTime to,
    bool askServer = true,
  }) async => BillList(await _local(from, to));

  Future<List<BillEntry>> _local(DateTime from, DateTime to) async {
    final sales = await SalesRepository(db).getSales(from: from, to: to);
    if (sales.isEmpty) return const [];
    // A credit note is never older than its bill.
    final notes = await (db.select(
      db.returns,
    )..where((t) => t.date.isBiggerOrEqualValue(from))).get();
    final saleOf = {for (final n in notes) n.id: n.saleId};
    final lines = saleOf.isEmpty
        ? const <ReturnItemRow>[]
        : await (db.select(
            db.returnItems,
          )..where((t) => t.returnId.isIn(saleOf.keys))).get();
    final returned = <String, Map<String, int>>{};
    for (final l in lines) {
      _add(returned, saleOf[l.returnId]!, l.productId, l.qty);
    }
    return [
      for (final s in sales)
        BillEntry(s, returned: returned[s.sale.id] ?? const {}),
    ];
  }
}

void _add(
  Map<String, Map<String, int>> bySale,
  String saleId,
  String productId,
  int qty,
) {
  final m = bySale[saleId] ??= {};
  m[productId] = (m[productId] ?? 0) + qty;
}

class ApiBillsRepository extends BillsRepository {
  ApiBillsRepository(super.db, this.api);

  final ApiClient api;

  @override
  Future<BillList> getBills({
    required DateTime from,
    required DateTime to,
    bool askServer = true,
  }) async {
    // Read before the server, so a bill that reaches it in between is found
    // there and not called missing.
    final local = await _local(from, to);
    if (!askServer) return BillList(local, localOnly: true);
    try {
      return BillList(_merge(local, await _server(from, to)));
    } on Exception {
      // No answer, a 5xx, or a body that is not ours. An ended session is
      // ApiClient's to report (it sends the app to the login page).
      return BillList(local, localOnly: true);
    }
  }

  Future<List<BillEntry>> _server(DateTime from, DateTime to) async {
    final since = from.toUtc().toIso8601String();
    // `to` is inclusive on the server and its dates have microseconds: ask up
    // to the last one before midnight.
    final until = to
        .subtract(const Duration(milliseconds: 1))
        .toUtc()
        .toIso8601String()
        .replaceFirst('Z', '999Z');
    final sales = await _allPages('/api/v1/sales', {
      'from': since,
      'to': until,
    });
    if (sales.isEmpty) return const [];
    final notes = await _allPages('/api/v1/returns', {'from': since});
    final returned = <String, Map<String, int>>{};
    for (final n in notes) {
      for (final l in (n['items'] as List).cast<Map<String, dynamic>>()) {
        _add(
          returned,
          n['saleId'] as String,
          l['productId'] as String,
          l['qty'] as int,
        );
      }
    }
    return [
      for (final s in sales)
        BillEntry(billFromWire(s), returned: returned[s['id']] ?? const {}),
    ];
  }

  /// Every row of a list endpoint. A bill sold while the pages are being read
  /// pushes the rest down one, so a row can come twice: kept once, by id.
  Future<List<Map<String, dynamic>>> _allPages(
    String path,
    Map<String, String> query,
  ) async {
    final byId = <String, Map<String, dynamic>>{};
    for (var page = 1; ; page++) {
      final res = await api.getPaginated(
        path,
        queryParameters: {...query, 'page': page, 'limit': 200},
      );
      for (final row in res.data.cast<Map<String, dynamic>>()) {
        byId[row['id'] as String] = row;
      }
      if (res.data.isEmpty || page >= res.totalPages) {
        return byId.values.toList();
      }
    }
  }

  /// The server's bills, plus what this device did that has not reached it: a
  /// bill sold offline, a bill voided or partly returned offline.
  List<BillEntry> _merge(List<BillEntry> local, List<BillEntry> server) {
    final here = {for (final b in local) b.bill.sale.id: b};
    final merged = [
      for (final s in server) _withLocalWork(s, here.remove(s.bill.sale.id)),
      for (final l in here.values)
        BillEntry(l.bill, returned: l.returned, notOnServer: true),
    ];
    return merged..sort((a, b) => b.bill.sale.date.compareTo(a.bill.sale.date));
  }

  BillEntry _withLocalWork(BillEntry s, BillEntry? l) {
    if (l == null) return s;
    final sale = s.bill.sale;
    return BillEntry(
      SaleWithItems(
        sale.copyWith(
          voided: sale.voided || l.bill.sale.voided,
          voidReason: Value(sale.voidReason ?? l.bill.sale.voidReason),
        ),
        s.bill.items,
      ),
      returned: {
        for (final id in {...s.returned.keys, ...l.returned.keys})
          id: math.max(s.returned[id] ?? 0, l.returned[id] ?? 0),
      },
    );
  }
}

/// A `GET /sales` row → the row classes the screens read. Every value is the
/// one stored with the bill. A line's `rowId` is its `lineNo`.
SaleWithItems billFromWire(Map<String, dynamic> s) {
  final id = s['id'] as String;
  return SaleWithItems(
    SaleRow(
      id: id,
      receiptNo: s['receiptNo'] as String,
      subtotal: money(s['subtotal']),
      discount: money(s['discount']),
      total: money(s['total']),
      paymentMethod: s['paymentMethod'] as String,
      customerId: s['customerId'] as String?,
      customerName: s['customerName'] as String?,
      mechanicId: s['mechanicId'] as String?,
      mechanicName: s['mechanicName'] as String?,
      mechanicDelta: moneyOrNull(s['mechanicDelta']),
      pointsGranted: s['pointsGranted'] as int,
      date: stamp(s['date']),
      voided: s['voided'] as bool,
      voidedAt: stampOrNull(s['voidedAt']),
      shiftId: s['shiftId'] as String?,
      soldOffline: s['soldOffline'] as bool? ?? false,
      voidReason: s['voidReason'] as String?,
      paymentAccountId: s['paymentAccountId'] as String?,
    ),
    [
      for (final i in (s['items'] as List).cast<Map<String, dynamic>>())
        SaleItemRow(
          rowId: i['lineNo'] as int,
          saleId: id,
          productId: i['productId'] as String,
          partNo: i['partNo'] as String?,
          name: i['name'] as String,
          nameTH: i['nameTH'] as String?,
          qty: i['qty'] as int,
          price: money(i['price']),
          costAtSale: moneyOrNull(i['costAtSale']),
        ),
    ],
  );
}

/// A `GET /returns` row → the row classes the screens read, as [billFromWire].
ReturnWithItems noteFromWire(Map<String, dynamic> r) {
  final id = r['id'] as String;
  return ReturnWithItems(
    ReturnRow(
      id: id,
      cnNo: r['cnNo'] as String,
      saleId: r['saleId'] as String,
      receiptNo: r['receiptNo'] as String,
      refundSubtotal: money(r['refundSubtotal']),
      refundDiscount: money(r['refundDiscount']),
      refundTotal: money(r['refundTotal']),
      refundMethod: r['refundMethod'] as String,
      reason: r['reason'] as String? ?? '',
      customerId: r['customerId'] as String?,
      mechanicId: r['mechanicId'] as String?,
      mechanicName: r['mechanicName'] as String?,
      date: stamp(r['date']),
    ),
    [
      for (final i in (r['items'] as List).cast<Map<String, dynamic>>())
        ReturnItemRow(
          rowId: i['lineNo'] as int,
          returnId: id,
          productId: i['productId'] as String,
          name: i['name'] as String,
          qty: i['qty'] as int,
          price: money(i['price']),
          originalQty: i['originalQty'] as int?,
        ),
    ],
  );
}
