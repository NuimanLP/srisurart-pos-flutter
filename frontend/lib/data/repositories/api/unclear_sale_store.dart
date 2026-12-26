// The sales this device has sent and got no answer to (API build).
//
// One row in AppMeta for each, so they survive a refresh and every tab sees
// them. A row is written BEFORE the request goes out and removed in the same
// transaction that writes the bill into the cache: whenever the page dies in
// between, the next one still knows that a bill may exist, and under which id.
//
// 🔴 One id is one body, for ever. An entry is never handed to another cart: it
// ends when its bill is recorded or surely not, and the next bill has a new id.
//
// A tenant switch deletes them with the rest of AppMeta, and is refused while
// there is one (`TenantCacheGuard.hasLocalWork`).

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/errors/pos_exception.dart';
import '../../../core/utils/ids.dart';
import '../../db/database.dart';

class UnclearSaleEntry {
  const UnclearSaleEntry({
    required this.id,
    required this.key,
    required this.body,
    required this.send,
    this.cart,
    this.since,
    this.gone = false,
  });

  /// The bill id and `Idempotency-Key` it was sent under.
  final String id;
  final String key;

  /// The request body, exactly as sent.
  final Map<String, dynamic> body;

  /// The cart as a parked bill's payload, to give it back to the cashier.
  final Map<String, dynamic>? cart;

  /// A new one for every time it is sent: [since] and [gone] are about this one.
  final String send;

  /// A time at which it had been sent already, by the SERVER's clock (UTC). Null
  /// until the server has answered anything since. Never this device's clock:
  /// that one can be wrong, and be put right between two looks at it.
  final DateTime? since;

  /// The request can no longer be running (`ApiSalesRepository.notRunningAfter`),
  /// but the server does not say whether it recorded the bill.
  final bool gone;

  UnclearSaleEntry sentAgain() => UnclearSaleEntry(
    id: id,
    key: key,
    body: body,
    cart: cart,
    send: newUuid(),
  );

  UnclearSaleEntry seen({DateTime? since, bool gone = false}) =>
      UnclearSaleEntry(
        id: id,
        key: key,
        body: body,
        cart: cart,
        send: send,
        since: since ?? this.since,
        gone: gone,
      );
}

class UnclearSaleStore {
  UnclearSaleStore(this.db);

  final AppDatabase db;

  /// The AppMeta key is this and the bill's id.
  static const keyPrefix = 'unclear_sale:';

  /// Every entry, the oldest first. Throws when one cannot be read.
  Future<List<UnclearSaleEntry>> readAll() async => [
    for (final row in await _rows().get()) _decode(row.value) ?? (throw _unreadable),
  ];

  static const _unreadable = PosException(
    'UNCLEAR_SALE_UNREADABLE',
    // agent ร่าง — owner approval
    'มีบิลก่อนหน้านี้ที่ยังไม่รู้ว่าบันทึกแล้วหรือยัง แต่อ่านข้อมูลบิลนั้นไม่ได้ '
        'กรุณาแจ้งเจ้าของร้านให้ตรวจบิลล่าสุดก่อนขายของชุดเดิมซ้ำ',
  );

  /// The entry of bill [id], or null; the others do not matter to it.
  Future<UnclearSaleEntry?> read(String id) async {
    final row = await (db.select(
      db.appMeta,
    )..where((t) => t.key.equals('$keyPrefix$id'))).getSingleOrNull();
    if (row == null) return null;
    return _decode(row.value) ?? (throw _unreadable);
  }

  /// [readAll] for a caller that shows its error: an unreadable entry is removed,
  /// so the cashier is told once, and the till neither forgets it silently nor
  /// stays locked by it.
  Future<List<UnclearSaleEntry>> readAllOrDrop() async {
    try {
      return await readAll();
    } on PosException {
      for (final row in await _rows().get()) {
        if (_decode(row.value) == null) await _delete(row.key);
      }
      rethrow;
    }
  }

  /// Whether there is one, readable or not.
  Future<bool> exists() async => (await _rows().get()).isNotEmpty;

  /// The entries now and after every write; none while one cannot be read. Not a
  /// Drift `watch()`, for the reason in `ShiftsRepository.watchShiftOpen`.
  Stream<List<UnclearSaleEntry>> watch() => Stream.multi((out) {
    Future<void> emit() async {
      var entries = const <UnclearSaleEntry>[];
      try {
        entries = await readAll();
      } catch (_) {
        // Told by whoever asks for them: [readAllOrDrop].
      }
      if (!out.isClosed) out.add(entries);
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
          key: '$keyPrefix${e.id}',
          value: jsonEncode({
            'id': e.id,
            'key': e.key,
            'body': e.body,
            'cart': e.cart,
            'send': e.send,
            'since': e.since?.toUtc().toIso8601String(),
            'gone': e.gone,
          }),
        ),
      );

  /// Removes the entry of bill [id], or puts [next] in its place. With [send],
  /// only while it was not sent again since; another tab may have done that, or
  /// have ended it. False: nothing was changed.
  Future<bool> settle(String id, {String? send, UnclearSaleEntry? next}) =>
      db.transaction(() async {
        final e = await read(id);
        if (e == null || (send != null && e.send != send)) return false;
        await (next != null ? write(next) : _delete('$keyPrefix$id'));
        return true;
      });

  Future<void> _delete(String key) =>
      (db.delete(db.appMeta)..where((t) => t.key.equals(key))).go();

  /// By id, which is by time: they are UUIDv7.
  SimpleSelectStatement<$AppMetaTable, AppMetaRow> _rows() =>
      db.select(db.appMeta)
        ..where((t) => t.key.like('$keyPrefix%'))
        ..orderBy([(t) => OrderingTerm(expression: t.key)]);

  static UnclearSaleEntry? _decode(String value) {
    try {
      final json = jsonDecode(value) as Map<String, dynamic>;
      final since = json['since'] as String?;
      return UnclearSaleEntry(
        id: json['id'] as String,
        key: json['key'] as String,
        body: json['body'] as Map<String, dynamic>,
        cart: json['cart'] as Map<String, dynamic>?,
        send: json['send'] as String,
        since: since == null ? null : DateTime.parse(since),
        gone: json['gone'] as bool,
      );
    } catch (_) {
      return null;
    }
  }
}
