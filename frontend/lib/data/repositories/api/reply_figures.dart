// Which of two figures of the server's is the newer one: the stock and running
// totals in the reply to a write, or those that are here already.
//
// 🔴 The reply does not say. It may be the one the server stored for the first
// press, or be overtaken by a pull that has read a later change; and a pull never
// asks for that row again. `updatedAt` cannot decide: the server's is the time a
// transaction began, not the order they ended in, and Drift keeps whole seconds.
//
// So the pull decides, whose cursor is the server's own. A figure of a reply is
// taken only when nothing was written to that row since the request was sent, and
// the request was sent once. Otherwise it is left out: whatever this write did to
// the row is either in it by now or has a later `updatedAt` than the cursor, and
// the next pull brings it.

import '../../db/database.dart';

class ReplyFigures {
  ReplyFigures._(this._db, this._products, this._customer, this._mechanic);

  final AppDatabase _db;
  final Set<String> _products;
  final String? _customer, _mechanic;

  /// The rows before the request, by id. Null when it had been sent before.
  Map<String, Object>? _before;

  /// Call it before the request is sent; [again] when that is not the first time.
  static Future<ReplyFigures> before(
    AppDatabase db, {
    Iterable<String> products = const [],
    String? customer,
    String? mechanic,
    required bool again,
  }) async {
    final it = ReplyFigures._(db, products.toSet(), customer, mechanic);
    if (!again) it._before = await it._rows();
    return it;
  }

  Future<Map<String, Object>> _rows() async => {
    for (final p in await (_db.select(
      _db.products,
    )..where((t) => t.id.isIn(_products))).get())
      p.id: p,
    for (final c in await (_db.select(
      _db.customers,
    )..where((t) => t.id.equalsNullable(_customer))).get())
      c.id: c,
    for (final m in await (_db.select(
      _db.mechanics,
    )..where((t) => t.id.equalsNullable(_mechanic))).get())
      m.id: m,
  };

  /// Whether the reply's figure for the row [id] is to be taken. Call it in the
  /// transaction that writes it.
  Future<bool> isNewest(String id) async =>
      _before != null && _before![id] == (await _rows())[id];

  /// [reply] of a sale or refund without the figures that may not be the newest.
  /// Call it in the transaction that writes them.
  Future<Map<String, dynamic>> newestOf(Map<String, dynamic> reply) async {
    final now = await _rows();
    bool taken(Object? id) => _before != null && _before![id] == now[id];
    return {
      ...reply,
      'products': [
        for (final p in reply['products'] as List? ?? const [])
          if (taken((p as Map)['id'])) p,
      ],
      if (!taken(_customer)) 'customerAfter': null,
      if (!taken(_mechanic)) ...{
        'mechanicAfter': null,
        'mechanicCreditBalanceAfter': null,
      },
    };
  }
}
