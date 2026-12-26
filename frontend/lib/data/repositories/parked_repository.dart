// ParkedRepository — parked / held bills (sa_parked).
//
// Implementation owned by the **Parked service agent**.
//
// db.js methods ported (parked bills are cart snapshots only, NEVER touch stock):
//  • getParked()          → all parked bills newest-first.
//  • parkSale(ParkedInput) → id newUuid(), parkedAt now. The cart blob is
//    serialized into ParkedSales.payload (JSON string). Returns the ParkedSaleRow.
//  • deleteParked(id)     → remove.
//
// db.js (lines 387-395):
//   getParked() { return this.get(DB_KEYS.parked) || []; }
//   parkSale(data) {
//     const all = this.getParked();
//     const newP = { ...data, id: _newId, prefix 'pk', parkedAt: new Date().toISOString() };
//     this.set(DB_KEYS.parked, [newP, ...all]);   // prepend → newest first
//     return newP;
//   }
//   deleteParked(id) { ...filter(p => p.id !== id) }
// (The Dart port mints the id with newUuid() instead — #616.)
//
// In Drift the cart blob (items + customer/mechanic/discount + extra) is stored
// as a JSON string in ParkedSales.payload, and the timestamp lives in the
// dedicated ParkedSales.parkedAt DateTime column. The JSON payload also carries
// a `parkedAt` ISO string to stay byte-parity with the legacy localStorage shape
// the CheckoutScreen consumes when it decodes the blob.
//
// NOTE: resume-time stock re-validation lives in the CheckoutScreen
// (validateItems), NOT here — this repo only stores/loads/deletes snapshots.

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/errors/pos_exception.dart';
import '../../core/utils/ids.dart';
import '../../domain/models/aggregates.dart';
import '../db/database.dart';

class ParkedRepository {
  final AppDatabase db;
  ParkedRepository(this.db);

  /// All parked bills, newest first.
  /// db.js prepends new entries to an array → newest-first by insertion order.
  /// We order by parkedAt desc, then by the implicit monotonic rowid desc as a
  /// deterministic tiebreaker (two parks in the same millisecond keep insertion
  /// order: the later insert — higher rowid — comes first).
  Future<List<ParkedSaleRow>> getParked() {
    return (db.select(db.parkedSales)..orderBy([
          (t) => OrderingTerm.desc(t.parkedAt),
          (t) => OrderingTerm.desc(t.rowId),
        ]))
        .get();
  }

  /// The cart blob, as the JS `{ ...data }` object: what [parkSale] stores and
  /// the CheckoutScreen decodes.
  static Map<String, dynamic> payloadOf(ParkedInput input) => {
    // Caller-supplied extra cart-state fields first; explicit fields below
    // win on key collision so the modeled shape is authoritative.
    ...input.extra,
    'items': input.items
        .map(
          (it) => <String, dynamic>{
            'productId': it.productId,
            'name': it.name,
            'qty': it.qty,
            'price': it.price,
            if (it.partNo != null) 'partNo': it.partNo,
            if (it.nameTH != null) 'nameTH': it.nameTH,
          },
        )
        .toList(),
    'customerId': input.customerId,
    'customerName': input.customerName,
    'mechanicId': input.mechanicId,
    'mechanicName': input.mechanicName,
    'discount': input.discount,
  };

  /// Park a cart snapshot. Assigns id via newUuid() and parkedAt = now.
  Future<ParkedSaleRow> parkSale(ParkedInput input) =>
      parkPayload(payloadOf(input));

  /// [parkSale] for a [payloadOf] that was kept.
  Future<ParkedSaleRow> parkPayload(Map<String, dynamic> payload) async {
    final id = newUuid();
    final parkedAt = DateTime.now();
    final row = ParkedSaleRow(
      id: id,
      parkedAt: parkedAt,
      payload: jsonEncode({
        ...payload,
        'id': id,
        'parkedAt': parkedAt.toIso8601String(),
      }),
    );
    await db.into(db.parkedSales).insert(row);
    return row;
  }

  /// Takes the parked bill [id] into the cart: out of the list, with [current]
  /// (the bill it replaces) in its place. Both or neither. [go] is asked last;
  /// false undoes everything and is the result.
  Future<bool> takeParked(
    String id, {
    ParkedInput? current,
    required bool Function() go,
  }) async {
    try {
      await db.transaction(() async {
        final taken = await (db.delete(
          db.parkedSales,
        )..where((t) => t.id.equals(id))).go();
        if (taken == 0) {
          // Recalled a second time it could be sold a second time.
          throw const PosException(
            'PARKED_BILL_GONE',
            // agent ร่าง — owner approval
            'บิลนี้ถูกเรียกคืนไปแล้วหรือถูกลบไปแล้ว',
          );
        }
        if (current != null) await parkSale(current);
        if (!go()) throw const _Undo();
      });
      return true;
    } on _Undo {
      return false;
    }
  }

  /// Remove a parked bill by id.
  /// db.js: filter(p => p.id !== id).
  Future<void> deleteParked(String id) async {
    await (db.delete(db.parkedSales)..where((t) => t.id.equals(id))).go();
  }
}

class _Undo implements Exception {
  const _Undo();
}
