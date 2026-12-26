// The sales this device has sent and got no answer to (API build).
//
// One row in AppMeta for each, so they survive a refresh and every tab sees
// them. A row is written BEFORE the request goes out and removed in the same
// transaction that writes the bill into the cache: whenever the page dies in
// between, the next one still knows that a bill may exist, and under which id.
//
// 🔴 One id is one body, for ever. An entry is never handed to another cart: it
// ends when its bill is recorded or surely not, and the next bill has a new id.
// Its key is not forgotten before that either: only under it can the server say
// which of the two it was (`POST /sales/:id/settle`).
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
    this.cart,
    this.again = false,
  });

  /// The bill id and `Idempotency-Key` it was sent under.
  final String id;
  final String key;

  /// The request body, exactly as sent; null when what is stored is damaged.
  final Map<String, dynamic>? body;

  /// The cart as a parked bill's payload, to give it back to the cashier.
  final Map<String, dynamic>? cart;

  /// It was sent more than once: a refusal of one says nothing of the others.
  final bool again;
}

class UnclearSaleStore {
  UnclearSaleStore(this.db);

  final AppDatabase db;

  /// The AppMeta key is this and the bill's id.
  static const keyPrefix = 'unclear_sale:';

  /// Every entry, the oldest first. Throws when the key of one cannot be read.
  Future<List<UnclearSaleEntry>> readAll() async => [
    for (final row in await _rows().get()) _decode(row) ?? (throw _unreadable),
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
    return _decode(row) ?? (throw _unreadable);
  }

  /// [readAll] for a caller that shows its error: an unreadable entry is removed,
  /// so the cashier is told once, and the till neither forgets it silently nor
  /// stays locked by it.
  Future<List<UnclearSaleEntry>> readAllOrDrop() async {
    try {
      return await readAll();
    } on PosException {
      for (final row in await _rows().get()) {
        if (_decode(row) == null) await _delete(row.key);
      }
      rethrow;
    }
  }

  /// The bills they are for, readable or not.
  Future<Set<String>> ids() async => {
    for (final row in await _rows().get()) row.key.substring(keyPrefix.length),
  };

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
            'key': e.key,
            'body': e.body,
            'cart': e.cart,
            'again': e.again,
            // Only for a page of the release before (#870) that is still open: it
            // drops an entry without them, and would sell the goods again. `send`
            // is new for every sending, or it could end one that it never saw.
            // To be removed one release after this one.
            'id': e.id,
            'send': newUuid(),
            'gone': false,
          }),
        ),
      );

  /// The entry of bill [id], marked as sent [UnclearSaleEntry.again]; null, with
  /// nothing written, when it has ended.
  Future<UnclearSaleEntry?> sendAgain(String id) => db.transaction(() async {
    final e = await read(id);
    if (e == null) return null;
    final again = UnclearSaleEntry(
      id: id,
      key: e.key,
      body: e.body,
      cart: e.cart,
      again: true,
    );
    await write(again);
    return again;
  });

  /// Removes the entry of bill [id]. False when it was not there: another tab
  /// has ended it, and acted on that.
  Future<bool> end(String id) async => await _delete('$keyPrefix$id') > 0;

  /// [end] of a bill whose request was refused: only when it was the only one.
  Future<bool> endRefused(String id) => db.transaction(
    () async => (await read(id))?.again == false && await end(id),
  );

  Future<int> _delete(String key) =>
      (db.delete(db.appMeta)..where((t) => t.key.equals(key))).go();

  /// By id, which is by time: they are UUIDv7.
  SimpleSelectStatement<$AppMetaTable, AppMetaRow> _rows() =>
      db.select(db.appMeta)
        ..where((t) => t.key.like('$keyPrefix%'))
        ..orderBy([(t) => OrderingTerm(expression: t.key)]);

  /// Null without its key: nothing can be found out about that bill.
  static UnclearSaleEntry? _decode(AppMetaRow row) {
    Map<String, dynamic>? map(Object? v) => v is Map<String, dynamic> ? v : null;
    try {
      final json = jsonDecode(row.value) as Map<String, dynamic>;
      return UnclearSaleEntry(
        id: row.key.substring(keyPrefix.length),
        key: json['key'] as String,
        body: map(json['body']),
        cart: map(json['cart']),
        // Missing: written by that page, which may have sent it again.
        again: json['again'] != false,
      );
    } catch (_) {
      return null;
    }
  }
}
