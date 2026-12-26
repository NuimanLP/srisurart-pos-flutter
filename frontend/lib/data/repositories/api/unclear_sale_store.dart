// The one sale this device has sent and got no answer to (API build).
//
// One JSON value in AppMeta, so it survives a refresh and every tab sees it. It
// is written BEFORE the request goes out and removed in the same transaction
// that writes the bill into the cache: whenever the page dies in between, the
// next one still knows that a bill may exist, and under which id.
//
// A tenant switch deletes it with the rest of AppMeta, and is refused while
// [UnclearSaleEntry.unclear] (`TenantCacheGuard.hasLocalWork`).

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/errors/pos_exception.dart';
import '../../db/database.dart';

class UnclearSaleEntry {
  const UnclearSaleEntry({
    required this.id,
    required this.key,
    required this.body,
    this.cart,
    this.unclear = true,
  });

  /// The bill id and `Idempotency-Key` it was sent under.
  final String id;
  final String key;

  /// The request body, exactly as sent.
  final Map<String, dynamic> body;

  /// The cart as a parked bill's payload, to give it back to the cashier.
  final Map<String, dynamic>? cart;

  /// False: the server said that it has no such bill. The entry stays all the
  /// same, because a request that is still on its way can arrive after that
  /// answer: the next sale goes out under this SAME id and key, whatever is on
  /// it, so the server can record only one of the two. (Offline only for the
  /// same goods: see `ApiSalesRepository._claim`.)
  final bool unclear;

  UnclearSaleEntry released() => UnclearSaleEntry(
    id: id,
    key: key,
    body: body,
    cart: cart,
    unclear: false,
  );
}

class UnclearSaleStore {
  UnclearSaleStore(this.db);

  final AppDatabase db;

  static const appMetaKey = 'unclear_sale';

  /// The entry, or null. Throws on an unreadable one.
  Future<UnclearSaleEntry?> read() async {
    final value = await _value().getSingleOrNull();
    if (value == null) return null;
    final entry = _decode(value.value);
    if (entry != null) return entry;
    throw const PosException(
      'UNCLEAR_SALE_UNREADABLE',
      // agent ร่าง — owner approval
      'มีบิลก่อนหน้านี้ที่ยังไม่รู้ว่าบันทึกแล้วหรือยัง แต่อ่านข้อมูลบิลนั้นไม่ได้ '
          'กรุณาแจ้งเจ้าของร้านให้ตรวจบิลล่าสุดก่อนขายของชุดเดิมซ้ำ',
    );
  }

  /// [read] for a caller that shows its error: an unreadable entry is removed,
  /// so the cashier is told once, and the till neither forgets it silently nor
  /// stays locked by it.
  Future<UnclearSaleEntry?> readOrDrop() async {
    try {
      return await read();
    } on PosException {
      await remove();
      rethrow;
    }
  }

  /// An unreadable entry counts: it was one.
  Future<bool> isUnclear() async {
    final value = await _value().getSingleOrNull();
    return value != null && (_decode(value.value)?.unclear ?? true);
  }

  Stream<UnclearSaleEntry?> watch() => _value().watchSingleOrNull().map(
    (row) => row == null ? null : _decode(row.value),
  );

  Future<void> write(UnclearSaleEntry e) => db
      .into(db.appMeta)
      .insertOnConflictUpdate(
        AppMetaCompanion.insert(
          key: appMetaKey,
          value: jsonEncode({
            'id': e.id,
            'key': e.key,
            'body': e.body,
            'cart': e.cart,
            'unclear': e.unclear,
          }),
        ),
      );

  Future<void> remove() =>
      (db.delete(db.appMeta)..where((t) => t.key.equals(appMetaKey))).go();

  /// Replaces the entry (null: removes it), but only while it is still the one
  /// for bill [id]: another tab may have settled that and gone on.
  Future<void> settle(String id, UnclearSaleEntry? next) =>
      db.transaction(() async {
        if ((await read())?.id != id) return;
        next == null ? await remove() : await write(next);
      });

  /// Marks [e] unclear again, unless the entry is another bill's by now: an
  /// entry gives way only when its bill was settled, so [e] then is, too.
  Future<void> reopen(UnclearSaleEntry e) => db.transaction(() async {
    final now = await read();
    if (now == null || now.id == e.id) await write(e);
  });

  SimpleSelectStatement<$AppMetaTable, AppMetaRow> _value() =>
      db.select(db.appMeta)..where((t) => t.key.equals(appMetaKey));

  static UnclearSaleEntry? _decode(String value) {
    try {
      final json = jsonDecode(value) as Map<String, dynamic>;
      return UnclearSaleEntry(
        id: json['id'] as String,
        key: json['key'] as String,
        body: json['body'] as Map<String, dynamic>,
        cart: json['cart'] as Map<String, dynamic>?,
        unclear: json['unclear'] as bool,
      );
    } catch (_) {
      return null;
    }
  }
}
