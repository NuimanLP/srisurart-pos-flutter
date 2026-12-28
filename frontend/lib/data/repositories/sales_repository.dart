// SalesRepository — sales / checkout (sa_sales + sa_sale_items).
//
// Implementation owned by the **Sales service agent**. Ported from db.js
// saveSale / getSales / getRefundedQty (pos/db.js lines 191-270, 398-406).
//
// saveSale(SaleInput) — TRANSACTIONAL port of db.js saveSale:
//  • Pre-validate stock for every line; throw a Thai error if insufficient:
//      'สต็อกไม่พอ:\n' + lines.join('\n')
//    per-line: '<name>: ไม่พบในสต็อก' (missing) or
//              '<p.name>: สต็อก <stock> แต่ต้องการ <qty>' (short).
//  • pointsGranted = (total / 10).floor()  (money.dart pointsFor).
//  • receiptNo = docNo('RC'); id = newUuid(); date = now.
//  • Strict stock decrement — NEVER clamp at 0; underflow is a bug → throw.
//  • If customerId: totalSpend += total, points += pointsGranted.
//  • If mechanicId: totalSales += total; totalDiscount += (delta<0 ? -delta : 0);
//    totalMarkup += (delta>0 ? delta : 0); creditBalance += (method=='เครดิตช่าง' ? total : 0).
//  • Run the WHOLE thing in db.transaction(...) so any throw rolls everything back.
//  • Store pointsGranted ON the sale so refunds reverse the right count.
//  • If quoteId (#27, owner 2026-10-03): mark that quote converted in this same
//    transaction — only once the bill is actually saved, never before checkout.

import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/utils/ids.dart';
import '../../core/utils/money.dart';
import '../../domain/models/aggregates.dart';
import '../db/database.dart';
import '../db/product_stamp.dart';

class SalesRepository {
  final AppDatabase db;
  SalesRepository(this.db);

  /// Whether a sale attempt was sent and never got a verdict, so the next
  /// press replays it under the same id and key. The Drift build writes
  /// locally in one transaction and never parks one.
  bool get hasParkedAttempt => false;

  /// Whether this page sent the bill [id] and did not learn what became of it,
  /// also when somebody else has since.
  bool wasLeftUnclear(String id) => false;

  /// [hasParkedAttempt] as the device has it stored, whichever tab or page put
  /// it there; a read that fails counts as yes.
  Future<bool> hasUnclearSale() async => false;

  /// The bill of unknown result that [saveSale] would refuse these products
  /// ([selling]) for, or null. Without [selling]: any. The Drift build never has
  /// one: it writes locally, in one transaction.
  Future<UnclearSale?> unclearSale({Set<String>? selling}) async => null;

  /// All of them, for a notice on screen; also the one that is on its way.
  Stream<List<UnclearSale>> watchUnclearSales() => Stream.value(const []);

  /// Asks the server about [unclearSale] [id]. A recorded bill is then also in
  /// the cache. Throws while its fate is unknown, also when another tab ended it
  /// in a way that this one cannot see.
  Future<UnclearSaleResult> checkUnclearSale(String id) async =>
      (recorded: null, why: null);

  /// Sends [unclearSale] [id] once more, the same request under the same id and key,
  /// so the server records it once whether or not it already has it; offline it
  /// becomes an offline bill, likewise under its own id. Throws like [saveSale],
  /// and then the bill is as unclear as before: ask [checkUnclearSale].
  Future<UnclearSaleResult> resendUnclearSale(String id) async =>
      (recorded: null, why: null);

  /// True while [saveSale] would refuse every bill because no shift is open.
  /// The Drift build sells without a shift, so never here.
  Stream<bool> watchBlockedByNoShift() => Stream.value(false);

