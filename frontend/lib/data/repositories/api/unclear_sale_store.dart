// The one sale this device has sent and got no answer to (API build).
//
// One JSON value in AppMeta, so it survives a refresh and every tab sees it. It
// is written BEFORE the request goes out and removed in the same transaction
// that writes the bill into the cache: whenever the page dies in between, the
// next one still knows that a bill may exist, and under which id.
//
// 🔴 One id is one body, for ever. An entry is never handed to another cart: it
// ends when its bill is recorded or surely not, and the next bill has a new id.
//
// A tenant switch deletes it with the rest of AppMeta, and is refused while
// there is one (`TenantCacheGuard.hasLocalWork`).

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/errors/pos_exception.dart';
import '../../db/database.dart';

class UnclearSaleEntry {
  const UnclearSaleEntry({
    required this.id,
    required this.key,
    required this.body,
    required this.sentAt,
    this.cart,
  });

  /// The bill id and `Idempotency-Key` it was sent under.
  final String id;
  final String key;

  /// The request body, exactly as sent.
  final Map<String, dynamic> body;

  /// When it was last sent.
  final DateTime sentAt;

  /// The cart as a parked bill's payload, to give it back to the cashier.
  final Map<String, dynamic>? cart;

  UnclearSaleEntry sentAgain(DateTime at) =>
      UnclearSaleEntry(id: id, key: key, body: body, sentAt: at, cart: cart);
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
      await (db.delete(
        db.appMeta,
      )..where((t) => t.key.equals(appMetaKey))).go();
      rethrow;
    }
  }

  /// Whether there is one, readable or not.
  Future<bool> exists() async => await _value().getSingleOrNull() != null;

  /// The entry now and after every write; null too while it cannot be read. Not
  /// a Drift `watch()`, for the reason in `ShiftsRepository.watchShiftOpen`.
  Stream<UnclearSaleEntry?> watch() => Stream.multi((out) {
    Future<void> emit() async {
      UnclearSaleEntry? entry;
      try {
        entry = await read();
      } catch (_) {
        // Told by whoever asks for it: [readOrDrop].
      }
      if (!out.isClosed) out.add(entry);
    }

    final sub = db
        .tableUpdates(TableUpdateQuery.onTable(db.appMeta))
        .listen((_) => emit());
    out.onCancel = sub.cancel;
    emit();
  });

  Future<void> write(UnclearSaleEntry e) => db
      .into(db.appMeta)
      .insertOnConflictUpdate(
        AppMetaCompanion.insert(
          key: appMetaKey,
          value: jsonEncode({
            'id': e.id,
            'key': e.key,
            'body': e.body,
            'sentAt': e.sentAt.toIso8601String(),
            'cart': e.cart,
          }),
        ),
      );

  /// Removes the entry, or puts [next] in its place, but only while it is still the one for bill [id] — and,
  /// with [sentAt], was not sent again since: another tab may have done either.
  /// False: it was left.
  Future<bool> settle(String id, {DateTime? sentAt, UnclearSaleEntry? next}) =>
      db.transaction(() async {
        final e = await read();
        if (e?.id != id || (sentAt != null && e!.sentAt != sentAt)) {
          return false;
        }
        if (next != null) {
          await write(next);
        } else {
          await (db.delete(
            db.appMeta,
          )..where((t) => t.key.equals(appMetaKey))).go();
        }
        return true;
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
        sentAt: DateTime.parse(json['sentAt'] as String),
        cart: json['cart'] as Map<String, dynamic>?,
      );
    } catch (_) {
      return null;
    }
  }
}
