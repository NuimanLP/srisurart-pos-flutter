// Which of two figures of the server's is the newer one: the stock and running
// totals in the reply to a write, or those that are here already.
//
// 🔴 The reply does not say. It may be the one the server stored for the first
// press, or be overtaken by a pull that has read a later change; and a pull never
// asks for that row again. `updatedAt` cannot decide: the server's is the time a
// transaction began, not the order they ended in, and Drift keeps whole seconds.
//
// So the pull decides, whose cursor is the server's own. A figure of a reply is
// taken only when nothing was written to that row since the request was sent for
// the first time: then it is newer than what is here, a stored reply too.
// Otherwise it is left out ([withheld]), and the caller pulls: what this write did
// to the row is either in it by now or has a later `updatedAt` than the cursor.
// 🔴 At once: a clerk who sees the old figure under "saved" does it again.

import 'package:drift/drift.dart';

import '../../db/database.dart';
import '../../sync/outbox_ledger_refs.dart' show earlierStamp;

class ReplyFigures {
  ReplyFigures._(this._db, this._products, this._customer, this._mechanic);

  final AppDatabase _db;
  final Set<String> _products;
  final String? _customer, _mechanic;

  /// The rows before the request, by id. Null when that is not known.
  Map<String, Object>? _before;

  /// How far each pull had come before the request.
  Map<String, String?> _cursors = const {};

  /// A figure of the reply was left out: what is here may be older than the write.
  bool get withheld => _withheld;
  bool _withheld = false;

  /// Call it before the request is sent for the first time, and keep it for the
  /// next times. [again]: it was sent before, and what was here then is not known.
  static Future<ReplyFigures> before(
    AppDatabase db, {
    Iterable<String> products = const [],
    String? customer,
    String? mechanic,
    bool again = false,
  }) async {
    final it = ReplyFigures._(db, products.toSet(), customer, mechanic);
    if (!again) {
      it._before = await it._rows();
      it._cursors = await _cursorsOf(db);
    }
    return it;
  }

  static Future<Map<String, String?>> _cursorsOf(AppDatabase db) async => {
    for (final c in await db.select(db.syncCursors).get()) c.entity: c.cursor,
  };

  /// The request was sent, and is now queued as an offline write: the rows here
  /// may count it already (a pull was faster than the lost answer), and then
  /// count it twice. The pulls read them again from before the request, once no
  /// queued op holds them any more. Call it in the transaction that queues it.
  Future<void> readAgain() async {
    for (final id in _products) {
      // Older than the server's: see the guard in `ApiProductsRepository`.
      final was = _before?[id];
      await (_db.update(_db.products)..where((t) => t.id.equals(id))).write(
        ProductsCompanion(
          updatedAt: Value(was is ProductRow ? was.updatedAt : DateTime.utc(1970)),
        ),
      );
    }
    final now = await _cursorsOf(_db);
    for (final list in const ['products', 'customers', 'mechanics']) {
      final was = _before == null ? null : _cursors[list];
      await (_db.update(
        _db.syncCursors,
      )..where((t) => t.entity.equals(list))).write(
        SyncCursorsCompanion(
          cursor: Value(
            was == null || now[list] == null ? null : earlierStamp(now[list], was),
          ),
        ),
      );
    }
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
  Future<bool> isNewest(String id) async => _taken(id, await _rows());

  bool _taken(String? id, Map<String, Object> now) {
    final taken = _before != null && _before![id] == now[id];
    if (!taken) _withheld = true;
    return taken;
  }

  /// [reply] of a sale or refund without the figures that may not be the newest.
  /// Call it in the transaction that writes them.
  Future<Map<String, dynamic>> newestOf(Map<String, dynamic> reply) async {
    final now = await _rows();
    return {
      ...reply,
      'products': [
        for (final p in reply['products'] as List? ?? const [])
          if (_taken((p as Map)['id'] as String?, now)) p,
      ],
      if (!_taken(_customer, now)) 'customerAfter': null,
      if (!_taken(_mechanic, now)) ...{
        'mechanicAfter': null,
        'mechanicCreditBalanceAfter': null,
      },
    };
  }
}