  /// Transactional. Returns the persisted SaleRow. Throws a Thai 'สต็อกไม่พอ…'
  /// error (and rolls back) on insufficient stock.
  Future<SaleRow> saveSale(SaleInput input) async {
    // ── 1. Pre-validate stock against current Products (db.js productsSnapshot) ──
    // Only the cart's own product ids are needed — avoids loading the whole
    // table on every checkout.
    final cartIds = input.items.map((i) => i.productId).toSet().toList();
    final products = await (db.select(
      db.products,
    )..where((t) => t.id.isIn(cartIds))).get();
    final byId = {for (final p in products) p.id: p};

    final insufficient = <String>[];
    for (final item in input.items) {
      final p = byId[item.productId];
      if (p == null) {
        insufficient.add('${item.name}: ไม่พบในสต็อก');
      } else if (p.stock < item.qty) {
        insufficient.add('${p.name}: สต็อก ${p.stock} แต่ต้องการ ${item.qty}');
      }
    }
    if (insufficient.isNotEmpty) {
      throw Exception('สต็อกไม่พอ:\n${insufficient.join('\n')}');
    }

    // ── 2. Inside a Drift transaction: any throw rolls everything back. ──
    return db.transaction(() async {
      final pointsGranted = pointsFor(input.total);
      final receiptNo = docNo('RC');
      final saleId = newUuid();
      final date = DateTime.now();

      // Strict stock decrement (no Math.max masking; pre-check guarantees enough).
      for (final item in input.items) {
        final p = byId[item.productId]!;
        final newStock = p.stock - item.qty;
        if (newStock < 0) {
          throw Exception('Stock underflow on ${p.partNo} — race condition?');
        }
        await (db.update(db.products)..where((t) => t.id.equals(p.id))).write(
          ProductsCompanion(stock: Value(newStock)).stamped,
        );
      }

      // Customer (if any): add total to totalSpend, pointsGranted to points.
      if (input.customerId != null) {
        final c = await (db.select(
          db.customers,
        )..where((t) => t.id.equals(input.customerId!))).getSingleOrNull();
        if (c != null) {
          await (db.update(
            db.customers,
          )..where((t) => t.id.equals(input.customerId!))).write(
            CustomersCompanion(
              totalSpend: Value(c.totalSpend + input.total),
              points: Value(c.points + pointsGranted),
              updatedAt: Value(DateTime.now()),
            ),
          );
        }
      }

      // Mechanic (if any).
      if (input.mechanicId != null) {
        final m = await (db.select(
          db.mechanics,
        )..where((t) => t.id.equals(input.mechanicId!))).getSingleOrNull();
        if (m != null) {
          final delta = input.mechanicDelta ?? 0;
          final isCredit = input.paymentMethod == 'เครดิตช่าง';
          await (db.update(
            db.mechanics,
          )..where((t) => t.id.equals(input.mechanicId!))).write(
            MechanicsCompanion(
              totalSales: Value(m.totalSales + input.total),
              totalDiscount: Value(m.totalDiscount + (delta < 0 ? -delta : 0)),
              totalMarkup: Value(m.totalMarkup + (delta > 0 ? delta : 0)),
              creditBalance: Value(
                m.creditBalance + (isCredit ? input.total : 0),
              ),
              updatedAt: Value(DateTime.now()),
            ),
          );
        }
      }

      // Insert the Sale header.
      final sale = SaleRow(
        id: saleId,
        receiptNo: receiptNo,
        subtotal: input.subtotal,
        discount: input.discount,
        total: input.total,
        paymentMethod: input.paymentMethod,
        customerId: input.customerId,
        customerName: input.customerName,
        mechanicId: input.mechanicId,
        mechanicName: input.mechanicName,
        mechanicDelta: input.mechanicDelta,
        pointsGranted: pointsGranted,
        date: date,
        voided: false,
        voidedAt: null,
        soldOffline: true,
        voidReason: null,
        paymentAccountId: input.effectivePaymentAccountId,
      );
      await db.into(db.sales).insert(sale);

      // The quote this cart was sold from ("→ ขาย"), converted with the bill so a
      // failed sale leaves it open. An already-converted quote is left as it is.
      if (input.quoteId != null) {
        await (db.update(db.quotes)..where(
              (t) =>
                  t.id.equals(input.quoteId!) &
                  t.status.equals('converted').not(),
            ))
            .write(
              QuotesCompanion(
                status: const Value('converted'),
                convertedAt: Value(date),
              ),
            );
      }

      // Insert the SaleItems.
      await db.batch((b) {
        for (final item in input.items) {
          b.insert(
            db.saleItems,
            SaleItemsCompanion.insert(
              saleId: saleId,
              productId: item.productId,
              partNo: Value(item.partNo),
              name: item.name,
              nameTH: Value(item.nameTH),
              qty: item.qty,
              price: item.price,
              // Snapshot the cost as it stands right now (ADR-0008). products.cost
              // is recomputed on every weighted-average PO receive, so without
              // this the profit on an old bill silently changes whenever new
              // stock is bought in.
              costAtSale: Value(byId[item.productId]!.cost),
            ),
          );
        }
      });

      return sale;
    });
  }

