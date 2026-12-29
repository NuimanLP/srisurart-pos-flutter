// Money rules for bills nobody thought of: random ones, always the same.
//   more:  flutter test test/money_property_test.dart --dart-define=SEEDS=50000
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:srisurart_pos/core/utils/money.dart';
import 'package:srisurart_pos/data/db/database.dart';
import 'package:srisurart_pos/data/repositories/purchase_orders_repository.dart';
import 'package:srisurart_pos/data/repositories/return_plan.dart';
import 'package:srisurart_pos/domain/models/aggregates.dart';

const _seeds = int.fromEnvironment('SEEDS', defaultValue: 3000);

/// What a customer and a mechanic had before the bill.
const _spend = 1234.56, _points = 50, _tab = 700.0, _sales = 9999.99;
const _given = 30.0;

CustomerRow _customer({double spend = 0, int points = 0}) => CustomerRow(
  id: 'c', code: 'c', name: 'c', nameTH: 'c', createdAt: '',
  points: _points + points, totalSpend: _spend + spend,
);

MechanicRow _mechanic({
  double sales = 0, double tab = 0, double discount = 0, double markup = 0,
}) => MechanicRow(
  id: 'm', code: 'm', name: 'm', createdAt: '', creditLimit: 0,
  creditBalance: _tab + tab, totalSales: _sales + sales,
  totalDiscount: _given + discount, totalMarkup: _given + markup,
  totalCredit: 0,
);

