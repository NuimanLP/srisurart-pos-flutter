// planReturn — the arithmetic of a credit note, with no database access.
//
// Extracted from `ReturnsRepository.createReturn` (#452) so the Drift build and
// the API build's OFFLINE credit note (`ApiReturnsRepository`, queued as
// `return.create`) apply the same rules without the API repository ever calling
// the Drift transactional service (`api_repository_contract_test.dart`). Each
// caller reads the rows, calls this, and writes the result inside its own local
// transaction.
//
// Rules (db.js createReturn, lines 272-385):
//  • Over-refund guard per line (qty ≤ sold − already refunded), else throw
//    'คืนเกินจำนวนที่ขาย:\n' + lines.
//  • Discount in proportion, counted over all credit notes of the bill together
//    ([refundMoney]). Departs from db.js, which rounded each note on its own: a
//    bill given back piece by piece then added up to 1-3 satang more or less.
//  • Customer spend/points reversed in proportion, both clamped at 0. Points and
//    mechanic stats are counted over all credit notes together, like the
//    discount ([thisNotesShare]).
//  • Mechanic stats reversed in proportion; creditBalance reduced ONLY for
//    'หักจากเครดิต'.
//  • The parent bill is voided once every unit on it has come back.

import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/utils/money.dart';
import '../../domain/models/aggregates.dart';
import '../db/database.dart';

/// A mechanic's four running totals, as a credit note leaves them.
typedef MechanicTotals = ({
  double totalSales,
  double totalDiscount,
  double totalMarkup,
  double creditBalance,
});

/// Qty per productId already refunded on [saleId], across every local credit
/// note (db.js getRefundedQty) — the `refundedSoFar` [planReturn] takes. A
/// plain read, safe inside or outside the caller's transaction.
Future<Map<String, int>> refundedQtyOf(AppDatabase db, String saleId) async {
  final rows =
      await (db.select(db.returnItems).join([
        innerJoin(db.returns, db.returns.id.equalsExp(db.returnItems.returnId)),
      ])..where(db.returns.saleId.equals(saleId))).get();
  final result = <String, int>{};
  for (final row in rows) {
    final item = row.readTable(db.returnItems);
    result[item.productId] = (result[item.productId] ?? 0) + item.qty;
  }
  return result;
}

/// The credit notes already made on [saleId] — the `earlier` that [planReturn]
/// and [refundMoney] take.
Future<List<ReturnRow>> earlierNotesOf(AppDatabase db, String saleId) =>
    (db.select(db.returns)..where((t) => t.saleId.equals(saleId))).get();

/// What a refund of [items] comes to: the discount of everything given back so
/// far, less what the [earlier] notes have taken off already. Whole satang, the
/// arithmetic of `refundAmounts` in `server/src/returns/returns.service.ts`.
({double subtotal, double discount, double total}) refundMoney({
  required SaleRow sale,
  required Iterable<ReturnLineInput> items,
  required Iterable<ReturnRow> earlier,
}) {
  final subtotal = items.fold<int>(0, (s, i) => s + toSatang(i.price) * i.qty);
  final before = earlier.fold<int>(0, (s, r) => s + toSatang(r.refundSubtotal));
  final taken = earlier.fold<int>(0, (s, r) => s + toSatang(r.refundDiscount));
  final sold = toSatang(sale.subtotal);
  final soFar = sold > 0
      ? ((before + subtotal) * toSatang(sale.discount) / sold).round()
      : 0;
  final discount = math.max(0, math.min(subtotal, soFar - taken));
  return (
    subtotal: subtotal / 100,
    discount: discount / 100,
    total: (subtotal - discount) / 100,
  );
}

/// This credit note's share of something the bill gave once ([whole]: its
/// points, the mechanic's discount in satang): the share of everything given
/// back so far, less the share of the [earlier] notes, so a bill given back
/// piece by piece leaves nothing behind. Same arithmetic as `thisNotesShare` in
/// `server/src/returns/returns.service.ts`.
int thisNotesShare(
  int whole, {
  required SaleRow sale,
  required double refundTotal,
  required Iterable<ReturnRow> earlier,
  required int Function(double) round,
}) {
  final total = toSatang(sale.total);
  if (total <= 0) return 0;
  // As the server reads them: subtotal − discount, not the stored total.
  final before = earlier.fold<int>(
    0,
    (s, r) => s + toSatang(r.refundSubtotal) - toSatang(r.refundDiscount),
  );
  int upTo(int satang) => round(whole * math.min(satang, total) / total);
  return upTo(before + toSatang(refundTotal)) - upTo(before);
}