  /// Sales, newest first (with their items). With no bounds: all sales.
  /// [from] is inclusive, [to] exclusive (#417 — reports load one range, not
  /// the whole history).
  Future<List<SaleWithItems>> getSales({DateTime? from, DateTime? to}) async {
    final query = db.select(db.sales)
      ..orderBy([(t) => OrderingTerm.desc(t.date)]);
    if (from != null) query.where((t) => t.date.isBiggerOrEqualValue(from));
    if (to != null) query.where((t) => t.date.isSmallerThanValue(to));
    return _attachItems(await query.get());
  }

  /// The sales with these ids (with their items), in no particular order.
  /// Used by reports that net a credit note against the bill it came from
  /// when that bill falls outside the report's date range.
  Future<List<SaleWithItems>> getSalesByIds(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return const [];
    return _attachItems(
      await (db.select(db.sales)..where((t) => t.id.isIn(list))).get(),
    );
  }

  /// How many bills each customer has, voided ones included (as counted from
  /// [getSales]); a customer without a bill is absent.
  Future<Map<String, int>> countBillsByCustomer() async {
    final customerId = db.sales.customerId;
    final bills = db.sales.id.count();
    final query = db.selectOnly(db.sales)
      ..addColumns([customerId, bills])
      ..where(customerId.isNotNull())
      ..groupBy([customerId]);
    return {
      for (final r in await query.get()) r.read(customerId)!: r.read(bills)!,
    };
  }

  /// [mechanicId]'s `เครดิตช่าง` bills, headers only (no items, no order) —
  /// the input of the mechanic credit statement
  /// (`domain/reports/credit_statement.dart`), so one press does not load
  /// every bill of every mechanic.
  Future<List<SaleRow>> getMechanicCreditSales(String mechanicId) {
    final query = db.select(db.sales)
      ..where((t) => t.mechanicId.equals(mechanicId))
      ..where((t) => t.paymentMethod.equals('เครดิตช่าง'));
    return query.get();
  }

  Stream<List<SaleWithItems>> watchSales() {
    final query = db.select(db.sales)
      ..orderBy([(t) => OrderingTerm.desc(t.date)]);
    return query.watch().asyncMap(_attachItems);
  }

  /// Map of productId → already-refunded qty for a sale (db.js getRefundedQty).
  /// Sums ReturnItems across every Return whose saleId matches.
  Future<Map<String, int>> getRefundedQty(String saleId) async {
    final returns = await (db.select(
      db.returns,
    )..where((t) => t.saleId.equals(saleId))).get();
    final result = <String, int>{};
    if (returns.isEmpty) return result;
    final returnIds = returns.map((r) => r.id).toList();
    final items = await (db.select(
      db.returnItems,
    )..where((t) => t.returnId.isIn(returnIds))).get();
    for (final i in items) {
      result[i.productId] = (result[i.productId] ?? 0) + i.qty;
    }
    return result;
  }