void main() {
  test('a bill given back in any pieces gives back exactly the bill', () {
    for (var seed = 1; seed <= _seeds; seed++) {
      final r = Random(seed);
      final lines = [
        for (var i = 0; i < 1 + r.nextInt(4); i++)
          SaleItemRow(
            rowId: i, saleId: 's', productId: 'p$i', name: 'p$i',
            qty: 1 + r.nextInt(6), price: (1 + r.nextInt(500000)) / 100,
          ),
      ];
      final subtotal = lines.fold(0, (s, l) => s + toSatang(l.price) * l.qty);
      final discount = r.nextBool() ? 0 : r.nextInt(subtotal);
      final total = subtotal - discount;
      final onCredit = r.nextBool();
      final delta = (r.nextInt(2001) - 1000) / 100;
      final sale = SaleRow(
        id: 's', receiptNo: 'RC', subtotal: subtotal / 100,
        discount: discount / 100, total: total / 100,
        paymentMethod: onCredit ? 'เครดิตช่าง' : 'เงินสด', mechanicDelta: delta,
        pointsGranted: pointsFor(total / 100), date: DateTime(2026),
        voided: false, soldOffline: false,
      );
      var customer = _customer(spend: sale.total, points: sale.pointsGranted);
      var mechanic = _mechanic(
        sales: sale.total,
        tab: onCredit ? sale.total : 0,
        discount: delta < 0 ? -delta : 0,
        markup: delta > 0 ? delta : 0,
      );

      final left = {for (final l in lines) l.productId: l.qty};
      final refunded = <String, int>{};
      final notes = <ReturnRow>[];
      var back = 0;
      while (left.isNotEmpty) {
        final some = [...left.keys]..shuffle(r);
        final items = [
          for (final id in some.take(1 + r.nextInt(some.length)))
            ReturnLineInput(
              productId: id, name: id, qty: 1 + r.nextInt(left[id]!),
              price: lines.firstWhere((l) => l.productId == id).price,
            ),
        ];
        final input = ReturnInput(
          saleId: 's',
          refundMethod: onCredit ? 'หักจากเครดิต' : 'เงินสด',
          items: items,
        );
        final plan = planReturn(
          sale: sale, soldItems: lines, refundedSoFar: refunded, earlier: notes,
          input: input, customer: customer, mechanic: mechanic,
        );
        for (final i in items) {
          refunded[i.productId] = (refunded[i.productId] ?? 0) + i.qty;
          left[i.productId] = left[i.productId]! - i.qty;
        }
        left.removeWhere((_, qty) => qty == 0);
        back += toSatang(plan.refundTotal);
        expect(plan.refundTotal, greaterThanOrEqualTo(0), reason: 'SEED $seed');
        expect(plan.voidsSale, left.isEmpty, reason: 'SEED $seed');
        notes.add(ReturnRow(
          id: 'n${notes.length}', cnNo: '', saleId: 's', receiptNo: 'RC',
          refundSubtotal: plan.refundSubtotal,
          refundDiscount: plan.refundDiscount, refundTotal: plan.refundTotal,
          refundMethod: input.refundMethod, reason: '', date: DateTime(2026),
        ));
        customer = customer.copyWith(
          totalSpend: plan.customerAfter!.totalSpend,
          points: plan.customerAfter!.points,
        );
        mechanic = mechanic.copyWith(
          creditBalance: plan.mechanicAfter!.creditBalance,
          totalSales: plan.mechanicAfter!.totalSales,
          totalDiscount: plan.mechanicAfter!.totalDiscount,
          totalMarkup: plan.mechanicAfter!.totalMarkup,
        );
      }
      expect(
        [
          back, customer.points, round2(customer.totalSpend),
          round2(mechanic.creditBalance), round2(mechanic.totalSales),
          round2(mechanic.totalDiscount), round2(mechanic.totalMarkup),
        ],
        [total, _points, _spend, _tab, _sales, _given, _given],
        reason: 'SEED $seed: back, points, spend, tab, sales, discount, markup',
      );
    }
  });

  test('a refund never leaves less than nothing', () {
    // Spend, points and ledgers that an import or a later payment made small.
    final plan = planReturn(
      sale: SaleRow(
        id: 's', receiptNo: 'RC', subtotal: 100, discount: 0, total: 100,
        paymentMethod: 'เครดิตช่าง', mechanicDelta: -10, pointsGranted: 10,
        date: DateTime(2026), voided: false, soldOffline: false,
      ),
      soldItems: const [
        SaleItemRow(
          rowId: 1, saleId: 's', productId: 'p', name: 'p', qty: 1, price: 100,
        ),
      ],
      refundedSoFar: const {},
      earlier: const [],
      input: const ReturnInput(
        saleId: 's',
        refundMethod: 'หักจากเครดิต',
        items: [ReturnLineInput(productId: 'p', name: 'p', qty: 1, price: 100)],
      ),
      customer: const CustomerRow(
        id: 'c', code: 'c', name: 'c', nameTH: 'c', createdAt: '', points: 3,
        totalSpend: 40,
      ),
      mechanic: const MechanicRow(
        id: 'm', code: 'm', name: 'm', createdAt: '', creditLimit: 0,
        creditBalance: 40, totalSales: 40, totalDiscount: 4, totalMarkup: 0,
        totalCredit: 0,
      ),
    );
    expect(plan.customerAfter, (totalSpend: 0.0, points: 0));
    expect(plan.mechanicAfter, (
      totalSales: 0.0, totalDiscount: 0.0, totalMarkup: 0.0, creditBalance: 0.0,
    ));
  });

  test('the average cost stays within a satang of the exact one', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final orders = PurchaseOrdersRepository(db);
    final r = Random(1);
    await db.delete(db.products).go();
    await db.into(db.products).insert(ProductsCompanion.insert(
      id: 'p', partNo: 'W-1', name: 'w', nameTH: 'w', category: 'c', brand: '',
      price: 1, cost: 10, stock: 0, minStock: 0,
    ));
    var (stock, cost) = (0, 10.0);
    for (var i = 0; i < 100; i++) {
      final qty = 1 + r.nextInt(40);
      final paid = (1 + r.nextInt(100000)) / 100;
      final order = await orders.savePO(PoInput(supplier: 's', items: [
        PoLineInput(partNo: 'W-1', name: 'w', qty: qty, cost: paid),
      ]));
      await orders.receivePO(order.id);
      final p = await db.select(db.products).getSingle();
      final exact = (stock * cost + qty * paid) / (stock + qty);
      expect(p.cost, closeTo(exact, 0.00501), reason: 'delivery $i');
      expect(p.stock, stock + qty, reason: 'delivery $i');
      // Some are sold before the next delivery.
      (stock, cost) = (p.stock - r.nextInt(p.stock + 1), p.cost);
      await db.update(db.products).write(ProductsCompanion(stock: Value(stock)));
    }
  });
}