class ReturnPlan {
  const ReturnPlan({
    required this.refundSubtotal,
    required this.refundDiscount,
    required this.refundTotal,
    required this.customerAfter,
    required this.mechanicAfter,
    required this.voidsSale,
  });

  final double refundSubtotal;
  final double refundDiscount;
  final double refundTotal;

  /// The customer's spend and points after the reversal — null when no
  /// customer row was given.
  final ({double totalSpend, int points})? customerAfter;

  /// The mechanic's four running totals after the reversal — null when no
  /// mechanic row was given.
  final MechanicTotals? mechanicAfter;

  /// This credit note brings the last unit of the bill back.
  final bool voidsSale;
}

/// Throws `Exception('คืนเกินจำนวนที่ขาย:\n…')` when a line asks for more than is
/// left to refund. [refundedSoFar] is qty per productId across the bill's
/// earlier credit notes, which are [earlier].
ReturnPlan planReturn({
  required SaleRow sale,
  required List<SaleItemRow> soldItems,
  required Map<String, int> refundedSoFar,
  required List<ReturnRow> earlier,
  required ReturnInput input,
  CustomerRow? customer,
  MechanicRow? mechanic,
}) {
  final overs = <String>[];
  for (final i in input.items) {
    final sold = soldItems
        .where((x) => x.productId == i.productId)
        .fold<int?>(null, (acc, x) => (acc ?? 0) + x.qty);
    final remaining = (sold ?? 0) - (refundedSoFar[i.productId] ?? 0);
    if (sold == null) {
      overs.add('${i.name}: ไม่อยู่ในบิลนี้');
    } else if (i.qty > remaining) {
      overs.add('${i.name}: คืนได้อีก $remaining แต่ขอคืน ${i.qty}');
    }
  }
  if (overs.isNotEmpty) {
    throw Exception('คืนเกินจำนวนที่ขาย:\n${overs.join('\n')}');
  }

  final (
    subtotal: refundSubtotal,
    discount: refundDiscount,
    total: refundTotal,
  ) = refundMoney(sale: sale, items: input.items, earlier: earlier);
  int share(int whole, int Function(double) round) => thisNotesShare(
    whole,
    sale: sale,
    refundTotal: refundTotal,
    earlier: earlier,
    round: round,
  );

  ({double totalSpend, int points})? customerAfter;
  if (customer != null) {
    final basePoints = sale.pointsGranted > 0
        ? sale.pointsGranted
        : (sale.total / 10).floor();
    final pointsToReverse = share(basePoints, (v) => v.floor());
    customerAfter = (
      totalSpend: math.max(0.0, customer.totalSpend - refundTotal),
      points: math.max(0, customer.points - pointsToReverse),
    );
  }

  MechanicTotals? mechanicAfter;
  if (mechanic != null) {
    final origDelta = sale.mechanicDelta ?? 0;
    final part = share(toSatang(origDelta.abs()), (v) => v.round()) / 100;
    final reverseCredit = origDelta < 0 ? part : 0.0;
    final reverseMarkup = origDelta > 0 ? part : 0.0;
    final reduceBalance = input.refundMethod == 'หักจากเครดิต'
        ? refundTotal
        : 0.0;
    // db.js used (totalDiscount || totalCredit) for the discount base.
    final discountBase = mechanic.totalDiscount != 0
        ? mechanic.totalDiscount
        : mechanic.totalCredit;
    mechanicAfter = (
      totalSales: math.max(0.0, mechanic.totalSales - refundTotal),
      totalDiscount: math.max(0.0, discountBase - reverseCredit),
      totalMarkup: math.max(0.0, mechanic.totalMarkup - reverseMarkup),
      creditBalance: math.max(0.0, mechanic.creditBalance - reduceBalance),
    );
  }

  final refundedBefore = refundedSoFar.values.fold<int>(0, (s, q) => s + q);
  final refundedNow = input.items.fold<int>(0, (s, i) => s + i.qty);
  final soldQty = soldItems.fold<int>(0, (s, i) => s + i.qty);

  return ReturnPlan(
    refundSubtotal: refundSubtotal,
    refundDiscount: refundDiscount,
    refundTotal: refundTotal,
    customerAfter: customerAfter,
    mechanicAfter: mechanicAfter,
    voidsSale: refundedBefore + refundedNow >= soldQty,
  );
}