  /// Loads SaleItems for each sale, preserving the given sale order.
  Future<List<SaleWithItems>> _attachItems(List<SaleRow> sales) async {
    if (sales.isEmpty) return const [];
    final bySale = <String, List<SaleItemRow>>{};
    // SQLite takes 32766 values in one statement: about two years of bills.
    for (var i = 0; i < sales.length; i += 5000) {
      final ids = sales.skip(i).take(5000).map((s) => s.id);
      final items = await (db.select(
        db.saleItems,
      )..where((t) => t.saleId.isIn(ids))).get();
      for (final it in items) {
        (bySale[it.saleId] ??= []).add(it);
      }
    }
    return [for (final s in sales) SaleWithItems(s, bySale[s.id] ?? const [])];
  }

  /// Voids a sale offline. Atomically marks sale as voided, restores stock,
  /// and reverses customer and mechanic ledgers.
  Future<SaleRow> voidSaleOffline(String saleId, String reason) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw ArgumentError('กรุณาระบุเหตุผลในการยกเลิกบิล');
    }

    final sale = await (db.select(db.sales)..where((t) => t.id.equals(saleId)))
        .getSingleOrNull();
    if (sale == null) {
      throw Exception('Sale not found');
    }
    if (sale.voided) {
      throw Exception('Bill already voided');
    }

    final returns = await (db.select(db.returns)..where((t) => t.saleId.equals(saleId))).get();
    if (returns.isNotEmpty) {
      throw Exception('บิลนี้มีการคืนสินค้าแล้ว ไม่สามารถยกเลิกได้');
    }

    final items = await (db.select(db.saleItems)..where((t) => t.saleId.equals(saleId))).get();

    return db.transaction(() async {
      final now = DateTime.now();

      // 1. Mark sale voided
      await (db.update(db.sales)..where((t) => t.id.equals(saleId))).write(
        SalesCompanion(
          voided: const Value(true),
          voidedAt: Value(now),
          voidReason: Value(trimmedReason),
        ),
      );

      // 2. Restore stock
      for (final item in items) {
        final p = await (db.select(db.products)..where((t) => t.id.equals(item.productId))).getSingleOrNull();
        if (p != null) {
          await (db.update(db.products)..where((t) => t.id.equals(p.id))).write(
            ProductsCompanion(stock: Value(p.stock + item.qty)).stamped,
          );
        }
      }

      // 3. Reverse customer spend & points
      if (sale.customerId != null) {
        final c = await (db.select(db.customers)..where((t) => t.id.equals(sale.customerId!))).getSingleOrNull();
        if (c != null) {
          await (db.update(db.customers)..where((t) => t.id.equals(sale.customerId!))).write(
            CustomersCompanion(
              totalSpend: Value(math.max(0.0, c.totalSpend - sale.total)),
              points: Value(math.max(0, c.points - sale.pointsGranted)),
              updatedAt: Value(now),
            ),
          );
        }
      }

      // 4. Reverse mechanic stats
      if (sale.mechanicId != null) {
        final m = await (db.select(db.mechanics)..where((t) => t.id.equals(sale.mechanicId!))).getSingleOrNull();
        if (m != null) {
          final isCredit = sale.paymentMethod == 'เครดิตช่าง';
          final delta = sale.mechanicDelta ?? 0;
          final reverseDiscount = delta < 0 ? -delta : 0.0;
          final reverseMarkup = delta > 0 ? delta : 0.0;
          final discountBase = m.totalDiscount != 0 ? m.totalDiscount : m.totalCredit;
          await (db.update(db.mechanics)..where((t) => t.id.equals(sale.mechanicId!))).write(
            MechanicsCompanion(
              totalSales: Value(math.max(0.0, m.totalSales - sale.total)),
              totalDiscount: Value(math.max(0.0, discountBase - reverseDiscount)),
              totalMarkup: Value(math.max(0.0, m.totalMarkup - reverseMarkup)),
              creditBalance: Value(math.max(0.0, m.creditBalance - (isCredit ? sale.total : 0.0))),
              updatedAt: Value(now),
            ),
          );
        }
      }

      return (await (db.select(db.sales)..where((t) => t.id.equals(saleId))).getSingle());
    });
  }
}
